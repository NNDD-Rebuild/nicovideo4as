package org.mineap.nicovideo4as {
    import flash.errors.IOError;
    import flash.events.ErrorEvent;
    import flash.events.Event;
    import flash.events.EventDispatcher;
    import flash.events.HTTPStatusEvent;
    import flash.events.IOErrorEvent;
    import flash.events.SecurityErrorEvent;
    import flash.net.URLLoader;
    import flash.net.URLLoaderDataFormat;
    import flash.net.URLRequest;
    import flash.net.URLRequestHeader;

    import org.mineap.nicovideo4as.analyzer.CommentAnalyzer;
    import org.mineap.nicovideo4as.analyzer.GetFlvResultAnalyzer;
    import org.mineap.nicovideo4as.analyzer.GetFlvResultAnalyzer;
    import org.mineap.nicovideo4as.analyzer.GetThreadKeyResultAnalyzer;
    import org.mineap.nicovideo4as.loader.api.ApiGetFlvAccess;
    import org.mineap.nicovideo4as.loader.api.ApiGetThreadkeyAccess;
    import org.mineap.nicovideo4as.loader.api.ApiGetWaybackkeyAccess;
    import org.mineap.nicovideo4as.model.NgUp;

    [Event(name="commentGetSuccess", type="CommentLoader")]
    [Event(name="commentGetFail", type="CommentLoader")]
    [Event(name="httpResponseStatus", type="HTTPStatusEvent")]

    /**
     * ニコニコ動画からコメントを取得します。<br>
     *
     * @author shiraminekeisuke(MineAP)
     * @eventType CommentLoader.COMMENT_GET_SUCCESS
     * @eventType CommentLoader.COMMENT_GET_FAIL
     * @eventType HTTPStatusEvent.HTTP_RESPONSE_STATUS
     */ public class CommentLoader extends EventDispatcher {

        private var _commentLoader: URLLoader;

        private var _messageServerUrl: String;

        private var _apiAccess: ApiGetFlvAccess;

        private var _apiGetThreadkeyAccess: ApiGetThreadkeyAccess;

        private var _getflvAnalyzer: GetFlvResultAnalyzer;

        private var _commentAnalyzer: CommentAnalyzer;

        private var _isOwnerComment: Boolean;

        private var _when: Date;

        private var _waybackkey: String;

        private var _count: int = 0;

        private var _xml: XML;

        private var _useOldType: Boolean = false;

        private var _nvThreadId: String = null;

        public static const COMMENT_GET_SUCCESS: String = "CommentGetSuccess";

        public static const COMMENT_GET_FAIL: String = "CommentGetFail";

        /**
         * コンストラクタ
         *
         */
        public function CommentLoader() {
            this._commentLoader = new URLLoader();
            this._apiGetThreadkeyAccess = new ApiGetThreadkeyAccess();
        }

        /**
         * ニコニコ動画にアクセスしてコメントを取得します。
         *
         * @param videoId コメントを取得したい動画の動画ID。
         * @param count 取得するコメントの数。
         * @param isOwnerComment 投稿者コメントかどうか
         * @param flvAnalyzer getFlvの解析結果
         * @param when 過去ログを取得する際の取得開始時刻
         * @param waybackkey 過去ログを取得する際に必要なwaybackkey
         * @param useOldType 通常コメント取得時に古い形式のコメント取得方法を使うかどうか(過去ログ、投稿者コメントでは無効)
         */
        public function getComment(videoId: String, count: int, isOwnerComment: Boolean, flvAnalyzer: GetFlvResultAnalyzer, when: Date = null, waybackkey: String = null, useOldType: Boolean = false): void {
            this._count = count;

            this._getflvAnalyzer = flvAnalyzer;

            this._isOwnerComment = isOwnerComment;

            this._when = when;

            this._waybackkey = waybackkey;

            this._useOldType = useOldType;

            if (!this._getflvAnalyzer.done) {
                dispatchEvent(new IOErrorEvent(COMMENT_GET_FAIL, false, false, this._getflvAnalyzer.result));
                close();
                return;
            }

            //コメントを投稿する際に使う
            this._messageServerUrl = _getflvAnalyzer.ms;

            // getthreadkeyにアクセス
            this._apiGetThreadkeyAccess.addEventListener(Event.COMPLETE, _getComment);
            this._apiGetThreadkeyAccess.addEventListener(IOErrorEvent.IO_ERROR, function (event: IOErrorEvent): void {
                trace(event);
                dispatchEvent(new IOErrorEvent(COMMENT_GET_FAIL, false, false, _getflvAnalyzer.result));
                close();
            });
            this._apiGetThreadkeyAccess.addEventListener(HTTPStatusEvent.HTTP_RESPONSE_STATUS, function (event: HTTPStatusEvent): void {
                trace(event);
            });
            this._apiGetThreadkeyAccess.getThreadkey(this._getflvAnalyzer.threadId);

        }

        /**
         *
         */
        private function _getComment(event: Event): void {

            //POSTリクエストを生成
            var getComment: URLRequest = new URLRequest(unescape(this._getflvAnalyzer.ms));
            getComment.method = "POST";
            getComment.requestHeaders = new Array(new URLRequestHeader("Content-Type", "text/html"));

            _apiGetThreadkeyAccess.close();

            //XMLを生成
            //var xml:String = "<thread fork=\"1\" user_id=\"" + user_id + "\" res_from=\"1000\" version=\"20061206\" thread=\"" + threadId + "\" />";
            var xml: XML = null;

            // 古い形式のコメント取得
            if (this._getflvAnalyzer.needs_key == 1 && !this._isOwnerComment) { // 投コメは取りに行かないよ

                var getThreadKeyResultAnalyzer: GetThreadKeyResultAnalyzer = new GetThreadKeyResultAnalyzer();
                getThreadKeyResultAnalyzer.analyze((event.currentTarget as ApiGetThreadkeyAccess).data);

                if (_useOldType) {
                    // 公式動画のコメント

                    /*
                      <thread
                    　thread="******" ← getflv で返ってくる thread_id を使用
                    　version="20061206"
                    　res_from="-1000"
                    　user_id="******" ← getflv で返ってくる user_id を使用
                    　threadkey="******" ← これ以降の属性は getthreadkey で返ってくる内容
                    　force_184="1"
                        　/>
                    */
                    xml = new XML("<thread />");
                    xml.@thread = this._getflvAnalyzer.threadId;
                    xml.@version = "20061206";
                    xml.@res_from = (this._count * -1);
                    xml.@user_id = this._getflvAnalyzer.userId;

                    for each(var key: String in getThreadKeyResultAnalyzer.getKeys()) {
                        xml.@[key] = getThreadKeyResultAnalyzer.getValue(key);
                    }

                    xml = new XML("<packet />").appendChild(xml);

                } else {
                    // 公式動画のコメント(新形式)

                    /*
                    <packet>
                        <thread thread="1313044774" version="20090904" user_id="nnn" threadkey="xxx" force_184="n"/>
                        <thread_leaves thread="1313044774" user_id="nnn" threadkey="xxx" force_184="n">0-24:100,1000</thread_leaves>
                    </packet>
                    */

                    xml = new XML("<packet />");

                    var thread: XML = new XML("<thread />");
                    thread.@thread = this._getflvAnalyzer.threadId;
                    thread.@version = "20090904";
                    thread.@user_id = this._getflvAnalyzer.userId;
                    for each(var key: String in getThreadKeyResultAnalyzer.getKeys()) {
                        thread.@[key] = getThreadKeyResultAnalyzer.getValue(key);
                    }

                    var thread_leaves: XML = new XML("<thread_leaves />");
                    thread_leaves.@thread = this._getflvAnalyzer.threadId;
                    thread_leaves.@user_id = this._getflvAnalyzer.userId;
                    for each(var key: String in getThreadKeyResultAnalyzer.getKeys()) {
                        thread_leaves.@[key] = getThreadKeyResultAnalyzer.getValue(key);
                    }
                    var l: int = int(this._getflvAnalyzer.l / 60) + 1;
                    thread_leaves.appendChild("0-" + l + ":100");

                    xml.appendChild(thread);
                    xml.appendChild(thread_leaves);
                }


            } else {

                if (_useOldType || this._when != null || this._isOwnerComment) {
                    // 古い形式、もしくは、過去コメント、投稿者コメントを取得したい時

                    // 普通のコメント

                    try {
                        xml = new XML("<thread />");
                        xml.@res_from = (this._count * -1);
                        if (this._isOwnerComment) {
                            xml.@fork = 1;
                        }
                        xml.@version = "20061206";
                        xml.@thread = this._getflvAnalyzer.threadId;
                        xml.@user_id = this._getflvAnalyzer.userId;
                        if (this._when != null) {
                            //unix timeで指定
                            xml.@when = int(this._when.time / 1000);
                        }
                        if (this._waybackkey != null) {
                            xml.@waybackkey = this._waybackkey;
                        }

                        xml = new XML("<packet />").appendChild(xml);
                    }
                    catch(error: Error) {
                        // TODO: エラー握り潰し
                    }

                } else {

                    // 普通のコメント(新形式)

                    /*
                    <packet>
                    <thread thread="1313100893" version="20090904" user_id="nnn"/>
                    <thread_leaves thread="1313100893" user_id="nnn">0-8:100,500</thread_leaves>
                    </packet>
                    */

                    try {
                        xml = new XML("<packet />");

                        var thread: XML = new XML("<thread />");
                        thread.@thread = this._getflvAnalyzer.threadId;
                        thread.@version = "20090904";
                        thread.@user_id = this._getflvAnalyzer.userId;

                        var thread_leaves: XML = new XML("<thread_leaves />");
                        thread_leaves.@thread = this._getflvAnalyzer.threadId;
                        thread_leaves.@user_id = this._getflvAnalyzer.userId;

                        var l: int = int(this._getflvAnalyzer.l / 60) + 1;
                        thread_leaves.appendChild("0-" + l + ":100");

                        xml.appendChild(thread);
                        xml.appendChild(thread_leaves);
                    }
                    catch (error: Error) {
                        // TODO: エラー握り潰し
                    }
                }
            }

            trace(xml);

            getComment.data = xml;

            this._commentLoader.dataFormat = URLLoaderDataFormat.TEXT;

            this._commentLoader.addEventListener(HTTPStatusEvent.HTTP_STATUS, function (event: HTTPStatusEvent): void {
                trace("Error: " + event.toString());
            });
            this._commentLoader.addEventListener(HTTPStatusEvent.HTTP_RESPONSE_STATUS, httpResponseStatusEventHandler);
            this._commentLoader.addEventListener(Event.COMPLETE, commentGetSuccess);
            this._commentLoader.addEventListener(IOErrorEvent.IO_ERROR, errorEventHandler);
            this._commentLoader.addEventListener(SecurityErrorEvent.SECURITY_ERROR, errorEventHandler);

            //読み込み開始
            this._commentLoader.load(getComment);

        }

        /**
         *
         * @param event
         *
         */
        private function httpResponseStatusEventHandler(event: HTTPStatusEvent): void {
            dispatchEvent(event);
        }

        /**
         *
         * @param event
         *
         */
        private function commentGetSuccess(event: Event): void {
            try {
                this._xml = new XML((event.currentTarget as URLLoader).data);

                var analyzer: CommentAnalyzer = new CommentAnalyzer();
                if (analyzer.analyze(xml, this._count)) {
                    this._commentAnalyzer = analyzer;

                    dispatchEvent(new Event(COMMENT_GET_SUCCESS));
                    return;
                }

            } catch (error: Error) {
                trace(error.getStackTrace());
            }
            dispatchEvent(new Event(COMMENT_GET_SUCCESS));
            //TODO: 強制的に成功を返す仮対応
            // dispatchEvent(new ErrorEvent(COMMENT_GET_FAIL, false, false, "fail:analyze"));
        }

        /**
         *
         * @param event
         *
         */
        private function errorEventHandler(event: ErrorEvent): void {
            dispatchEvent(new Event(COMMENT_GET_SUCCESS));
            // TODO: 強制的に成功を返す仮対応
            // dispatchEvent(new ErrorEvent(COMMENT_GET_FAIL, false, false, event.text));
            // close();
        }

        /**
         * APIの結果から取得したメッセージサーバーのURLを返します。
         * @return
         *
         */
        public function get messageServerUrl(): String {
            return this._messageServerUrl;
        }

        /**
         * APIの結果から取得したuserIDを返します。
         * @return
         *
         */
        public function get userID(): String {
            return this._getflvAnalyzer.userId;
        }

        /**
         * APIの結果から取得したthreadIdを返します。
         * nvComment API 使用時は nvCommentComplete() で設定した _nvThreadId を返します。
         * @return
         *
         */
        public function get threadId(): String {
            if (this._nvThreadId != null) {
                return this._nvThreadId;
            }
            if (this._getflvAnalyzer == null) {
                return "";
            }
            return this._getflvAnalyzer.threadId;
        }

        /**
         *
         * @return
         *
         */
        public function get ngWords(): Vector.<NgUp> {
            return this._getflvAnalyzer.ng_ups;
        }

        /**
         * APIの結果から取得したプレミアム会員かどうかの情報を返します。
         * @return プレミアム会員の時はtrueを返す
         *
         */
        public function get isPremium(): Boolean {
            return this._getflvAnalyzer.isPremium;
        }

        /**
         *
         * @return
         *
         */
        public function close(): void {
            try {
                this._commentLoader.close();
            } catch (error: Error) {
            }
            try {
                this._apiGetThreadkeyAccess.close();
            } catch (error: Error) {
            }
        }

        /**
         * このローダが取得したコメントの解析結果を返します
         * @return
         *
         */
        public function get commentAnalzyer(): CommentAnalyzer {
            return _commentAnalyzer;
        }

        /**
         * このローダーが取得したコメント(xml)を返します
         * @return
         *
         */
        public function get xml(): XML {
            return _xml;
        }

        /**
         * スレッドキー取得するAPIのURLを設定します
         * @param url
         *
         */
        public function set threadKeyAccessApiUrl(url: String): void {
            this._apiGetThreadkeyAccess.url = url;
        }

        /**
         * nvcomment API でコメントを取得する（新仕様）。
         *
         * @param threadKey  WatchVideoPage.nvCommentThreadKey
         * @param targets    WatchVideoPage.nvCommentParams.targets ([{id,fork},...])
         * @param language   WatchVideoPage.nvCommentParams.language
         * @param userKey    WatchVideoPage.userKey（未使用だが将来用に受け取る）
         * @param when       過去ログを取得する場合の基準日時（この時刻以前のコメントを取得する）。nullなら最新
         */
        public function getNvComment(threadKey: String, targets: Object, language: String, userKey: String, serverUrl: String = "https://public.nvcomment.nicovideo.jp", when: Date = null): void {
            if (threadKey == null || threadKey == "") {
                dispatchEvent(new IOErrorEvent(COMMENT_GET_FAIL, false, false, "nvComment threadKey is null"));
                return;
            }

            var lang: String = (language && language != "") ? language : "ja-jp";
            var body: Object = {
                threadKey: threadKey,
                params: {
                    language: lang,
                    targets: targets
                },
                // 過去ログは additionals.when(UNIX秒)で指定する。旧 waybackkey は不要
                additionals: when != null ? {when: int(when.time / 1000)} : {}
            };

            var base: String = (serverUrl && serverUrl != "") ? serverUrl : "https://public.nvcomment.nicovideo.jp";
            var url: String = base + "/v1/threads";
            var req: URLRequest = new URLRequest(url);
            req.method = "POST";
            req.requestHeaders = [
                new URLRequestHeader("Content-Type", "application/json"),
                new URLRequestHeader("Accept", "application/json, */*;q=0.8"),
                new URLRequestHeader("X-Frontend-Id", "6"),
                new URLRequestHeader("X-Frontend-Version", "0"),
                new URLRequestHeader("X-Niconico-Language", lang),
                new URLRequestHeader("X-Client-Os-Type", "others"),
                new URLRequestHeader("X-Request-With", "https://www.nicovideo.jp")
            ];
            req.data = JSON.stringify(body);

            this._commentLoader = new URLLoader();
            this._commentLoader.dataFormat = URLLoaderDataFormat.TEXT;
            this._commentLoader.addEventListener(Event.COMPLETE, nvCommentComplete);
            this._commentLoader.addEventListener(IOErrorEvent.IO_ERROR, nvCommentError);
            this._commentLoader.addEventListener(SecurityErrorEvent.SECURITY_ERROR, nvCommentError);
            this._commentLoader.addEventListener(HTTPStatusEvent.HTTP_RESPONSE_STATUS,
                function(e: HTTPStatusEvent): void { dispatchEvent(e); }
            );
            this._commentLoader.load(req);
        }

        private function nvCommentComplete(event: Event): void {
            try {
                var json: Object = JSON.parse((event.currentTarget as URLLoader).data);
                if (json.data == null || json.data.threads == null) {
                    // AIR は 4xx でも COMPLETE になることがある。コメント0件と区別するため、xml は null のままにする
                    trace("nvComment error response (non-fatal): " + JSON.stringify(json.meta));
                    dispatchEvent(new Event(COMMENT_GET_SUCCESS));
                    return;
                }
                this._xml = convertNvCommentToXml(json);
                this._commentAnalyzer = new CommentAnalyzer();
                this._commentAnalyzer.analyzeJson(json);
                dispatchEvent(new Event(COMMENT_GET_SUCCESS));
            } catch (e: Error) {
                dispatchEvent(new IOErrorEvent(COMMENT_GET_FAIL, false, false, e.message));
            }
        }

        private function nvCommentError(event: ErrorEvent): void {
            trace("nvCommentError (non-fatal): " + event.text);
            dispatchEvent(new Event(COMMENT_GET_SUCCESS));
        }

        /**
         * nvcomment JSON レスポンスを旧 XML chat 形式に変換する（後方互換性のため）。
         * 旧形式: <packet><chat thread="..." no="1" vpos="100" date="..." user_id="..." ...>本文</chat></packet>
         */
        private function convertNvCommentToXml(json: Object): XML {
            var packet: XML = new XML("<packet/>");
            if (json == null || json.data == null || json.data.threads == null) return packet;

            var threads: Array = json.data.threads as Array;
            for each (var thread: Object in threads) {
                if (thread.comments == null) continue;
                // 最初のアクティブスレッドの ID を _nvThreadId として保存
                if (this._nvThreadId == null && thread.id) {
                    this._nvThreadId = String(thread.id);
                }
                var comments: Array = thread.comments as Array;
                for each (var c: Object in comments) {
                    var chat: XML = new XML("<chat/>");
                    chat.@thread = thread.id ? String(thread.id) : "";
                    chat.@no = int(c.no || 0);
                    chat.@vpos = int(Math.round(Number(c.vposMs) / 10));
                    if (c.postedAt) {
                        try {
                            var postedStr: String = String(c.postedAt);
                            var isoRe: RegExp = /^(\d{4})-(\d{2})-(\d{2})T(\d{2}):(\d{2}):(\d{2})([+-])(\d{2}):(\d{2})/;
                            var im: Array = isoRe.exec(postedStr);
                            if (im != null) {
                                var utcMs: Number = Date.UTC(int(im[1]), int(im[2]) - 1, int(im[3]),
                                                             int(im[4]), int(im[5]), int(im[6]));
                                var offSign: int = (im[7] == "+") ? -1 : 1;
                                utcMs += offSign * (int(im[8]) * 60 + int(im[9])) * 60000;
                                chat.@date = int(utcMs / 1000);
                            }
                        } catch (e: Error) {}
                    }
                    chat.@user_id = c.userId ? String(c.userId) : "";
                    chat.@premium = Boolean(c.isPremium) ? 1 : 0;
                    if (c.commands && (c.commands as Array).length > 0) {
                        chat.@mail = (c.commands as Array).join(" ");
                    }
                    if (thread.fork == "owner") {
                        chat.@fork = 1;
                    }
                    if (c.anonymity) {
                        chat.@anonymity = 1;
                    }
                    var body: String = c.body ? String(c.body) : "";
                    // 特殊文字をエスケープして XML テキストノードとして追加
                    chat.appendChild(body.replace(/&/g, "&amp;").replace(/</g, "&lt;").replace(/>/g, "&gt;"));
                    packet.appendChild(chat);
                }
            }
            return packet;
        }

    }
}