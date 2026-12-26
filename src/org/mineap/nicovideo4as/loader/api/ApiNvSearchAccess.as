package org.mineap.nicovideo4as.loader.api {
    import flash.net.URLLoader;
    import flash.net.URLRequest;
    import flash.net.URLRequestHeader;
    import flash.net.URLVariables;

    import org.mineap.nicovideo4as.model.search.SearchOrderType;
    import org.mineap.nicovideo4as.model.search.SearchSortType;
    import org.mineap.nicovideo4as.model.search.SearchType;

    /**
     * nvapi の動画検索にアクセスするクラスです。
     * スナップショット検索API(ApiSearchAccess)に接続できない環境で、代わりに使います。
     */
    public class ApiNvSearchAccess extends URLLoader {
        public static const SEARCH_API_ACCESS_URL: String = "https://nvapi.nicovideo.jp/v2/search/video";

        /** 1ページあたりの取得件数 */
        public static const PAGE_SIZE: int = 100;

        /** 取得できる最大のページ番号。これを超えると INVALID_PARAMETER(400) になる */
        public static const MAX_PAGE: int = 50;

        public function ApiNvSearchAccess(request: URLRequest = null) {
            super(request);
        }

        public function search(type: SearchType, target: String, page: int, sort: SearchSortType, order: SearchOrderType): void {

            var variables: URLVariables = new URLVariables();
            if (type == SearchType.TAG) {
                variables.tag = target;
            } else {
                variables.keyword = target;
            }
            variables.sortKey = convertSortKey(sort);
            variables.sortOrder = (order == SearchOrderType.ASCENDING) ? "asc" : "desc";
            variables.page = page;
            variables.pageSize = PAGE_SIZE;

            var req: URLRequest = new URLRequest(SEARCH_API_ACCESS_URL);
            req.data = variables;
            req.method = "GET";
            // 応答が無いまま待ち続けないようにする(ミリ秒)
            req.idleTimeout = 15000;
            req.requestHeaders = [
                new URLRequestHeader("X-Frontend-Id", "6"),
                new URLRequestHeader("X-Frontend-Version", "0"),
                new URLRequestHeader("X-Niconico-Language", "ja-jp")
            ];

            this.load(req);

        }

        private static function convertSortKey(sort: SearchSortType): String {
            switch (sort) {
                case SearchSortType.NEW_COMMENT:
                    return "lastCommentTime";
                case SearchSortType.VIEW_COUNTER:
                    return "viewCount";
                case SearchSortType.NUM_RES:
                    return "commentCount";
                case SearchSortType.FIRST_RETRIVE:
                    return "registeredAt";
                case SearchSortType.LENGTH:
                    return "duration";
                default:
                    return "mylistCount";
            }
        }

    }
}
