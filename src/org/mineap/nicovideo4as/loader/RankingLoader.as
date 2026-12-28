package org.mineap.nicovideo4as.loader {
    import flash.events.ErrorEvent;
    import flash.events.Event;
    import flash.events.EventDispatcher;
    import flash.events.HTTPStatusEvent;
    import flash.events.IOErrorEvent;
    import flash.events.SecurityErrorEvent;
    import flash.net.URLLoader;
    import flash.net.URLRequest;
    import flash.net.URLRequestHeader;

    import org.mineap.nicovideo4as.model.NicoRankingUrl;

    /**
     * ニコニコ動画のランキングRSSへのアクセスを担当するクラスです。
     *
     * @author shiraminekeisuke(MineAP)
     */
    public class RankingLoader extends URLLoader {

        /**
         *
         * @param request
         *
         */
        public function RankingLoader(request: URLRequest = null) {
            if (request != null) {
                this.load(request);
            }
        }

        /**
         * 指定された期間、種別からURLを生成し、ランキングにアクセスします。
         * 期間、種別は{@link NicoRankingUrl}を参照してください。
         *
         * @param term NicoRankingUrlクラスの期間に関するプロパティを参照してください。
         * @param genre カテゴリを表す文字列を指定します。例えば"all"や"music"です。デフォルトではall（総合）です。
         * @param tag
         * @param pageCount ページ番号 「?page=」の後に付ける数字を指定します。0および1の場合は1ページ目です。デフォルトでは1です。
         *
         */
        public function getRanking(term: String, genre: String = "all", tag: String = null, pageCount: int = 1): void {
            var request: URLRequest;
            if (term === NicoRankingUrl.NEW_ARRIVAL) {
                // URLに「?」があると、AIRは request.data を「&」なしで連結してしまうため、page はURLに直接付ける
                var url: String = NicoRankingUrl.getNicoRankingUrl(genre, term, tag, false);
                if (pageCount > 1) {
                    url += (url.charAt(url.length - 1) == "?" ? "" : "&") + "page=" + pageCount;
                }
                request = new URLRequest(url);
                request.requestHeaders = [
                    new URLRequestHeader("X-Frontend-Id", "6"),
                    new URLRequestHeader("X-Frontend-Version", "0"),
                    new URLRequestHeader("X-Client-Os-Type", "others"),
                    new URLRequestHeader("X-Niconico-Language", "ja-jp")
                ];
            } else {
                request = new URLRequest(NicoRankingUrl.getNvApiRankingUrl(genre, term));
                request.requestHeaders = [
                    new URLRequestHeader("X-Frontend-Id", "6"),
                    new URLRequestHeader("X-Frontend-Version", "0"),
                    new URLRequestHeader("X-Client-Os-Type", "others"),
                    new URLRequestHeader("X-Niconico-Language", "ja-jp"),
                    new URLRequestHeader("Accept", "application/json, */*;q=0.8")
                ];
            }
            this.load(request);
        }
    }
}