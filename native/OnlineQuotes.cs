using System;
using System.Collections.Generic;
using System.IO;
using System.Net;
using System.Net.Http;
using System.Runtime.Serialization;
using System.Runtime.Serialization.Json;
using System.Security.Authentication;
using System.Text;
using System.Text.RegularExpressions;
using System.Threading;
using System.Threading.Tasks;

namespace CtrlAltChill
{
    public sealed class OnlineQuote
    {
        public string Text { get; private set; }
        public string Source { get; private set; }
        public string SourceUrl { get; private set; }

        internal OnlineQuote(string text, Uri source)
        {
            Text = text;
            string host = source.IdnHost;
            Source = host.StartsWith("www.", StringComparison.OrdinalIgnoreCase) ? host.Substring(4) : host;
            SourceUrl = source.AbsoluteUri;
        }
    }

    public static class OnlineQuotes
    {
        private const string Endpoint = "https://mcp.exa.ai/mcp?tools=web_search_exa";
        // Only these phrases leave the computer. The service never receives the user's quotes or settings.
        private static readonly string[] Queries =
        {
            "打工人 不必内卷 准点下班 好好休息 文案 短句",
            "打工人 反内耗 工作不是生活的全部 好好休息 语录 短句",
            "拒绝无效加班 到点下班 工作生活边界 打工人 说说",
            "工作别硬撑 别透支自己 打工人 好好休息 短句",
            "别把加班当努力 准时下班 打工人 职场 短句",
            "上班归上班 下班归自己 职场反内卷 休息 短句"
        };
        private static readonly HttpClient Client = CreateClient();
        private static readonly Regex PageBoundary = new Regex(@"(?m)(?=^Title:[^\r\n]*\r?\nURL:[ \t])");
        private static readonly Regex PageUrl = new Regex(@"(?m)^URL:[ \t]*(https?://[^\s]+)[ \t]*\r?$");
        private static readonly Regex PageExcerpt = new Regex(@"(?m)^(?:Highlights|Text):[ \t]*");
        private static readonly Regex InlineQuote = new Regex("“([^”]+)”|「([^」]+)」");
        private static readonly Regex CompleteSentence = new Regex(@"[^。！？!?；;…]+[。！？!?]+");
        private static readonly Regex ListMarker = new Regex(@"^(?:[>\s*#•·✨\-]+|[（(]?\d{1,2}[.、)）]\s*)+");
        private static readonly Regex WorkCue = new Regex(@"打工|上班|下班|加班|工作|职场|办公室|工位|内卷|内耗|熬夜|绩效|工时|工资|努力|拼命|忙碌|透支");
        private static readonly Regex RestCue = new Regex(
            @"(?:别|不要|不必|不用|无需|拒绝|反对|停止|少|没必要|不该).{0,8}(?:内卷|内耗|加班|熬夜|硬撑|透支|累坏|拼命)|" +
            @"(?:该|按时|准时|准点|到点|早点|按点|正常)(?:地)?(?:下班|休息)|" +
            @"(?:好好|安心|多|适当|值得|可以|需要)休息|累了.{0,5}(?:休息|歇一歇)|休息.{0,8}(?:必要|权利|理所当然|重要)|" +
            @"(?:工作|加班|忙碌).{0,6}(?:不是|不等于|不必).{0,9}(?:一切|全部|努力|能力|证明|生活)|工作只?是工作|" +
            @"下班后?.{0,12}(?:明天|自己的时间|留给自己|属于自己|生活|做自己)|把自己.{0,5}还给自己|不是.{0,7}(?:燃烧|牺牲|透支)自己");
        private static readonly Regex SkipCue = new Regex(
            @"\[|\]|[<>{}|/\\`]|\.\.\.|…|文案|短句|语录|合集|句子|精选|推荐|转载|来源|链接|知乎|小红书|点击|标题|据报道|问卷|研究显示|" +
            @"喝[口杯点]?水|接杯水|走[几两]?步|散散?步|深呼吸|拉伸|伸展|眼睛|抬肩|伸懒腰|猝死|自杀|去死|废物|" +
            @"为了更好地工作|为了更努力|加班光荣|以加班为荣|必须加班|自愿加班|拼到最后");
        private static readonly object HistoryLock = new object();
        private static readonly Random Shuffle = new Random();
        private static readonly Queue<string> Recent = new Queue<string>();
        private static readonly HashSet<string> Seen = new HashSet<string>(StringComparer.Ordinal);
        private static int queryIndex = -1;

