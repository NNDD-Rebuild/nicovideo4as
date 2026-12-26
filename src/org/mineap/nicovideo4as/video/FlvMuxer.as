package org.mineap.nicovideo4as.video {

import flash.utils.ByteArray;

/**
 * 映像と音声に分かれた断片化 MP4 (CMAF) を、FLV のデータに変換する。再圧縮はしない。
 *
 * MP4 は最後に書く索引がそろうまで再生できないが、FLV は届いた分から再生できる。
 * 取得の途中で再生を始めるために使う。途中のセグメントから始めてもよく、時刻は動画の先頭からの時刻になる。
 */
internal class FlvMuxer {

    private static const TAG_AUDIO: int = 8;
    private static const TAG_VIDEO: int = 9;
    private static const TAG_SCRIPT: int = 18;

    private static const VIDEO: int = 0;
    private static const AUDIO: int = 1;

    private var _tracks: Array = [];

    /** 書き出していないサンプル {time, offset, isSync, payload} をトラックごとに並べたもの */
    private var _queues: Array = [];

    /** 映像の表示時刻のずれを0以上にするために加える時間(秒)。音声も同じだけ遅らせる。最初の書き出しまでは NaN */
    private var _shift: Number = NaN;

    private var _header: ByteArray = new ByteArray();
    private var _seconds: Number = 0;

    /**
     * @param inits 初期化セグメント(ByteArray)。映像、音声の順。音声は無くてもよい
     * @param duration 動画の長さ(秒)
     */
    public function FlvMuxer(inits: Array, duration: Number) {
        for (var i: int = 0; i < inits.length; i++) {
            var track: Mp4Track = new Mp4Track(inits[i]);
            track.sampleHandler = createSampleHandler(i);
            track.isPartial = true;
            _tracks.push(track);
            _queues.push([]);
        }

        _header.writeMultiByte("FLV", "iso-8859-1");
        _header.writeByte(1);
        _header.writeByte(inits.length > AUDIO ? 5 : 4);
        _header.writeUnsignedInt(9);
        _header.writeUnsignedInt(0);
        writeMetaData(_header, duration);
        writeTag(_header, TAG_VIDEO, 0, createVideoPrefix(true, 0, 0), getAvcConfig(inits[VIDEO]));
        if (inits.length > AUDIO) {
            writeTag(_header, TAG_AUDIO, 0, createAudioPrefix(0), getAacConfig(inits[AUDIO]));
        }
    }

    /** 変換した範囲の終わりの時刻(秒) */
    public function get seconds(): Number {
        return _seconds;
    }

    /** 復号済みのセグメントを追加し、書き出せるようになった分の FLV のデータを返す */
    public function addSegment(trackIndex: int, data: ByteArray): ByteArray {
        _tracks[trackIndex].addSegment(data, function(data: ByteArray, offset: uint, length: uint): Number {
            return 0;
        });
        return flush(false);
    }

    /** 残りのデータを返す */
    public function finish(): ByteArray {
        return flush(true);
    }

    private function createSampleHandler(trackIndex: int): Function {
        return function(data: ByteArray, position: uint, size: uint, time: Number, offset: Number, isSync: Boolean): void {
            var payload: ByteArray = new ByteArray();
            if (size > 0) payload.writeBytes(data, position, size);
            _queues[trackIndex].push({time: time, offset: offset, isSync: isSync, payload: payload});
        };
    }

    /** 映像と音声を時刻の順に並べて書き出す。片方のトラックが届いていない間は、順番が決まらないので待つ */
    private function flush(isLast: Boolean): ByteArray {
        var output: ByteArray = new ByteArray();
        while (true) {
            var next: int = -1;
            for (var i: int = 0; i < _queues.length; i++) {
                if (_queues[i].length == 0) {
                    if (!isLast) return output;
                } else if (next < 0 || _queues[i][0].time < _queues[next][0].time) {
                    next = i;
                }
            }
            if (next < 0) {
                return output;
            }
            if (isNaN(_shift)) {
                _shift = 0;
                for each (var queued: Object in _queues[VIDEO]) {
                    _shift = Math.max(_shift, -queued.offset);
                }
                output.writeBytes(_header);
            }
            writeSample(output, next, _queues[next].shift());
        }
        return output;
    }

    private function writeSample(output: ByteArray, trackIndex: int, sample: Object): void {
        if (trackIndex == VIDEO) {
            var time: int = Math.max(0, Math.round(sample.time * 1000));
            var displayTime: int = Math.round((sample.time + sample.offset + _shift) * 1000);
            writeTag(output, TAG_VIDEO, time, createVideoPrefix(sample.isSync, 1, Math.max(0, displayTime - time)), sample.payload);
            _seconds = sample.time;
        } else {
            // 音声の先頭にある、再生しない部分は書き出さない
            var audioTime: int = Math.round((sample.time + _shift) * 1000);
            if (audioTime >= 0) {
                writeTag(output, TAG_AUDIO, audioTime, createAudioPrefix(1), sample.payload);
            }
        }
        sample.payload.clear();
    }

    // ---- FLV のタグ ----

    private static function writeTag(output: ByteArray, type: int, time: uint, prefix: ByteArray, payload: ByteArray): void {
        var size: uint = prefix.length + payload.length;
        output.writeByte(type);
        writeUint24(output, size);
        writeUint24(output, time);
        output.writeByte(time >>> 24);
        writeUint24(output, 0);
        output.writeBytes(prefix);
        output.writeBytes(payload);
        output.writeUnsignedInt(size + 11);
    }

    private static function writeUint24(output: ByteArray, value: uint): void {
        output.writeByte(value >>> 16);
        output.writeShort(value);
    }

    /** @param packetType 0: デコーダの設定, 1: フレーム */
    private static function createVideoPrefix(isSync: Boolean, packetType: int, offset: uint): ByteArray {
        var prefix: ByteArray = new ByteArray();
        prefix.writeByte(isSync ? 0x17 : 0x27); // キーフレームかどうか + AVC
        prefix.writeByte(packetType);
        writeUint24(prefix, offset);
        return prefix;
    }

    private static function createAudioPrefix(packetType: int): ByteArray {
        var prefix: ByteArray = new ByteArray();
        prefix.writeByte(0xAF); // AAC
        prefix.writeByte(packetType);
        return prefix;
    }

    private static function writeMetaData(output: ByteArray, duration: Number): void {
        var body: ByteArray = new ByteArray();
        body.writeByte(2); // 文字列
        body.writeUTF("onMetaData");
        body.writeByte(8); // 名前付きの配列
        body.writeUnsignedInt(1);
        body.writeUTF("duration");
        body.writeByte(0); // 数値
        body.writeDouble(duration);
        writeUint24(body, 9); // 配列の終わり
        writeTag(output, TAG_SCRIPT, 0, new ByteArray(), body);
    }

    // ---- デコーダの設定 ----

    private static function getAvcConfig(init: ByteArray): ByteArray {
        var entry: Object = findSampleEntry(init, "avc1");
        var avcC: Object = Mp4Box.find(init, entry.body + 78, entry.end, "avcC");
        return slice(init, avcC.body, avcC.end - avcC.body);
    }

    /** esds の中から AudioSpecificConfig を取り出す */
    private static function getAacConfig(init: ByteArray): ByteArray {
        var entry: Object = findSampleEntry(init, "mp4a");
        var esds: Object = Mp4Box.find(init, entry.body + 28, entry.end, "esds");
        init.position = esds.body + 4;
        readDescriptor(init, 3);
        init.position += 2; // ES_ID
        if (init.readUnsignedByte() != 0) {
            throw new Error("未対応の形式です(esds)");
        }
        readDescriptor(init, 4);
        init.position += 13;
        var length: uint = readDescriptor(init, 5);
        return slice(init, init.position, length);
    }

    /** 記述子の種類を確かめて、中身の長さを返す */
    private static function readDescriptor(data: ByteArray, tag: int): uint {
        if (data.readUnsignedByte() != tag) {
            throw new Error("未対応の形式です(esds)");
        }
        var length: uint = 0;
        var value: uint;
        do {
            value = data.readUnsignedByte();
            length = (length << 7) | (value & 0x7F);
        } while (value & 0x80);
        return length;
    }

    private static function findSampleEntry(init: ByteArray, type: String): Object {
        var moov: Object = Mp4Box.find(init, 0, init.length, "moov");
        var stsd: Object = Mp4Box.findPath(init, moov, ["trak", "mdia", "minf", "stbl", "stsd"]);
        return Mp4Box.find(init, stsd.body + 8, stsd.end, type);
    }

    private static function slice(data: ByteArray, position: uint, length: uint): ByteArray {
        var result: ByteArray = new ByteArray();
        result.writeBytes(data, position, length);
        return result;
    }
}
}
