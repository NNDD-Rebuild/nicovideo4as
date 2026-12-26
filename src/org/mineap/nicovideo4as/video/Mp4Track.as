package org.mineap.nicovideo4as.video {

import flash.utils.ByteArray;

/**
 * Mp4Muxer が扱う1トラック分の情報。
 * 初期化セグメントの内容と、書き出したサンプル(映像1フレーム・音声1フレーム)の一覧を持ち、trak ボックスを作る。
 */
internal class Mp4Track {

    /**
     * サンプルを1つ読み取るたびに呼ぶ関数。null可。時刻の単位は秒。
     * function(data: ByteArray, position: uint, size: uint, time: Number, offset: Number, isSync: Boolean): void
     */
    public var sampleHandler: Function = null;

    /** 途中のセグメントから読み始めるときに true にする。sampleHandler に渡す時刻が、動画の先頭からの時刻になる */
    public var isPartial: Boolean = false;

    private var _init: ByteArray;
    private var _trak: Object;
    private var _timescale: uint;
    private var _editMediaTime: Number = 0;

    // trex: サンプルごとの値が省略されたときの既定値
    private var _defaultDuration: uint = 0;
    private var _defaultSize: uint = 0;
    private var _defaultFlags: uint = 0;

    private var _durations: Vector.<uint> = new Vector.<uint>();
    private var _sizes: Vector.<uint> = new Vector.<uint>();
    private var _offsets: Vector.<int> = new Vector.<int>();
    private var _syncSamples: Vector.<uint> = new Vector.<uint>();
    private var _chunkPositions: Vector.<Number> = new Vector.<Number>();
    private var _chunkSampleCounts: Vector.<uint> = new Vector.<uint>();
    private var _duration: Number = 0;

    public function Mp4Track(init: ByteArray) {
        _init = init;
        var moov: Object = Mp4Box.find(init, 0, init.length, "moov");
        _trak = Mp4Box.find(init, moov.body, moov.end, "trak");
        var mdhd: Object = Mp4Box.findPath(init, _trak, ["mdia", "mdhd"]);
        requireVersion0(mdhd);
        _timescale = readUint(mdhd.start + 20);

        var trex: Object = Mp4Box.findPath(init, moov, ["mvex", "trex"]);
        _defaultDuration = readUint(trex.start + 20);
        _defaultSize = readUint(trex.start + 24);
        _defaultFlags = readUint(trex.start + 28);

        // 音声の先頭にある無音部分など、再生しない範囲
        var edts: Object = Mp4Box.find(init, _trak.body, _trak.end, "edts", false);
        if (edts != null) {
            var elst: Object = Mp4Box.find(init, edts.body, edts.end, "elst");
            requireVersion0(elst);
            if (readUint(elst.start + 12) == 1 && int(readUint(elst.start + 20)) > 0) {
                _editMediaTime = readUint(elst.start + 20);
            }
        }
    }

    public function get mvhd(): ByteArray {
        var moov: Object = Mp4Box.find(_init, 0, _init.length, "moov");
        var box: Object = Mp4Box.find(_init, moov.body, moov.end, "mvhd");
        requireVersion0(box);
        return copy(box);
    }

    /**
     * 復号済みのセグメントからサンプルの一覧を読み取り、中身を output へ書く。
     *
     * @param write function(data: ByteArray, offset: uint, length: uint): Number 書き込んだ位置を返す
     */
    public function addSegment(data: ByteArray, write: Function): void {
        var position: uint = 0;
        var hasFragment: Boolean = false;
        while (position + 8 <= data.length) {
            var box: Object = Mp4Box.read(data, position, data.length);
            if (box == null) {
                break;
            }
            if (box.type == "moof") {
                addFragment(data, box, write);
                hasFragment = true;
            }
            position = box.end;
        }
        if (!hasFragment) {
            throw new Error("セグメントに moof がありません(復号に失敗した可能性があります)");
        }
    }

    private function addFragment(data: ByteArray, moof: Object, write: Function): void {
        var traf: Object = Mp4Box.find(data, moof.body, moof.end, "traf");
        var tfhd: Object = Mp4Box.find(data, traf.body, traf.end, "tfhd");
        data.position = tfhd.body;
        var tfhdFlags: uint = data.readUnsignedInt() & 0xFFFFFF;
        data.readUnsignedInt(); // track_ID
        if (tfhdFlags & 0x1) {
            throw new Error("未対応の形式です(base_data_offset)");
        }
        if (tfhdFlags & 0x2) data.readUnsignedInt(); // sample_description_index
        var defaultDuration: uint = (tfhdFlags & 0x8) ? data.readUnsignedInt() : _defaultDuration;
        var defaultSize: uint = (tfhdFlags & 0x10) ? data.readUnsignedInt() : _defaultSize;
        var defaultFlags: uint = (tfhdFlags & 0x20) ? data.readUnsignedInt() : _defaultFlags;

        var tfdt: Object = Mp4Box.find(data, traf.body, traf.end, "tfdt", false);
        if (tfdt != null) {
            data.position = tfdt.body;
            var startTime: Number = (data.readUnsignedInt() >>> 24) == 1
                ? data.readUnsignedInt() * 4294967296 + data.readUnsignedInt()
                : data.readUnsignedInt();
            adjustLastDuration(startTime);
        }

        var dataPosition: uint = moof.end + 8;
        for (var p: uint = traf.body; p < traf.end;) {
            var box: Object = Mp4Box.read(data, p, traf.end);
            if (box == null) {
                throw new Error("traf の内容が不正です");
            }
            p = box.end;
            if (box.type != "trun") {
                continue;
            }

            data.position = box.body;
            var flags: uint = data.readUnsignedInt() & 0xFFFFFF;
            var count: uint = data.readUnsignedInt();
            if (flags & 0x1) dataPosition = moof.start + data.readInt();
            var hasFirstFlags: Boolean = (flags & 0x4) != 0;
            var firstFlags: uint = hasFirstFlags ? data.readUnsignedInt() : 0;
            var total: uint = 0;
            for (var i: uint = 0; i < count; i++) {
                var duration: uint = (flags & 0x100) ? data.readUnsignedInt() : defaultDuration;
                var size: uint = (flags & 0x200) ? data.readUnsignedInt() : defaultSize;
                var sampleFlags: uint = (flags & 0x400) ? data.readUnsignedInt() : defaultFlags;
                if (i == 0 && hasFirstFlags) sampleFlags = firstFlags;
                var offset: int = (flags & 0x800) ? data.readInt() : 0;
                var isSync: Boolean = (sampleFlags & 0x10000) == 0;
                _durations.push(duration);
                _sizes.push(size);
                _offsets.push(offset);
                if (isSync) _syncSamples.push(_sizes.length);
                if (sampleHandler != null) {
                    sampleHandler(data, dataPosition + total, size, (_duration - _editMediaTime) / _timescale, offset / _timescale, isSync);
                }
                _duration += duration;
                total += size;
            }
            if (count > 0) {
                if (dataPosition + total > data.length) {
                    throw new Error("セグメントのデータが足りません");
                }
                _chunkPositions.push(total > 0 ? write(data, dataPosition, total) : 0);
                _chunkSampleCounts.push(count);
                dataPosition += total;
            }
        }
    }

    /** 前のセグメントの終わりと次の開始時刻がずれているときは、最後のサンプルの長さで合わせる */
    private function adjustLastDuration(startTime: Number): void {
        if (_durations.length == 0) {
            if (isPartial) _duration = startTime;
            return;
        }
        var duration: Number = _durations[_durations.length - 1] + startTime - _duration;
        if (duration >= 0) {
            _durations[_durations.length - 1] = duration;
            _duration = startTime;
        }
    }

    /** 再生時間(秒) */
    public function get seconds(): Number {
        return _duration / _timescale;
    }

    public function createTrak(trackId: uint, movieTimescale: uint): ByteArray {
        var i: int;
        // 表示時刻のずれに負の値を使わない形にする。ずらした分は elst で打ち消す
        var shift: int = 0;
        for (i = 0; i < _offsets.length; i++) {
            if (-_offsets[i] > shift) shift = -_offsets[i];
        }
        var mediaTime: Number = _editMediaTime + shift;
        var movieDuration: uint = Math.round(Math.max(0, _duration - _editMediaTime) / _timescale * movieTimescale);

        var tkhdBox: Object = Mp4Box.find(_init, _trak.body, _trak.end, "tkhd");
        requireVersion0(tkhdBox);
        var tkhd: ByteArray = copy(tkhdBox);
        patch(tkhd, 20, trackId);
        patch(tkhd, 28, movieDuration);

        var elst: ByteArray = new ByteArray();
        elst.writeUnsignedInt(0);
        elst.writeUnsignedInt(1);
        elst.writeUnsignedInt(movieDuration);
        elst.writeInt(mediaTime);
        elst.writeUnsignedInt(0x10000);

        var mdhd: ByteArray = copy(Mp4Box.findPath(_init, _trak, ["mdia", "mdhd"]));
        patch(mdhd, 24, _duration);
        var hdlr: ByteArray = copy(Mp4Box.findPath(_init, _trak, ["mdia", "hdlr"]));

        // minf は stbl だけ作り直し、残り(vmhd / smhd / dinf)はそのまま使う
        var minfBox: Object = Mp4Box.findPath(_init, _trak, ["mdia", "minf"]);
        var minf: Array = [];
        for (var p: uint = minfBox.body; p < minfBox.end;) {
            var child: Object = Mp4Box.read(_init, p, minfBox.end);
            minf.push(child.type == "stbl" ? createStbl(child, shift) : copy(child));
            p = child.end;
        }

        return Mp4Box.create("trak", [
            tkhd,
            Mp4Box.create("edts", [Mp4Box.create("elst", [elst])]),
            Mp4Box.create("mdia", [mdhd, hdlr, Mp4Box.create("minf", minf)])
        ]);
    }

    private function createStbl(source: Object, shift: int): ByteArray {
        var i: int;
        var boxes: Array = [copy(Mp4Box.find(_init, source.body, source.end, "stsd"))];

        var values: Vector.<uint> = _durations;
        boxes.push(Mp4Box.create("stts", [createRunLengthTable(values)]));

        var hasOffset: Boolean = false;
        values = new Vector.<uint>(_offsets.length, true);
        for (i = 0; i < _offsets.length; i++) {
            values[i] = _offsets[i] + shift;
            if (values[i] != 0) hasOffset = true;
        }
        if (hasOffset) {
            boxes.push(Mp4Box.create("ctts", [createRunLengthTable(values)]));
        }

        var body: ByteArray;
        // すべてが単独で復号できるサンプル(音声)なら stss は不要
        if (_syncSamples.length != _sizes.length) {
            body = new ByteArray();
            body.writeUnsignedInt(0);
            body.writeUnsignedInt(_syncSamples.length);
            for (i = 0; i < _syncSamples.length; i++) body.writeUnsignedInt(_syncSamples[i]);
            boxes.push(Mp4Box.create("stss", [body]));
        }

        body = new ByteArray();
        body.writeUnsignedInt(0);
        body.writeUnsignedInt(0);
        var count: uint = 0;
        for (i = 0; i < _chunkSampleCounts.length; i++) {
            if (i == 0 || _chunkSampleCounts[i] != _chunkSampleCounts[i - 1]) {
                body.writeUnsignedInt(i + 1);
                body.writeUnsignedInt(_chunkSampleCounts[i]);
                body.writeUnsignedInt(1);
                count++;
            }
        }
        patch(body, 4, count);
        boxes.push(Mp4Box.create("stsc", [body]));

        body = new ByteArray();
        body.writeUnsignedInt(0);
        body.writeUnsignedInt(0);
        body.writeUnsignedInt(_sizes.length);
        for (i = 0; i < _sizes.length; i++) body.writeUnsignedInt(_sizes[i]);
        boxes.push(Mp4Box.create("stsz", [body]));

        // 4GB を超える位置があるときは64bitの表を使う
        var isLarge: Boolean = _chunkPositions.length > 0 && _chunkPositions[_chunkPositions.length - 1] > uint.MAX_VALUE;
        body = new ByteArray();
        body.writeUnsignedInt(0);
        body.writeUnsignedInt(_chunkPositions.length);
        for (i = 0; i < _chunkPositions.length; i++) {
            if (isLarge) body.writeUnsignedInt(Math.floor(_chunkPositions[i] / 4294967296));
            body.writeUnsignedInt(_chunkPositions[i] % 4294967296);
        }
        boxes.push(Mp4Box.create(isLarge ? "co64" : "stco", [body]));

        return Mp4Box.create("stbl", boxes);
    }

    /** 同じ値の連続を (個数, 値) にまとめた表。stts と ctts で使う */
    private static function createRunLengthTable(values: Vector.<uint>): ByteArray {
        var body: ByteArray = new ByteArray();
        body.writeUnsignedInt(0);
        body.writeUnsignedInt(0);
        var entries: uint = 0;
        var count: uint = 0;
        for (var i: int = 0; i < values.length; i++) {
            count++;
            if (i + 1 == values.length || values[i + 1] != values[i]) {
                body.writeUnsignedInt(count);
                body.writeUnsignedInt(values[i]);
                entries++;
                count = 0;
            }
        }
        patch(body, 4, entries);
        return body;
    }

    private function requireVersion0(box: Object): void {
        if (_init[box.body] != 0) {
            throw new Error("未対応の形式です(" + box.type + " version " + _init[box.body] + ")");
        }
    }

    private function readUint(position: uint): uint {
        _init.position = position;
        return _init.readUnsignedInt();
    }

    private function copy(box: Object): ByteArray {
        var result: ByteArray = new ByteArray();
        result.writeBytes(_init, box.start, box.end - box.start);
        return result;
    }

    private static function patch(data: ByteArray, position: uint, value: uint): void {
        data.position = position;
        data.writeUnsignedInt(value);
    }
}
}