        public static async Task<OnlineQuote> FetchAsync()
        {
            using (var timeout = new CancellationTokenSource(TimeSpan.FromSeconds(8)))
            {
                for (int attempt = 0; attempt < 2; attempt++)
                {
                    int next = (Interlocked.Increment(ref queryIndex) & Int32.MaxValue) % Queries.Length;
                    var pool = await SearchAsync(Queries[next], timeout.Token).ConfigureAwait(false);
                    if (pool == null) return null;
                    var quote = Pick(pool);
                    if (quote != null) return quote;
                }
            }
            return null;
        }

        private static async Task<OnlineQuote[]> SearchAsync(string query, CancellationToken cancellation)
        {
            try
            {
                using (var payload = new StringContent(BuildRequest(query), Encoding.UTF8, "application/json"))
                using (var response = await Client.PostAsync(Endpoint, payload, cancellation).ConfigureAwait(false))
                {
                    if (response.IsSuccessStatusCode)
                    {
                        var wire = await response.Content.ReadAsStringAsync().ConfigureAwait(false);
                        return ReadSearchResponse(wire);
                    }
                }
            }
            catch (OperationCanceledException) { }
            catch (HttpRequestException) { }
            catch (IOException) { }
            return null;
        }

        private static string BuildRequest(string query)
        {
            using (var stream = new MemoryStream())
            {
                new DataContractJsonSerializer(typeof(string)).WriteObject(stream, query);
                string quotedQuery = Encoding.UTF8.GetString(stream.ToArray());
                return "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"tools/call\",\"params\":{" +
                    "\"name\":\"web_search_exa\",\"arguments\":{\"query\":" + quotedQuery +
                    ",\"numResults\":6,\"type\":\"fast\",\"contextMaxCharacters\":6500}}}";
            }
        }

        internal static OnlineQuote[] ReadSearchResponse(string wire)
        {
            var quotes = new List<OnlineQuote>();
            var keys = new HashSet<string>(StringComparer.Ordinal);
            if (String.IsNullOrWhiteSpace(wire)) return quotes.ToArray();
            if (wire.TrimStart().StartsWith("{", StringComparison.Ordinal))
                AddRpcMessage(wire, quotes, keys);
            else
            {
                // Streamable HTTP may return a JSON response or one or more SSE data events.
                using (var lines = new StringReader(wire))
                {
                    var data = new StringBuilder();
                    string line;
                    while ((line = lines.ReadLine()) != null)
                    {
                        if (line.StartsWith("data:", StringComparison.Ordinal))
                            data.AppendLine(line.Substring(5).TrimStart(' '));
                        else if (line.Length == 0 && data.Length > 0)
                        {
                            AddRpcMessage(data.ToString(), quotes, keys);
                            data.Clear();
                        }
                    }
                    if (data.Length > 0) AddRpcMessage(data.ToString(), quotes, keys);
                }
            }
            return quotes.ToArray();
        }

        private static void AddRpcMessage(string message, List<OnlineQuote> quotes, HashSet<string> keys)
        {
            SearchReply reply;
            try
            {
                using (var json = new MemoryStream(Encoding.UTF8.GetBytes(message)))
                    reply = (SearchReply)new DataContractJsonSerializer(typeof(SearchReply)).ReadObject(json);
            }
            catch (SerializationException) { return; }
            if (reply == null || reply.Result == null || reply.Result.IsError || reply.Result.Content == null) return;

            foreach (var item in reply.Result.Content)
            {
                if (item == null || item.Type != "text" || String.IsNullOrWhiteSpace(item.Text)) continue;
                foreach (string page in PageBoundary.Split(item.Text))
                {
                    var url = PageUrl.Match(page);
                    var excerpt = PageExcerpt.Match(page);
                    Uri source;
                    if (!url.Success || !excerpt.Success || excerpt.Index < url.Index ||
                        !Uri.TryCreate(url.Groups[1].Value, UriKind.Absolute, out source) ||
                        source.HostNameType != UriHostNameType.Dns || source.UserInfo.Length != 0)
                        continue;
                    AddExcerpt(page.Substring(excerpt.Index + excerpt.Length), source, quotes, keys);
                }
            }
        }

