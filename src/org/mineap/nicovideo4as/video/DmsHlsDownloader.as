package org.mineap.nicovideo4as.video {

import flash.events.ErrorEvent;
import flash.events.Event;
import flash.events.EventDispatcher;
import flash.events.HTTPStatusEvent;
import flash.events.IOErrorEvent;
import flash.events.ProgressEvent;
import flash.events.SecurityErrorEvent;
import flash.filesystem.File;
import flash.net.URLRequest;
import flash.net.URLRequestHeader;
import flash.net.URLStream;
import flash.system.System;
import flash.utils.ByteArray;
import flash.utils.Dictionary;
import flash.utils.clearTimeout;
import flash.utils.getTimer;
import flash.utils.setTimeout;

/**
 * NicoNico DMS (Domand) の HLS ストリームをダウンロードして 1 本の MP4 を生成する。
 *
 *   master.m3u8 → 映像・音声の m3u8 → 鍵 → 初期化セグメント → セグメント
 *
 * セグメントは最大 MAX_PARALLEL 本を並列に取得し、先頭から順に復号(AesCbcDecryptor)して
 * MP4 へ書き込む(Mp4Muxer。ffmpeg を指定したときは FfmpegMuxer)。映像と音声を交互に並べるため、取得も交互に行う。
 *
 * Events dispatched:
 *   COMPLETE  - 完了、outputPath に MP4 が書かれた(isMp4Ready が false のときを除く)
 *   PROGRESS  - セグメント進捗 (ProgressEvent: bytesLoaded=current, bytesTotal=total)
 *   ERROR     - 失敗 (ErrorEvent: text にメッセージ)
 */
public class DmsHlsDownloader extends EventDispatcher {

    public static const COMPLETE:  String = "DmsHlsComplete";
    public static const PROGRESS:  String = "DmsHlsProgress";
    public static const ERROR:     String = "DmsHlsError";

    private static const MAX_PARALLEL: int = 8;

    /** 取得に失敗したときに、取得し直す回数。1秒・2秒・4秒の間隔を空ける */
    private static const MAX_RETRY: int = 3;

    /** この時間(ミリ秒)データが届かなければ、通信が止まったとみなす */
    private static const STALL_TIME: int = 10000;

    /** 復号待ちのセグメントを含めて、メモリに置く最大数。復号より取得が速いときに増え続けないようにする */
    private static const MAX_BUFFERED: int = 24;

    /** 復号を続けて行う時間(ミリ秒)。画面が固まらないよう、この時間ごとに中断する */
    private static const DECRYPT_TIME: int = 20;

    /** 1回の復号で進めるブロック数(32KB) */
    private static const DECRYPT_BLOCKS: int = 2048;

    /**
     * FLV のデータを続けて渡す最大の大きさ(バイト)。受け取った側は再生が終わるまでメモリに置くので、
     * 長い動画や画質の高い動画で、32bit のアプリが使えるメモリ(2GB)を超えないようにする
     */
    private static const MAX_FLV_BYTES: Number = 300 * 1024 * 1024;

    /**
     * この大きさ(バイト)を処理するごとに、不要になったメモリの回収を促す。
     * 受信に使ったデータは、自動ではなかなか回収されずにたまっていく
     */
    private static const GC_BYTES: int = 64 * 1024 * 1024;

    private var _outputPath: String;

    /** CDN への視聴許可の Cookie (ApiDmsAccess.domandCookie)。null のときは AIR が管理している Cookie を使う */
    public var cookie: String = null;

    public function get outputPath(): String { return _outputPath; }

    /** 映像と音声の結合に使う ffmpeg。null なら ffmpeg を使わずに結合する */
    public var ffmpeg: File = null;

    /**
     * 取得の途中で再生するための FLV のデータを受け取る関数。null可。
     * function(data: ByteArray, seconds: Number, isLast: Boolean): void
     *   data: 前回の続き(呼び出しの後で消去する), seconds: ここまでの時刻(秒), isLast: 動画の終わりまで渡したか
     * 初めは動画の先頭から渡す。restartFlv() を呼ぶと、その位置から渡し直す。
     * 渡した大きさが MAX_FLV_BYTES に達すると、動画の途中でも渡すのをやめる(isFlvPaused)。
     * FLV にできない形式の動画では呼ばれない。
     */
    public var flvCallback: Function = null;

    /** 外部からログ出力を受け取るコールバック。null可。 */
    public var logCallback: Function = null;
    private function log(msg: String): void {
        if (logCallback != null) logCallback("[DmsHls] " + msg);
    }

    // トラック(0: 映像, 1: 音声)ごとの情報
    // {url, keyUrl, key, iv, sequence, initUrl, init, segments, duration, durations}
    private var _tracks:        Array = [];

    private var _jobs:          Array = [];  // 再生する順に並べたセグメント {track, index, url, isStarted, isDone}
    private var _nextLoadIdx:   int = 0;     // ここから後ろを先に取得し、無くなったら先頭に戻る
    private var _queue:         Array = [];  // 取得を始めたが処理が終わっていない _jobs の番号。この順に処理する
    private var _doneCount:     int = 0;
    private var _streams:       Dictionary = new Dictionary();  // 取得中の URLStream と、再試行を待っているもの {timeoutId}
    private var _buffers:       Dictionary = new Dictionary();  // _jobs の番号 -> 取得済みの ByteArray

    private var _partFile:      File;
    private var _muxer:         IMp4Muxer;
    private var _nextMp4Idx:    int = 0;     // FLV も作るときに、次に MP4 の索引へ追加する _jobs の番号
    private var _isMp4Discarded: Boolean = false;
    private var _isMp4Ready:    Boolean = false;
    private var _isCompleted:   Boolean = false;

    // FLV
    private var _inits:         Array = [];
    private var _flvMuxer:      FlvMuxer;
    private var _nextFlvIdx:    int = 0;     // 次に FLV にする _jobs の番号
    private var _flvBytes:      Number = 0;  // 最後に渡し始めてから渡した大きさ
    private var _store:         Mp4Muxer;    // 復号済みのセグメントの置き場所。シークのたびに途中から FLV を作り直すために使い、最後に MP4 に仕上げる
    private var _decryptor:     AesCbcDecryptor;
    private var _decrypted:     ByteArray;
    private var _garbageBytes:  int = 0;     // 最後に回収を促してから処理した大きさ
    private var _timeoutId:     uint = 0;
    private var _isFinished:    Boolean = false;

    public function startDownload(masterUrl: String, saveDir: File, fileName: String = "nndd_dms"): void {
        log("startDownload: " + masterUrl.substring(0, 80));
        _outputPath = saveDir.nativePath + "\\" + fileName + ".mp4";
        // 途中のファイルを完成した動画と間違えないように、終わるまで別の名前にする
        _partFile = new File(_outputPath + ".part");

        fetch(masterUrl, function(data: ByteArray): void {
            parseMaster(toText(data), masterUrl);
            loadNextPlaylist();
        });
    }

    /** ダウンロードを中止し、途中のファイルを削除する。完了・失敗の後に呼んでも何もしない */
    public function cancel(): void {
        if (_isFinished) {
            return;
        }
        if (!_isCompleted) log("中止しました");
        finish();
        deleteFile(_partFile);
    }

    /** COMPLETE の後で、outputPath に MP4 ができているかどうか */
    public function get isMp4Ready(): Boolean {
        return _isMp4Ready;
    }

    /** 渡した大きさが上限に達して、FLV のデータを渡すのをやめているかどうか。restartFlv() を呼ぶと、また渡し始める */
    public function get isFlvPaused(): Boolean {
        return _flvBytes >= MAX_FLV_BYTES;
    }

    /**
     * MP4 に仕上げるのをあきらめて、FLV のデータだけを flvCallback へ渡す。
     * COMPLETE の後も restartFlv() を使えるように取得済みのデータを残すので、使い終わったら cancel() を呼ぶ。
     */
    private function discardMp4(error: Error): void {
        log("MP4 を作れません: " + error.message);
        _isMp4Discarded = true;
    }

    /**
     * 指定した時刻を含むセグメントから、FLV のデータを新しく渡し直す。取得していなければ、そこから先を優先して取得する。
     * 残りの部分は、終わりまで取得した後に先頭へ戻って取得する。
     *
     * @return FLV のデータが始まる時刻(秒)。使えないときは負の値
     */
    public function restartFlv(seconds: Number): Number {
        if (_isFinished || _flvMuxer == null) {
            return -1;
        }
        var index: int = 0;
        var startTime: Number = 0;
        var durations: Array = _tracks[0].durations;
        while (index < durations.length - 1 && startTime + durations[index] <= seconds) {
            startTime += durations[index++];
        }
        for (var i: int = 0; i < _jobs.length; i++) {
            if (_jobs[i].track == 0 && _jobs[i].index == index) {
                break;
            }
        }
        _nextFlvIdx = i;
        _flvBytes = 0;
        _flvMuxer = new FlvMuxer(_inits, duration);

        // 取得中のものはやめて、新しい位置から取得し直す
        closeStreams();
        for each (var idx: int in _queue) {
            _jobs[idx].isStarted = false;
        }
        _queue = [];
        _decryptor = null;
        _decrypted = null;
        _nextLoadIdx = i;
        loadSegments();
        scheduleProcess();
        return startTime;
    }

    /** 動画全体の長さ(秒) */
    public function get duration(): Number {
        return (_tracks.length > 0) ? _tracks[0].duration : 0;
    }

    // ---- プレイリスト・鍵・初期化セグメント ----

    private function parseMaster(text: String, baseUrl: String): void {
        var videoUrl: String = null;
        var audioUrl: String = null;
        var isVideoLine: Boolean = false;
        for each (var rawLine: String in text.split(/\r?\n/)) {
            var line: String = trim(rawLine);
            if (line.indexOf("#EXT-X-MEDIA:") == 0 && line.indexOf("TYPE=AUDIO") >= 0) {
                var match: Array = /URI="([^"]+)"/.exec(line);
                if (match) audioUrl = resolveUrl(baseUrl, match[1]);
            } else if (line.indexOf("#EXT-X-STREAM-INF") == 0) {
                isVideoLine = true;
            } else if (isVideoLine && line.length > 0 && line.charAt(0) != "#") {
                if (videoUrl == null) videoUrl = resolveUrl(baseUrl, line);
                isVideoLine = false;
            }
        }
        if (videoUrl == null) {
            throw new Error("master.m3u8 から video variant URL が見つかりません");
        }
        _tracks.push({url: videoUrl});
        if (audioUrl != null) {
            _tracks.push({url: audioUrl});
        }
    }

    /** まだ取得していないプレイリスト・鍵・初期化セグメントを1つずつ取得し、そろったらセグメントの取得を始める */
    private function loadNextPlaylist(): void {
        for each (var track: Object in _tracks) {
            if (track.segments == null) {
                fetchTrackData(track, track.url, function(data: ByteArray): void {
                    parseVariant(toText(data), track);
                });
                return;
            }
            if (track.keyUrl != null && track.key == null) {
                fetchTrackData(track, track.keyUrl, function(data: ByteArray): void {
                    track.key = data;
                });
                return;
            }
            if (track.init == null) {
                fetchTrackData(track, track.initUrl, function(data: ByteArray): void {
                    track.init = data;
                });
                return;
            }
        }
        startSegments();
    }

    private function fetchTrackData(track: Object, url: String, onLoaded: Function): void {
        fetch(url, function(data: ByteArray): void {
            onLoaded(data);
            loadNextPlaylist();
        });
    }

    private function parseVariant(text: String, track: Object): void {
        track.segments = [];
        track.sequence = 0;
        track.duration = 0;
        track.durations = [];
        for each (var rawLine: String in text.split(/\r?\n/)) {
            var line: String = trim(rawLine);
            var match: Array = /URI="([^"]+)"/.exec(line);
            if (line.length == 0) {
                continue;
            }
            if (line.indexOf("#EXT-X-MEDIA-SEQUENCE:") == 0) {
                track.sequence = parseInt(line.substring(line.indexOf(":") + 1));
            } else if (line.indexOf("#EXTINF:") == 0) {
                track.durations.push(parseFloat(line.substring(line.indexOf(":") + 1)));
                track.duration += track.durations[track.durations.length - 1];
            } else if (line.indexOf("#EXT-X-KEY") == 0) {
                if (line.indexOf("METHOD=NONE") >= 0) {
                    continue;
                }
                if (line.indexOf("METHOD=AES-128") < 0 || match == null || track.keyUrl != null) {
                    throw new Error("未対応の暗号化形式です");
                }
                track.keyUrl = resolveUrl(track.url, match[1]);
                var iv: Array = /IV=0x([0-9A-Fa-f]+)/i.exec(line);
                if (iv) track.iv = hexToBytes(iv[1]);
            } else if (line.indexOf("#EXT-X-MAP") == 0) {
                if (match == null || track.initUrl != null) {
                    throw new Error("未対応のプレイリスト形式です(EXT-X-MAP)");
                }
                track.initUrl = resolveUrl(track.url, match[1]);
            } else if (line.charAt(0) != "#") {
                track.segments.push(resolveUrl(track.url, line));
            }
        }
        if (track.initUrl == null || track.segments.length == 0) {
            throw new Error("プレイリストにセグメントがありません");
        }
        log("プレイリスト取得: " + track.segments.length + " セグメント");
    }

    // ---- セグメントの取得 ----

    private function startSegments(): void {
        var maxLength: int = 0;
        for each (var track: Object in _tracks) {
            _inits.push(track.init);
            maxLength = Math.max(maxLength, track.segments.length);
        }
        for (var i: int = 0; i < maxLength; i++) {
            for (var t: int = 0; t < _tracks.length; t++) {
                if (i < _tracks[t].segments.length) {
                    _jobs.push({track: t, index: i, url: _tracks[t].segments[i]});
                }
            }
        }
        _muxer = (ffmpeg != null) ? new FfmpegMuxer(ffmpeg, _partFile, _inits) : new Mp4Muxer(_partFile, _inits);
        log("結合方法: " + (ffmpeg != null ? ffmpeg.nativePath : "標準"));
        if (flvCallback != null && _muxer is Mp4Muxer) {
            try {
                _flvMuxer = new FlvMuxer(_inits, duration);
                _store = Mp4Muxer(_muxer);
            } catch (e: Error) {
                log("取得の途中では再生できません: " + e.message);
                _flvMuxer = null;
            }
        }
        log("セグメントの取得開始: " + _jobs.length);
        loadSegments();
        scheduleProcess();
    }

    private function loadSegments(): void {
        var activeCount: int = 0;
        for (var stream: Object in _streams) {
            activeCount++;
        }
        while (activeCount < MAX_PARALLEL && _queue.length < MAX_BUFFERED) {
            var idx: int = findNextJob();
            if (idx < 0) {
                return;
            }
            loadSegment(idx);
            activeCount++;
        }
    }

    /** 次に取得するセグメントの番号。残っていなければ -1 */
    private function findNextJob(): int {
        for (var i: int = 0; i < _jobs.length; i++) {
            var idx: int = (_nextLoadIdx + i) % _jobs.length;
            if (!_jobs[idx].isStarted) {
                _nextLoadIdx = idx;
                return idx;
            }
        }
        return -1;
    }

    private function loadSegment(jobIdx: int): void {
        _jobs[jobIdx].isStarted = true;
        _queue.push(jobIdx);
        fetch(_jobs[jobIdx].url, function(data: ByteArray): void {
            _buffers[jobIdx] = data;
            loadSegments();
            if (jobIdx == _queue[0]) scheduleProcess();
        });
    }

    // ---- 復号と書き込み ----

    private function scheduleProcess(): void {
        if (_timeoutId == 0) {
            _timeoutId = setTimeout(guard, 1, process);
        }
    }

    /** 次のセグメントを、DECRYPT_TIME の間だけ処理する */
    private function process(): void {
        _timeoutId = 0;
        var limit: int = getTimer() + DECRYPT_TIME;
        while (true) {
            if (getTimer() >= limit) {
                scheduleProcess();
                return;
            }
            if (sendNextFlv() || indexNextMp4()) {
                continue;
            }
            if (_queue.length == 0) {
                break;
            }
            var jobIdx: int = _queue[0];
            var data: ByteArray = _buffers[jobIdx];
            if (data == null) {
                return; // 取得が終わると、また呼ばれる
            }
            var job: Object = _jobs[jobIdx];
            var track: Object = _tracks[job.track];
            if (track.key != null) {
                if (_decryptor == null) {
                    _decryptor = new AesCbcDecryptor(track.key, track.iv != null ? track.iv : sequenceToIv(track.sequence + job.index));
                    _decrypted = new ByteArray();
                    data.position = 0;
                }
                while (data.bytesAvailable >= 16) {
                    if (getTimer() >= limit) {
                        scheduleProcess();
                        return;
                    }
                    _decryptor.decrypt(data, _decrypted, DECRYPT_BLOCKS);
                }
                data.clear();
                data = _decrypted;
                removePadding(data);
                _decryptor = null;
                _decrypted = null;
            }
            if (_flvMuxer != null) {
                job.position = _store.store(data);
                job.length = data.length;
            } else {
                _muxer.addSegment(job.track, data);
            }
            _garbageBytes += data.length;
            data.clear();
            delete _buffers[jobIdx];
            if (_garbageBytes >= GC_BYTES) {
                _garbageBytes = 0;
                System.gc();
            }
            job.isDone = true;
            _queue.shift();
            loadSegments();
            dispatchEvent(new ProgressEvent(PROGRESS, false, false, _doneCount++, _jobs.length));
            if (_isFinished) {
                return; // PROGRESS を受け取った側が cancel() を呼んだ
            }
        }

        if (_isCompleted) {
            return;
        }
        _isCompleted = true;
        if (_isMp4Discarded) {
            onFinished();
            return;
        }
        try {
            _muxer.finish(function(error: String): void {
                guard(onMuxed, error);
            });
        } catch (e: Error) {
            if (_store == null) throw e;
            discardMp4(e);
            onFinished();
        }
    }

    /**
     * FLV も作るときに、次のセグメントを MP4 の索引に追加する。シークすると取得の順番が変わるので、先頭から順に追加できるのを待つ。
     * まだ取得していないか、終わりまで追加していれば false
     */
    private function indexNextMp4(): Boolean {
        if (_store == null || _isMp4Discarded || _nextMp4Idx >= _jobs.length || !_jobs[_nextMp4Idx].isDone) {
            return false;
        }
        var job: Object = _jobs[_nextMp4Idx++];
        var segment: ByteArray = _store.load(job.position, job.length);
        try {
            _store.addStored(job.track, segment, job.position);
        } catch (e: Error) {
            discardMp4(e);
        }
        segment.clear();
        return true;
    }

    /** 次のセグメントを FLV にして渡す。まだ取得していないか、終わりか上限まで渡していれば false */
    private function sendNextFlv(): Boolean {
        if (_flvMuxer == null || isFlvPaused || _nextFlvIdx >= _jobs.length || !_jobs[_nextFlvIdx].isDone) {
            return false;
        }
        var job: Object = _jobs[_nextFlvIdx++];
        var segment: ByteArray = _store.load(job.position, job.length);
        var isLast: Boolean = _nextFlvIdx == _jobs.length;
        var data: ByteArray = _flvMuxer.addSegment(job.track, segment);
        if (isLast) data.writeBytes(_flvMuxer.finish());
        segment.clear();
        _flvBytes += data.length;
        if (flvCallback != null) flvCallback(data, _flvMuxer.seconds, isLast);
        data.clear();
        return true;
    }

    /** 復号したデータの末尾にある、暗号化のためのパディング(PKCS#7)を取り除く */
    private function removePadding(data: ByteArray): void {
        var length: int = (data.length > 0) ? data[data.length - 1] : 0;
        if (length < 1 || length > 16) {
            throw new Error("セグメントの復号に失敗しました");
        }
        data.length -= length;
    }

    private function onMuxed(error: String): void {
        if (error != null) {
            fail(error);
            return;
        }
        _muxer = null;
        _partFile.moveTo(new File(_outputPath), true);
        _isMp4Ready = true;
        onFinished();
    }

    private function onFinished(): void {
        log("完了: " + _tracks[0].segments.length + " セグメント");
        if (!_isMp4Discarded) finish();
        dispatchEvent(new Event(COMPLETE));
    }

    /** IV の指定が無いときは、セグメントの通し番号を IV にする(HLS の仕様) */
    private function sequenceToIv(sequence: uint): ByteArray {
        return hexToBytes(sequence.toString(16));
    }

    // ---- 終了処理 ----

    private function finish(): void {
        _isFinished = true;
        clearTimeout(_timeoutId);
        closeStreams();
        _decrypted = null;
        if (_muxer != null) {
            _muxer.close();
            _muxer = null;
        }
        _flvMuxer = null;
        _store = null;
    }

    private function closeStreams(): void {
        for (var key: Object in _streams) {
            if (key is URLStream) {
                closeStream(URLStream(key));
            } else {
                clearTimeout(key.timeoutId);
            }
        }
        _streams = new Dictionary();
        _buffers = new Dictionary();
    }

    private function deleteFile(file: File): void {
        try {
            if (file.exists) file.deleteFile();
        } catch (e: Error) {
            log("途中のファイルを削除できませんでした: " + e.message);
        }
    }

    private function fail(msg: String): void {
        if (_isFinished) {
            return;
        }
        finish();
        deleteFile(_partFile);
        dispatchEvent(new ErrorEvent(ERROR, false, false, msg));
    }

    /** func を呼び、例外が起きたら失敗として通知する */
    private function guard(func: Function, ...args): void {
        if (_isFinished) {
            return;
        }
        try {
            func.apply(null, args);
        } catch (e: Error) {
            // 完了の通知を受け取った側の例外は、このクラスの失敗ではない
            if (_isFinished) throw e;
            fail(e.message);
        }
    }

    // ---- Utilities ----

    /** url を取得する。通信の失敗や停止は一時的なことが多いので、間隔を空けて MAX_RETRY 回まで取得し直す */
    private function fetch(url: String, onLoaded: Function, retryCount: int = 0): void {
        var stream: URLStream = new URLStream();
        var status: int = 0;
        var contentLength: Number = 0;
        var timerId: uint;
        var onError: Function = function(message: String): void {
            if (_streams[stream] == null) return; // 途中でやめた
            clearTimeout(timerId);
            delete _streams[stream];
            closeStream(stream);
            message = "取得失敗 " + url.substring(0, 80) + ": " + message;
            if (retryCount >= MAX_RETRY) {
                fail(message);
                return;
            }
            log(message + " (再試行 " + (retryCount + 1) + "/" + MAX_RETRY + ")");
            // 待っている間も取得中として数え、中止したときに一緒に取り消す
            var waiting: Object = {};
            waiting.timeoutId = setTimeout(function(): void {
                delete _streams[waiting];
                fetch(url, onLoaded, retryCount + 1);
            }, 1000 << retryCount);
            _streams[waiting] = true;
        };
        // 応答が止まったまま、エラーにならないことがある
        var watch: Function = function(e: Event = null): void {
            clearTimeout(timerId);
            if (_streams[stream] == null) return;
            timerId = setTimeout(onError, STALL_TIME, "応答がありません");
        };
        var onErrorEvent: Function = function(e: ErrorEvent): void {
            onError(e.text);
        };
        _streams[stream] = true;
        stream.addEventListener(HTTPStatusEvent.HTTP_RESPONSE_STATUS, function(e: HTTPStatusEvent): void {
            status = e.status;
            for each (var header: URLRequestHeader in e.responseHeaders) {
                if (header.name.toLowerCase() == "content-length") contentLength = Number(header.value);
            }
        });
        stream.addEventListener(ProgressEvent.PROGRESS, watch);
        stream.addEventListener(Event.COMPLETE, function(e: Event): void {
            clearTimeout(timerId);
            if (_streams[stream] == null) return;
            // エラーの応答や途中で切れた応答でも、COMPLETE になることがある
            if (status >= 400) {
                onError("HTTP " + status);
                return;
            }
            if (stream.bytesAvailable < contentLength) {
                onError("途中で切れました " + stream.bytesAvailable + "/" + contentLength);
                return;
            }
            var data: ByteArray = new ByteArray();
            stream.readBytes(data);
            delete _streams[stream];
            guard(onLoaded, data);
        });
        stream.addEventListener(IOErrorEvent.IO_ERROR, onErrorEvent);
        stream.addEventListener(SecurityErrorEvent.SECURITY_ERROR, onErrorEvent);
        watch();
        var request: URLRequest = new URLRequest(url);
        if (cookie != null && /^https:\/\/[a-z0-9.\-]+\.nicovideo\.jp\//.test(url)) {
            // AIR は manageCookies が true だと、手動で付けた Cookie を送らない
            request.manageCookies = false;
            request.requestHeaders = [new URLRequestHeader("Cookie", cookie)];
        }
        stream.load(request);
    }

    private static function closeStream(stream: URLStream): void {
        try {
            stream.close();
        } catch (e: Error) {}
    }

    private function toText(data: ByteArray): String {
        data.position = 0;
        return data.readUTFBytes(data.length);
    }

    private function resolveUrl(base: String, rel: String): String {
        if (rel.indexOf("http") == 0) return rel;
        var qIdx: int = base.indexOf("?");
        var basePath: String = (qIdx >= 0) ? base.substring(0, qIdx) : base;
        var lastSlash: int = basePath.lastIndexOf("/");
        return (lastSlash >= 0) ? basePath.substring(0, lastSlash + 1) + rel : rel;
    }

    private function hexToBytes(hex: String): ByteArray {
        while (hex.length < 32) hex = "0" + hex;
        hex = hex.substring(hex.length - 32);
        var ba: ByteArray = new ByteArray();
        for (var i: int = 0; i < 32; i += 2) {
            ba.writeByte(parseInt(hex.substring(i, i + 2), 16));
        }
        return ba;
    }

    private function trim(s: String): String {
        return s.replace(/^\s+|\s+$/g, "");
    }
}
}
