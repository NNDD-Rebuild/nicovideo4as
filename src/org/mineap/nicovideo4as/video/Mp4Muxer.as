package org.mineap.nicovideo4as.video {

import flash.filesystem.File;
import flash.filesystem.FileMode;
import flash.filesystem.FileStream;
import flash.utils.ByteArray;

/**
 * 映像と音声に分かれた断片化 MP4 (CMAF) を、1本の通常の MP4 にまとめる。再圧縮はしない。
 *
 * セグメントの中身は addSegment() のたびにファイルへ書き、最後に finish() で索引(moov)を書く。
 *
 * 取得の途中で再生するときは、代わりに store() と addStored() を使う。store() は、届いた順にセグメントをそのまま書く。
 * 後から load() で読み直せるので、途中のデータを別のファイルに置かなくて済む。索引には、その中にある映像と音声の位置を書く。
 */
public class Mp4Muxer implements IMp4Muxer {

    private static const MOVIE_TIMESCALE: uint = 1000;

    private var _file: File;
    private var _output: FileStream = new FileStream();
    private var _tracks: Vector.<Mp4Track> = new Vector.<Mp4Track>();
    private var _position: Number = 0;
    private var _mdatPosition: Number;

    /** @param inits トラックごとの初期化セグメント(ByteArray)。並び順が addSegment() のトラック番号になる */
    public function Mp4Muxer(file: File, inits: Array) {
        for each (var init: ByteArray in inits) {
            _tracks.push(new Mp4Track(init));
        }
        _file = file;
        _output.open(file, FileMode.WRITE);
        _output.close();
        _output.open(file, FileMode.UPDATE); // load() で読めるようにする

        var brands: ByteArray = new ByteArray();
        brands.writeMultiByte("isom", "iso-8859-1");
        brands.writeUnsignedInt(0x200);
        brands.writeMultiByte("isomiso2avc1mp41", "iso-8859-1");
        write(Mp4Box.create("ftyp", [brands]));

        // mdat の大きさは最後に決まる。4GB を超えたときは、直前の free を使って64bitの大きさに書き換える
        _mdatPosition = _position + 8;
        write(Mp4Box.create("free", []));
        write(Mp4Box.create("mdat", []));
    }

    public function addSegment(trackIndex: int, data: ByteArray): void {
        _tracks[trackIndex].addSegment(data, write);
    }

    /** セグメントをそのまま書き、書いた位置を返す。順番は問わない */
    public function store(data: ByteArray): Number {
        return write(data);
    }

    /** store() で書いたデータを読む */
    public function load(position: Number, length: uint): ByteArray {
        var data: ByteArray = new ByteArray();
        _output.position = position;
        _output.readBytes(data, 0, length);
        return data;
    }

    /** store() で position に書いたセグメントを、索引に追加する。トラックごとに先頭から順に呼ぶ */
    public function addStored(trackIndex: int, data: ByteArray, position: Number): void {
        _tracks[trackIndex].addSegment(data, function(data: ByteArray, offset: uint, length: uint): Number {
            return position + offset;
        });
    }

    public function finish(onFinished: Function): void {
        var mdatSize: Number = _position - _mdatPosition;

        var duration: Number = 0;
        var boxes: Array = [_tracks[0].mvhd];
        for (var i: int = 0; i < _tracks.length; i++) {
            duration = Math.max(duration, _tracks[i].seconds);
            boxes.push(_tracks[i].createTrak(i + 1, MOVIE_TIMESCALE));
        }
        var mvhd: ByteArray = boxes[0];
        mvhd.position = 20;
        mvhd.writeUnsignedInt(MOVIE_TIMESCALE);
        mvhd.writeUnsignedInt(Math.round(duration * MOVIE_TIMESCALE));
        mvhd.position = mvhd.length - 4;
        mvhd.writeUnsignedInt(_tracks.length + 1); // next_track_ID
        write(Mp4Box.create("moov", boxes));
        _output.close();

        _output.open(_file, FileMode.UPDATE);
        if (mdatSize <= uint.MAX_VALUE) {
            _output.position = _mdatPosition;
            _output.writeUnsignedInt(mdatSize);
        } else {
            mdatSize += 8;
            _output.position = _mdatPosition - 8;
            _output.writeUnsignedInt(1);
            _output.writeMultiByte("mdat", "iso-8859-1");
            _output.writeUnsignedInt(Math.floor(mdatSize / 4294967296));
            _output.writeUnsignedInt(mdatSize % 4294967296);
        }
        _output.close();
        onFinished(null);
    }

    public function close(): void {
        _output.close();
    }

    private function write(data: ByteArray, offset: uint = 0, length: uint = 0): Number {
        var position: Number = _position;
        _output.position = position;
        _output.writeBytes(data, offset, length);
        _position += (length == 0) ? data.length - offset : length;
        return position;
    }
}
}
