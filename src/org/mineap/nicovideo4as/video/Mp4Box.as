package org.mineap.nicovideo4as.video {

import flash.utils.ByteArray;

/** MP4 のボックス(4バイトの大きさ + 4文字の種類 + 中身)の読み書き */
internal class Mp4Box {

    /**
     * position にあるボックスの範囲を返す。範囲が不正なら null。
     * 戻り値: {type, start: ボックスの先頭, body: 中身の先頭, end: ボックスの終わり}
     */
    public static function read(data: ByteArray, position: uint, limit: uint): Object {
        if (position + 8 > limit) {
            return null;
        }
        data.position = position;
        var size: uint = data.readUnsignedInt();
        var type: String = data.readMultiByte(4, "iso-8859-1");
        if (size < 8 || size > limit - position) {
            return null;
        }
        return {type: type, start: position, body: position + 8, end: position + size};
    }

    public static function find(data: ByteArray, start: uint, end: uint, type: String, isRequired: Boolean = true): Object {
        for (var box: Object = read(data, start, end); box != null; box = read(data, box.end, end)) {
            if (box.type == type) {
                return box;
            }
        }
        if (isRequired) {
            throw new Error("MP4 に " + type + " がありません");
        }
        return null;
    }

    /** parent の中を types の順にたどる */
    public static function findPath(data: ByteArray, parent: Object, types: Array): Object {
        for each (var type: String in types) {
            parent = find(data, parent.body, parent.end, type);
        }
        return parent;
    }

    public static function create(type: String, contents: Array): ByteArray {
        var result: ByteArray = new ByteArray();
        result.writeUnsignedInt(0);
        result.writeMultiByte(type, "iso-8859-1");
        for each (var content: ByteArray in contents) {
            result.writeBytes(content);
        }
        result.position = 0;
        result.writeUnsignedInt(result.length);
        return result;
    }
}
}
