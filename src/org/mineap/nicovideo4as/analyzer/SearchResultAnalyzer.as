package org.mineap.nicovideo4as.analyzer {
    import org.mineap.nicovideo4as.model.search.SearchResultItem;

    /**
     *
     * @author shiraminekeisuke
     *
     */
    public class SearchResultAnalyzer {

        private var _totalCount: int;
        private var _itemList: Vector.<SearchResultItem> = new Vector.<SearchResultItem>();
        private var _status: String;

        public function SearchResultAnalyzer(data: String) {

            var jsonData: Object = JSON.parse(data);

            if (jsonData.meta == null || int(jsonData.meta.status) != 200 || jsonData.data == null) {
                throw new Error("検索APIがエラーを返しました:" + data.substr(0, 200));
            }

            if (!(jsonData.data is Array)) {
                analyzeNvapi(jsonData);
                return;
            }

            this._totalCount = jsonData.meta.totalCount;

            var list: Array = jsonData.data;

            for each(var obj: Object in list) {
                //　説明文
                var description: String = obj.description;

                // 投稿日 (yyyy-mm-dd hh:dd:ss)
                var first_retrieve: String = formatDate(obj.startTime);

                // 動画ID
                var videoId: String = obj.contentId;

                // 直近のコメント数件
                var lastResBody: String = (obj.lastResBody === null) ? "" : obj.lastResBody;

                // 再生時間("6:28")
                var lengthStr: String = formatLength(obj.lengthSeconds);

                // マイリスト数
                var myListCount: int = obj.mylistCounter;

                // コメント数
                var resCount: int = obj.commentCounter;

                // サムネイル画像URL
                var thumbUrl: String = obj.thumbnailUrl;

                // タイトル
                var title: String = obj.title;

                // 再生数
                var view_counter: int = obj.viewCounter;

                var item: SearchResultItem = new SearchResultItem(title, videoId, thumbUrl, first_retrieve, view_counter, myListCount, resCount, lengthStr, lastResBody);

                this._itemList.push(item);
            }

            this._status = jsonData.status;

        }

        /**
         * nvapi (/v2/search/video) の検索結果を解析します。
         * レスポンス: {"meta":{"status":200},"data":{"totalCount":1,"items":[{"id":"sm9","title":"...",...}]}}
         */
        private function analyzeNvapi(jsonData: Object): void {
            this._totalCount = jsonData.data.totalCount;

            for each(var obj: Object in jsonData.data.items) {
                this._itemList.push(new SearchResultItem(
                    obj.title,
                    obj.id,
                    obj.thumbnail != null ? obj.thumbnail.url : null,
                    formatDate(obj.registeredAt),
                    obj.count.view,
                    obj.count.mylist,
                    obj.count.comment,
                    formatLength(obj.duration),
                    obj.latestCommentSummary != null ? obj.latestCommentSummary : ""
                ));
            }

            this._status = String(jsonData.meta.status);
        }

        private static function formatDate(date: String): String {
            return date.replace(/^(\d{4})-(\d{2})-(\d{2})T(\d{2}:\d{2}:\d{2})[-+].+/, "$1年$2月$3日 $4");
        }

        private static function formatLength(seconds: int): String {
            return Math.floor(seconds / 60) + ":" + ("0" + seconds % 60).slice(-2);
        }


        public function get status(): String {
            return _status;
        }

        public function get itemList(): Vector.<SearchResultItem> {
            return _itemList;
        }

        public function get totalCount(): int {
            return _totalCount;
        }

    }
}