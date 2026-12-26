package org.mineap.nicovideo4as.video {

import flash.utils.ByteArray;

/**
 * AES-128-CBC の復号。HLS の暗号化セグメント(METHOD=AES-128)に使う。
 *
 * 大きなデータでも画面を止めずに処理できるよう、decrypt() は少しずつ呼び出せる。
 * 速度のため、1ラウンド分の計算をまとめた表(T0〜T3)を使う。
 */
public class AesCbcDecryptor {

    private static const ROUNDS: int = 10;

    private static var _sbox: Vector.<uint> = null;
    private static var _inverseSbox: Vector.<uint>;
    private static var _t0: Vector.<uint>;
    private static var _t1: Vector.<uint>;
    private static var _t2: Vector.<uint>;
    private static var _t3: Vector.<uint>;

    private var _keys: Vector.<uint>;

    // 直前の暗号文ブロック。最初は IV
    private var _p0: uint;
    private var _p1: uint;
    private var _p2: uint;
    private var _p3: uint;

    public function AesCbcDecryptor(key: ByteArray, iv: ByteArray) {
        if (key.length != 16 || iv.length != 16) {
            throw new ArgumentError("AES-128 の鍵または IV の長さが不正です");
        }
        if (_sbox == null) {
            createTables();
        }
        _keys = expandKey(key);
        iv.position = 0;
        _p0 = iv.readUnsignedInt();
        _p1 = iv.readUnsignedInt();
        _p2 = iv.readUnsignedInt();
        _p3 = iv.readUnsignedInt();
    }

    /**
     * input の現在位置から最大 blockCount ブロック(1ブロック16バイト)を復号し、output の現在位置に書く。
     * 末尾のパディングは取り除かない。
     */
    public function decrypt(input: ByteArray, output: ByteArray, blockCount: int): void {
        var t0: Vector.<uint> = _t0;
        var t1: Vector.<uint> = _t1;
        var t2: Vector.<uint> = _t2;
        var t3: Vector.<uint> = _t3;
        var s: Vector.<uint> = _inverseSbox;
        var k: Vector.<uint> = _keys;
        var p0: uint = _p0, p1: uint = _p1, p2: uint = _p2, p3: uint = _p3;
        var c0: uint, c1: uint, c2: uint, c3: uint;
        var a0: uint, a1: uint, a2: uint, a3: uint;
        var b0: uint, b1: uint, b2: uint, b3: uint;

        blockCount = Math.min(blockCount, input.bytesAvailable >>> 4);
        while (blockCount-- > 0) {
            c0 = input.readUnsignedInt();
            c1 = input.readUnsignedInt();
            c2 = input.readUnsignedInt();
            c3 = input.readUnsignedInt();
            a0 = c0 ^ k[0];
            a1 = c1 ^ k[1];
            a2 = c2 ^ k[2];
            a3 = c3 ^ k[3];
            for (var i: int = 4; i < 40; i += 4) {
                b0 = t0[int(a0 >>> 24)] ^ t1[int((a3 >>> 16) & 255)] ^ t2[int((a2 >>> 8) & 255)] ^ t3[int(a1 & 255)] ^ k[i];
                b1 = t0[int(a1 >>> 24)] ^ t1[int((a0 >>> 16) & 255)] ^ t2[int((a3 >>> 8) & 255)] ^ t3[int(a2 & 255)] ^ k[int(i + 1)];
                b2 = t0[int(a2 >>> 24)] ^ t1[int((a1 >>> 16) & 255)] ^ t2[int((a0 >>> 8) & 255)] ^ t3[int(a3 & 255)] ^ k[int(i + 2)];
                b3 = t0[int(a3 >>> 24)] ^ t1[int((a2 >>> 16) & 255)] ^ t2[int((a1 >>> 8) & 255)] ^ t3[int(a0 & 255)] ^ k[int(i + 3)];
                a0 = b0;
                a1 = b1;
                a2 = b2;
                a3 = b3;
            }
            output.writeUnsignedInt(((s[int(a0 >>> 24)] << 24) | (s[int((a3 >>> 16) & 255)] << 16) | (s[int((a2 >>> 8) & 255)] << 8) | s[int(a1 & 255)]) ^ k[40] ^ p0);
            output.writeUnsignedInt(((s[int(a1 >>> 24)] << 24) | (s[int((a0 >>> 16) & 255)] << 16) | (s[int((a3 >>> 8) & 255)] << 8) | s[int(a2 & 255)]) ^ k[41] ^ p1);
            output.writeUnsignedInt(((s[int(a2 >>> 24)] << 24) | (s[int((a1 >>> 16) & 255)] << 16) | (s[int((a0 >>> 8) & 255)] << 8) | s[int(a3 & 255)]) ^ k[42] ^ p2);
            output.writeUnsignedInt(((s[int(a3 >>> 24)] << 24) | (s[int((a2 >>> 16) & 255)] << 16) | (s[int((a1 >>> 8) & 255)] << 8) | s[int(a0 & 255)]) ^ k[43] ^ p3);
            p0 = c0;
            p1 = c1;
            p2 = c2;
            p3 = c3;
        }
        _p0 = p0;
        _p1 = p1;
        _p2 = p2;
        _p3 = p3;
    }

    /** 復号用のラウンド鍵を、使う順(最後のラウンドから)に並べて返す */
    private static function expandKey(key: ByteArray): Vector.<uint> {
        var w: Vector.<uint> = new Vector.<uint>(44, true);
        key.position = 0;
        var rcon: uint = 1;
        for (var i: int = 0; i < 44; i++) {
            if (i < 4) {
                w[i] = key.readUnsignedInt();
                continue;
            }
            var t: uint = w[i - 1];
            if (i % 4 == 0) {
                t = (t << 8) | (t >>> 24);
                t = (_sbox[t >>> 24] << 24) | (_sbox[(t >>> 16) & 255] << 16) | (_sbox[(t >>> 8) & 255] << 8) | _sbox[t & 255];
                t ^= rcon << 24;
                rcon = double(rcon);
            }
            w[i] = w[i - 4] ^ t;
        }

        var result: Vector.<uint> = new Vector.<uint>(44, true);
        for (var round: int = 0; round <= ROUNDS; round++) {
            for (var j: int = 0; j < 4; j++) {
                var v: uint = w[(ROUNDS - round) * 4 + j];
                if (round > 0 && round < ROUNDS) {
                    v = _t0[_sbox[v >>> 24]] ^ _t1[_sbox[(v >>> 16) & 255]] ^ _t2[_sbox[(v >>> 8) & 255]] ^ _t3[_sbox[v & 255]];
                }
                result[round * 4 + j] = v;
            }
        }
        return result;
    }

    /** GF(2^8) 上での2倍 */
    private static function double(value: uint): uint {
        return (value << 1) ^ (value & 0x80 ? 0x11B : 0);
    }

    private static function createTables(): void {
        var sbox: Vector.<uint> = new Vector.<uint>(256, true);
        _inverseSbox = new Vector.<uint>(256, true);
        _t0 = new Vector.<uint>(256, true);
        _t1 = new Vector.<uint>(256, true);
        _t2 = new Vector.<uint>(256, true);
        _t3 = new Vector.<uint>(256, true);

        // 3 のべき乗と対数の表から、逆数と S-box を求める
        var power: Vector.<uint> = new Vector.<uint>(256, true);
        var log: Vector.<uint> = new Vector.<uint>(256, true);
        var x: uint = 1;
        for (var i: int = 0; i < 255; i++) {
            power[i] = x;
            log[x] = i;
            x ^= double(x);
        }
        for (i = 0; i < 256; i++) {
            var inverse: uint = (i == 0) ? 0 : power[(255 - log[i]) % 255];
            var s: uint = inverse ^ (inverse << 1) ^ (inverse << 2) ^ (inverse << 3) ^ (inverse << 4);
            s = ((s >>> 8) ^ (s & 255) ^ 0x63) & 255;
            sbox[i] = s;
            _inverseSbox[s] = i;
        }
        for (i = 0; i < 256; i++) {
            var v: uint = _inverseSbox[i];
            var t: uint = 0;
            if (v != 0) {
                t = (power[(log[v] + log[14]) % 255] << 24) | (power[(log[v] + log[9]) % 255] << 16) |
                    (power[(log[v] + log[13]) % 255] << 8) | power[(log[v] + log[11]) % 255];
            }
            _t0[i] = t;
            _t1[i] = (t >>> 8) | (t << 24);
            _t2[i] = (t >>> 16) | (t << 16);
            _t3[i] = (t >>> 24) | (t << 8);
        }
        _sbox = sbox;
    }
}
}
