using System;
using System.Collections.Generic;
using System.IO;
using System.Net;
using System.Net.Http;
using System.Net.Http.Headers;
using System.Security.Authentication;
using System.Text.RegularExpressions;
using System.Threading;
using System.Threading.Tasks;

namespace CtrlAltChill
{
    public sealed class OnlineTip
    {
        public string Text { get; private set; }
        public string Source { get; private set; }

        internal OnlineTip(string text, string source)
        {
            Text = text;
            Source = source;
        }
    }

    public static class OnlineTips
    {
        internal const string HseUrl = "https://www.hse.gov.uk/contact/faqs/vdubreaks.htm";
        internal const string NihUrl = "https://ors.od.nih.gov/sr/ds/HealthAndWellness/Ergonomics/Pages/exercises.aspx";
        private static readonly HttpClient Client = CreateClient();
        private static readonly object CacheLock = new object();
        private static Task<OnlineTip[]> latest;
        private static DateTime refreshAfter;

        public static Task<OnlineTip[]> FetchAsync()
        {
            lock (CacheLock)
            {
                if (latest == null || (latest.IsCompleted && DateTime.UtcNow >= refreshAfter))
                    latest = RefreshAsync();
                return latest;
            }
        }

        private static async Task<OnlineTip[]> RefreshAsync()
        {
            OnlineTip[][] groups;
            using (var deadline = new CancellationTokenSource(TimeSpan.FromSeconds(8)))
            {
                groups = await Task.WhenAll(FetchPageAsync(HseUrl, deadline.Token),
                    FetchPageAsync(NihUrl, deadline.Token)).ConfigureAwait(false);
            }
            var tips = new List<OnlineTip>();
            foreach (var group in groups) tips.AddRange(group);

            lock (CacheLock)
            {
                bool bothAvailable = groups[0].Length > 0 && groups[1].Length > 0;
                refreshAfter = DateTime.UtcNow + (bothAvailable ? TimeSpan.FromHours(6) : TimeSpan.FromMinutes(15));
            }
            return tips.ToArray();
        }

        private static async Task<OnlineTip[]> FetchPageAsync(string url, CancellationToken cancellation)
        {
            try
            {
                using (var response = await Client.GetAsync(url, cancellation).ConfigureAwait(false))
                {
                    if (response.IsSuccessStatusCode)
                    {
                        string html = await response.Content.ReadAsStringAsync().ConfigureAwait(false);
                        return ReadPage(url, html);
                    }
                }
            }
            catch (OperationCanceledException) { }
            catch (HttpRequestException) { }
            catch (IOException) { }
            return new OnlineTip[0];
        }

        internal static OnlineTip[] ReadPage(string url, string html)
        {
            // Only approved Chinese prompts whose topics still appear in the source are displayed.
            if (url != HseUrl && url != NihUrl) return new OnlineTip[0];
            string section = url == HseUrl ? @"<main\b[^>]*>([\s\S]*?)</main\s*>" :
                @"<section\b[^>]*\bclass\s*=\s*[""'][^""']*\bgrouped-links\b[^""']*[""'][^>]*>([\s\S]*?)</section\s*>";
            var article = Regex.Match(html ?? "", section, RegexOptions.IgnoreCase);
            string content = Regex.Replace(article.Groups[1].Value,
                @"<!--[\s\S]*?-->|<(script|style|noscript)\b[^>]*>[\s\S]*?</\1\s*>", " ", RegexOptions.IgnoreCase);
            content = WebUtility.HtmlDecode(Regex.Replace(content, @"<[^>]*>", " "));
            content = Regex.Replace(content, @"\s+", " ");
            var tips = new List<OnlineTip>();
            if (url == HseUrl)
            {
                const string source = "英国 HSE";
                AddIfPresent(tips, source, content, "eyes on distant objects", "把目光从屏幕移开，看看窗外或室内远处。");
                AddIfPresent(tips, source, content, "include blinking", "离开屏幕片刻，轻轻眨几下眼。");
                AddIfPresent(tips, source, content, "vary their posture", "换一个舒适的姿势，让身体松一松。");
            }
            else
            {
                const string source = "美国 NIH";
                AddIfPresent(tips, source, content, "shoulder shrug", "轻轻抬肩，再慢慢放下，松一松肩膀。");
                AddIfPresent(tips, source, content, "foot rotation", "坐稳后慢慢转动脚踝，左右脚各活动一下。");
                AddIfPresent(tips, source, content, "hand shake", "让双臂自然垂下，朝下轻轻甩甩手。");
                AddIfPresent(tips, source, content, "hand massage", "用另一只手轻轻揉一揉掌心，然后换手。");
            }
            return tips.ToArray();
        }

        private static void AddIfPresent(List<OnlineTip> tips, string source, string content, string phrase, string prompt)
        {
            if (content.IndexOf(phrase, StringComparison.OrdinalIgnoreCase) >= 0)
                tips.Add(new OnlineTip(prompt, source));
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
            client.MaxResponseContentBufferSize = 512 * 1024;
            client.DefaultRequestHeaders.CacheControl = new CacheControlHeaderValue { NoCache = true };
            client.DefaultRequestHeaders.Accept.ParseAdd("text/html");
            return client;
        }
    }
}
