package org.mineap.nicovideo4as.video {

import flash.desktop.NativeProcess;
import flash.desktop.NativeProcessStartupInfo;
import flash.events.NativeProcessExitEvent;
import flash.events.ProgressEvent;
import flash.filesystem.File;
import flash.filesystem.FileMode;
import flash.filesystem.FileStream;
import flash.utils.ByteArray;

/**
 * ffmpeg を使って1本の MP4 にまとめる。Mp4Muxer で問題が起きたときの代わりに使う。
 *
 * 映像と音声を、それぞれ初期化セグメントに続けて一時ファイルへ書き、最後に ffmpeg で結合する。再圧縮はしない。
 */
internal class FfmpegMuxer implements IMp4Muxer {

    private var _ffmpeg: File;
    private var _file: File;
    private var _trackFiles: Vector.<File> = new Vector.<File>();
    private var _outputs: Vector.<FileStream> = new Vector.<FileStream>();
    private var _process: NativeProcess = null;
    private var _errorText: String = "";
    private var _onFinished: Function = null;

    /** @param inits トラックごとの初期化セグメント(ByteArray)。並び順が addSegment() のトラック番号になる */
    public function FfmpegMuxer(ffmpeg: File, file: File, inits: Array) {
        _ffmpeg = ffmpeg;
        _file = file;
        for (var i: int = 0; i < inits.length; i++) {
            var trackFile: File = new File(file.nativePath + ".track" + i);
            var output: FileStream = new FileStream();
            output.open(trackFile, FileMode.WRITE);
            _trackFiles.push(trackFile);
            _outputs.push(output);
            output.writeBytes(inits[i]);
        }
    }

    public function addSegment(trackIndex: int, data: ByteArray): void {
        _outputs[trackIndex].writeBytes(data);
    }

    public function finish(onFinished: Function): void {
        _onFinished = onFinished;

        var args: Vector.<String> = new <String>["-y", "-nostdin", "-loglevel", "error"];
        for (var i: int = 0; i < _trackFiles.length; i++) {
            _outputs[i].close();
            args.push("-i", _trackFiles[i].nativePath);
        }
        // 出力先の拡張子が .mp4 ではないため、形式を指定する
        args.push("-c", "copy", "-f", "mp4", _file.nativePath);

        var info: NativeProcessStartupInfo = new NativeProcessStartupInfo();
        info.executable = _ffmpeg;
        info.arguments = args;
        _process = new NativeProcess();
        _process.addEventListener(ProgressEvent.STANDARD_ERROR_DATA, onErrorData);
        _process.addEventListener(NativeProcessExitEvent.EXIT, onExit);
        _process.start(info);
    }

    private function onErrorData(event: ProgressEvent): void {
        _errorText += _process.standardError.readUTFBytes(_process.standardError.bytesAvailable);
    }

    private function onExit(event: NativeProcessExitEvent): void {
        removeListeners();
        _process = null;
        deleteTrackFiles();
        _onFinished(event.exitCode == 0
            ? null
            : "ffmpeg 失敗 exitCode=" + event.exitCode + " " + _errorText.substr(0, 500));
    }

    public function close(): void {
        for each (var output: FileStream in _outputs) {
            output.close();
        }
        if (_process != null) {
            removeListeners();
            if (_process.running) {
                _process.exit(true);
            }
            _process = null;
        }
        deleteTrackFiles();
    }

    private function removeListeners(): void {
        _process.removeEventListener(ProgressEvent.STANDARD_ERROR_DATA, onErrorData);
        _process.removeEventListener(NativeProcessExitEvent.EXIT, onExit);
    }

    private function deleteTrackFiles(): void {
        for each (var file: File in _trackFiles) {
            try {
                if (file.exists) file.deleteFile();
            } catch (e: Error) {
                // 強制終了した直後の ffmpeg がまだ開いていることがある
                trace(e);
            }
        }
    }
}
}
