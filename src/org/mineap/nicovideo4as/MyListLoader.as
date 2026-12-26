package org.mineap.nicovideo4as {

    import flash.events.ErrorEvent;
    import flash.events.Event;
    import flash.events.EventDispatcher;
    import flash.events.HTTPStatusEvent;
    import flash.events.IOErrorEvent;
    import flash.events.SecurityErrorEvent;
    import flash.net.URLLoader;
    import flash.net.URLRequest;
    import flash.net.URLRequestHeader;

    import org.mineap.nicovideo4as.loader.MyListGroupLoader;

    /**
     * マイリストの一覧を取得します
     *
     * @author shiraminekeisuke(MineAP)
     * @deprecated org.mineap.nicovideo4as.loader.MyListLoader
     */
    [Deprecated(replacement="org.mineap.nicovideo4as.loader.MyListLoader")]
    public class MyListLoader extends EventDispatcher {

        public static const GET_MYLISTGROUP_SUCCESS: String = "GetMyListGroupSuccess";

        public static const GET_MYLISTGROUP_FAILURE: String = "GetMyListGroupFailure";

        private var _loader: URLLoader;

        public function MyListLoader() {
            _loader = new URLLoader();
        }

        /**
         * マイリストの一覧を取得します
         * @param videoId 旧APIで使っていた動画ID。現在は使いません
         *
         */
        public function getMyListGroup(videoId: String): void {

            // 旧 www.nicovideo.jp/mylist_add/video/ は廃止されたため、nvapi から取得する
            var urlRequest: URLRequest = new URLRequest(MyListGroupLoader.NICO_MYLIST_GROUP_API_URL);
            urlRequest.requestHeaders = [
                new URLRequestHeader("X-Frontend-Id", "6"),
                new URLRequestHeader("X-Frontend-Version", "0"),
                new URLRequestHeader("X-Niconico-Language", "ja-jp")
            ];
            Login.applySessionTo(urlRequest);

            this._loader.addEventListener(Event.COMPLETE, completeEventHandler);
            this._loader.addEventListener(IOErrorEvent.IO_ERROR, errorEventHandler);
            this._loader.addEventListener(SecurityErrorEvent.SECURITY_ERROR, errorEventHandler);
            this._loader.addEventListener(HTTPStatusEvent.HTTP_RESPONSE_STATUS, httpResponseStatusHandler);
            this._loader.load(urlRequest);

        }

        /**
         *
         * @param event
         *
         */
        private function httpResponseStatusHandler(event: HTTPStatusEvent): void {
            trace(event);
            dispatchEvent(event);
        }

        /**
         *
         * @param event
         *
         */
        public function completeEventHandler(event: Event): void {

            trace(event);
            dispatchEvent(new Event(GET_MYLISTGROUP_SUCCESS));

        }

        /**
         *
         * @param event
         *
         */
        public function errorEventHandler(event: ErrorEvent): void {

            trace(event);
            dispatchEvent(new ErrorEvent(GET_MYLISTGROUP_FAILURE, false, false, event.text));
            close();

        }

        /**
         *
         *
         */
        public function close(): void {
            try {
                this._loader.close();
            } catch (error: Error) {
                trace(error);
            }

        }

        /**
         *
         * @return
         * Array(
         * 　　Array("マイリスト名", "マイリストID"),
         *    Array("マイリスト名", "マイリストID"),
         *    ...
         * )
         */
        public function getMyLists(): Array {
            var myListArray: Array = new Array();

            if (this._loader == null || this._loader.data == null) {
                return myListArray;
            }

            try {
                var json: Object = JSON.parse(String(this._loader.data));
                if (json.data != null) {
                    for each(var mylist: Object in json.data.mylists) {
                        myListArray.push(new Array(String(mylist.name), String(mylist.id)));
                    }
                }
            } catch (error: Error) {
                trace(error.getStackTrace());
            }

            return myListArray;
        }

    }
}
