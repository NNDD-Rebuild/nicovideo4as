package org.mineap.nicovideo4as.video {

import flash.events.ErrorEvent;
import flash.events.Event;
import flash.events.EventDispatcher;
import flash.events.IOErrorEvent;
import flash.events.ProgressEvent;
import flash.events.SecurityErrorEvent;
import flash.filesystem.File;
import flash.net.URLRequest;
import flash.net.URLStream;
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
 *   COMPLETE  - 完了、outputPath に MP4 が書かれた(discardMp4() を呼んだときを除く)
 *   PROGRESS  - セグメント進捗 (ProgressEvent: bytesLoaded=current, bytesTotal=total)
 *   ERROR     - 失敗 (ErrorEvent: text にメッセージ)
 */
public class DmsHlsDownloader extends EventDispatcher {

    public static const COMPLETE:  String = "DmsHlsComplete";
    public static const PROGRESS:  String = "DmsHlsProgress";
    public static const ERROR:     String = "DmsHlsError";

    private static const MAX_PARALLEL: int = 8;

    /** 復号待ちのセグメントを含めて、メモリに置く最大数。復号より取得が速いときに増え続けないようにする */
    private static const MAX_BUFFERED: int = 24;

    /** 復号を続けて行う時間(ミリ秒)。画面が固まらないよう、この時間ごとに中断する */
    private static const DECRYPT_TIME: int = 20;

    /** 1回の復号で進めるブロック数(32KB) */
    private static const DECRYPT_BLOCKS: int = 2048;

    private var _outputPath: String;

    public function get outputPath(): String { return _outputPath; }

    /** 映像と音声の結合に使う ffmpeg。null なら ffmpeg を使わずに結合する */
    public var ffmpeg: File = null;

    /**
     * 取得の途中で再生するための FLV のデータを受け取る関数。null可。
     * function(data: ByteArray, seconds: Number, duration: Number): void
     *   data: 前回の続き(呼び出しの後で消去する), seconds: ここまでの長さ(秒), duration: 動画全体の長さ(秒)
     * FLV にできない形式の動画では呼ばれない。
     */
    public var flvCallback: Function = null;

    /** 外部からログ出力を受け取るコールバック。null可。 */
    public var logCallback: Function = null;
    private function log(msg: String): void {
        if (logCallback != null) logCallback("[DmsHls] " + msg);
    }

    // トラック(0: 映像, 1: 音声)ごとの情報
    // {url, keyUrl, key, iv, sequence, initUrl, init, segments, duration}
    private var _tracks:        Array = [];

    private var _jobs:          Array = [];  // 書き込む順に並べたセグメント {track, index, url}
    private var _nextLoadIdx:   int = 0;
    private var _nextWriteIdx:  int = 0;
    private var _streams:       Dictionary = new Dictionary();  // 取得中の URLStream
    private var _buffers:       Dictionary = new Dictionary();  // _jobs の番号 -> 取得済みの ByteArray

    private var _partFile:      File;
    private var _muxer:         IMp4Muxer;
    private var _flvMuxer:      FlvMuxer;
    private var _decryptor:     AesCbcDecryptor;
    private var _decrypted:     ByteArray;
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
        log("中止しました");
        finish();
        deletePartFile();
    }

    /**
     * MP4 の書き出しをやめて、FLV のデータだけを最後まで flvCallback へ渡す。
     * 再生を FLV で始めた後は MP4 を使わないので、処理とディスクの使用を減らすために呼ぶ。
     * このときも最後まで取得すると COMPLETE を通知するが、outputPath のファイルはできない。
     */
    public function discardMp4(): void {
        if (_flvMuxer == null || _muxer == null) {
            return;
        }
        _muxer.close();
        _muxer = null;
        deletePartFile();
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
        for each (var rawLine: String in text.split(/\r?\n/)) {
            var line: String = trim(rawLine);
            var match: Array = /URI="([^"]+)"/.exec(line);
            if (line.length == 0) {
                continue;
            }
            if (line.indexOf("#EXT-X-MEDIA-SEQUENCE:") == 0) {
                track.sequence = parseInt(line.substring(line.indexOf(":") + 1));
            } else if (line.indexOf("#EXTINF:") == 0) {
                track.duration += parseFloat(line.substring(line.indexOf(":") + 1));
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
        var inits: Array = [];
        var maxLength: int = 0;
        for each (var track: Object in _tracks) {
            inits.push(track.init);
            maxLength = Math.max(maxLength, track.segments.length);
        }
        for (var i: int = 0; i < maxLength; i++) {
            for (var t: int = 0; t < _tracks.length; t++) {
                if (i < _tracks[t].segments.length) {
                    _jobs.push({track: t, index: i, url: _tracks[t].segments[i]});
                }
            }
        }
        _muxer = (ffmpeg != null) ? new FfmpegMuxer(ffmpeg, _partFile, inits) : new Mp4Muxer(_partFile, inits);
        log("結合方法: " + (ffmpeg != null ? ffmpeg.nativePath : "標準"));
        if (flvCallback != null) {
            try {
                _flvMuxer = new FlvMuxer(inits, _tracks[0].duration);
            } catch (e: Error) {
                log("取得の途中では再生できない形式です: " + e.message);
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
        while (activeCount < MAX_PARALLEL && _nextLoadIdx < _jobs.length &&
               _nextLoadIdx - _nextWriteIdx < MAX_BUFFERED) {
            loadSegment(_nextLoadIdx++);
            activeCount++;
        }
    }

    private function loadSegment(jobIdx: int): void {
        fetch(_jobs[jobIdx].url, function(data: ByteArray): void {
            _buffers[jobIdx] = data;
            loadSegments();
            if (jobIdx == _nextWriteIdx) scheduleProcess();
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
        while (_nextWriteIdx < _jobs.length) {
            var data: ByteArray = _buffers[_nextWriteIdx];
            if (data == null) {
                return; // 取得が終わると、また呼ばれる
            }
            var job: Object = _jobs[_nextWriteIdx];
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
            if (_muxer != null) _muxer.addSegment(job.track, data);
            if (_flvMuxer != null) sendFlv(_flvMuxer.addSegment(job.track, data));
            data.clear();
            delete _buffers[_nextWriteIdx];
            dispatchEvent(new ProgressEvent(PROGRESS, false, false, _nextWriteIdx, _jobs.length));
            if (_isFinished) {
                return; // PROGRESS を受け取った側が cancel() を呼んだ
            }
            _nextWriteIdx++;
            loadSegments();
        }

        if (_flvMuxer != null) sendFlv(_flvMuxer.finish());
        if (_muxer == null) {
            onFinished();
            return;
        }
        _muxer.finish(function(error: String): void {
            guard(onMuxed, error);
        });
    }

    private function sendFlv(data: ByteArray): void {
        if (data.length > 0 && flvCallback != null) {
            flvCallback(data, _flvMuxer.seconds, _tracks[0].duration);
        }
        data.clear();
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
        onFinished();
    }

    private function onFinished(): void {
        log("完了: " + _tracks[0].segments.length + " セグメント");
        finish();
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
        for (var stream: Object in _streams) {
            try {
                URLStream(stream).close();
            } catch (e: Error) {}
        }
        _streams = new Dictionary();
        _buffers = new Dictionary();
        _decrypted = null;
        if (_muxer != null) {
            _muxer.close();
            _muxer = null;
        }
        _flvMuxer = null;
    }

    private function deletePartFile(): void {
        try {
            if (_partFile.exists) _partFile.deleteFile();
        } catch (e: Error) {
            log("途中のファイルを削除できませんでした: " + e.message);
        }
    }

    private function fail(msg: String): void {
        if (_isFinished) {
            return;
        }
        finish();
        deletePartFile();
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

    private function fetch(url: String, onLoaded: Function): void {
        var stream: URLStream = new URLStream();
        _streams[stream] = true;
        stream.addEventListener(Event.COMPLETE, function(e: Event): void {
            if (_isFinished) return;
            var data: ByteArray = new ByteArray();
            stream.readBytes(data);
            delete _streams[stream];
            guard(onLoaded, data);
        });
        var onError: Function = function(e: ErrorEvent): void {
            fail("取得失敗 " + url.substring(0, 80) + ": " + e.text);
        };
        stream.addEventListener(IOErrorEvent.IO_ERROR, onError);
        stream.addEventListener(SecurityErrorEvent.SECURITY_ERROR, onError);
        stream.load(new URLRequest(url));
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
