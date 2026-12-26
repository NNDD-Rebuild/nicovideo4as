package org.mineap.nicovideo4as.video {

import flash.utils.ByteArray;

/** 映像と音声に分かれた断片化 MP4 (CMAF) を、1本の MP4 にまとめる処理 */
internal interface IMp4Muxer {

    /** 復号済みのセグメントを、先頭から順に追加する */
    function addSegment(trackIndex: int, data: ByteArray): void;

    /**
     * 1本の MP4 に仕上げる。
     *
     * @param onFinished function(error: String): void 成功したときの error は null
     */
    function finish(onFinished: Function): void;

    /** 途中でやめて、開いているファイルを閉じる */
    function close(): void;
}
}
