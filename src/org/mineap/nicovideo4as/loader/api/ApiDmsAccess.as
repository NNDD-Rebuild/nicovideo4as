package org.mineap.nicovideo4as.loader.api {
    import flash.events.HTTPStatusEvent;
    import flash.net.URLLoader;
    import flash.net.URLRequest;
    import flash.net.URLRequestHeader;

    import org.mineap.nicovideo4as.Login;

    public class ApiDmsAccess extends URLLoader {

        /** 応答で受け取った、CDN への視聴許可の Cookie (domand_bid=...)。受け取っていなければ null */
        public var domandCookie: String = null;

        private static const BASE_URL: String =
            "https://nvapi.nicovideo.jp/v1/watch/";

        /**
         * @param actionTrackId watchページ取得時にサーバーが発行した watchTrackId
         *   (WatchVideoPage.watchTrackId)。クライアント側で自前生成したIDを使うと
         *   INVALID_PARAMETER(400)になる。
         */
        public function createDmsSession(
            videoId: String,
            accessRightKey: String,
            videoStreamId: String,
            audioStreamId: String,
            actionTrackId: String,
            useLogin: Boolean = false
        ): void {
            this.domandCookie = null;
            addEventListener(HTTPStatusEvent.HTTP_RESPONSE_STATUS, readDomandCookie);
            var req: URLRequest = new URLRequest(
                BASE_URL + encodeURIComponent(videoId) + "/access-rights/hls?actionTrackId=" + actionTrackId
            );
            req.method = "POST";
            req.data = JSON.stringify({"outputs": [[videoStreamId, audioStreamId]]});
            req.requestHeaders = [
                new URLRequestHeader("X-Access-Right-Key", accessRightKey),
                // 実ブラウザはこのAPI呼び出し時 "nicovideo" 固定文字列を送る
                // (視聴ログ用heartbeat呼び出し時のみ Referer相当のURLを送る)。
                new URLRequestHeader("X-Request-With", "nicovideo"),
                new URLRequestHeader("X-Frontend-Id", "6"),
                new URLRequestHeader("X-Frontend-Version", "0"),
                new URLRequestHeader("Content-Type", "application/json"),
                new URLRequestHeader("Accept", "application/json;charset=utf-8")
            ];
            // Cookie 管理は AIR に任せる。レスポンスの domand_bid が CDN への視聴許可になるため、
            // manageCookies を false にして user_session を手動で付けると、再生用の CDN リクエストが拒否される。
            // ログイン側の画質を使うときは user_session を付ける。このとき AIR は Cookie を保存しないので、
            // domand_bid は domandCookie から取り出して、CDN へのリクエストに自分で付ける。
            if (useLogin) {
                Login.applySessionTo(req);
            }
            this.load(req);
        }

        private function readDomandCookie(event: HTTPStatusEvent): void {
            for each (var header: URLRequestHeader in event.responseHeaders) {
                if (header.name.toLowerCase() != "set-cookie") {
                    continue;
                }
                var result: Array = /domand_bid=[^;,\s]+/.exec(header.value);
                if (result != null) {
                    this.domandCookie = result[0];
                }
            }
        }
    }
}