        private static void AddExcerpt(string excerpt, Uri source, List<OnlineQuote> quotes, HashSet<string> keys)
        {
            using (var lines = new StringReader(excerpt))
            {
                string line;
                while ((line = lines.ReadLine()) != null)
                {
                    line = ListMarker.Replace(WebUtility.HtmlDecode(line).Trim(), "").Trim();
                    if (TryAddQuote(line, source, quotes, keys)) continue;
                    bool foundInline = false;
                    foreach (Match quote in InlineQuote.Matches(line))
                        foundInline |= TryAddQuote(quote.Groups[1].Success ? quote.Groups[1].Value : quote.Groups[2].Value, source, quotes, keys);
                    if (foundInline) continue;
                    foreach (Match sentence in CompleteSentence.Matches(line))
                        TryAddQuote(sentence.Value, source, quotes, keys);
                }
            }
        }

        private static bool TryAddQuote(string text, Uri source, List<OnlineQuote> quotes, HashSet<string> keys)
        {
            text = Regex.Replace(Regex.Replace(text ?? "", @"\s+", " "), @"[\p{Cc}\p{Cf}]", "")
                .Trim(' ', '"', '\'', '“', '”', '「', '」', '*');
            if (text.Length < 8 || text.Length > 48 || SkipCue.IsMatch(text) ||
                !WorkCue.IsMatch(text) || !RestCue.IsMatch(text))
                return false;
            // Keep the exact excerpt. Normalization is only used to identify duplicates.
            if (keys.Add(QuoteKey(text))) quotes.Add(new OnlineQuote(text, source));
            return true;
        }

        internal static OnlineQuote Pick(OnlineQuote[] pool)
        {
            lock (HistoryLock)
            {
                var fresh = Array.FindAll(pool, quote => !Seen.Contains(QuoteKey(quote.Text)));
                if (fresh.Length == 0) return null;
                var selected = fresh[Shuffle.Next(fresh.Length)];
                string key = QuoteKey(selected.Text);
                Seen.Add(key);
                Recent.Enqueue(key);
                if (Recent.Count > 96) Seen.Remove(Recent.Dequeue());
                return selected;
            }
        }

        private static string QuoteKey(string text)
        {
            return Regex.Replace(text, @"[\s\p{P}]", "");
        }

        private static HttpClient CreateClient()
        {
            var client = new HttpClient(new HttpClientHandler
            {
                AllowAutoRedirect = false,
                UseCookies = false,
                AutomaticDecompression = DecompressionMethods.GZip | DecompressionMethods.Deflate,
                SslProtocols = SslProtocols.Tls12
            });
            client.MaxResponseContentBufferSize = 256 * 1024;
            client.DefaultRequestHeaders.Accept.ParseAdd("application/json");
            client.DefaultRequestHeaders.Accept.ParseAdd("text/event-stream");
            return client;
        }

        [DataContract]
        private sealed class SearchReply
        {
            [DataMember(Name = "result")] public SearchResult Result { get; set; }
        }

        [DataContract]
        private sealed class SearchResult
        {
            [DataMember(Name = "isError")] public bool IsError { get; set; }
            [DataMember(Name = "content")] public SearchContent[] Content { get; set; }
        }

        [DataContract]
        private sealed class SearchContent
        {
            [DataMember(Name = "type")] public string Type { get; set; }
            [DataMember(Name = "text")] public string Text { get; set; }
        }
    }
}
