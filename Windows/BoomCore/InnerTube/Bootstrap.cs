using System.Text.Json;

namespace BoomBoom.Core;

/// A signed-out session read from the YouTube Music start page, for tests and for app start before the hidden
/// browser is ready.
///
/// Fetches https://music.youtube.com/ as desktop Safari, reads INNERTUBE_CLIENT_VERSION and VISITOR_DATA from the
/// page's ytcfg.set({...}), and keeps them for about 12 hours. When the page cannot be read it falls back to a recent
/// known client version (without a visitor id) and tries the page again a few minutes later.
public sealed class BootstrapSessionProvider : IInnerTubeSessionProviding
{
    /// A recent WEB_REMIX version, used when the page cannot be read.
    public const string FallbackClientVersion = "1.20261110.04.00";

    private static readonly TimeSpan RetryInterval = TimeSpan.FromMinutes(5);

    /// The start page's answer: the session, and whether the page could be read.
    private sealed record Fetched(InnerTubeSession Session, bool FromPage);

    /// What the provider has in hand. One of these at a time, so "cached" and "being fetched" cannot disagree.
    private abstract record State
    {
        public sealed record Empty : State;

        /// The start page is being read; everyone who asks meanwhile waits for the same answer.
        public sealed record Fetching(Task<Fetched> Running) : State;

        public sealed record Ready(InnerTubeSession Session, DateTimeOffset ExpiresAt) : State;
    }

    private readonly string language;
    private readonly string region;
    private readonly HttpClient http;
    private readonly TimeSpan refreshInterval;
    private readonly TimeProvider time;
    private readonly Lock gate = new();
    private State state = new State.Empty();

    public BootstrapSessionProvider(string language = "en", string region = "US", HttpMessageHandler? handler = null,
        TimeSpan? refreshInterval = null, TimeProvider? time = null)
    {
        this.language = language;
        this.region = region;
        http = new HttpClient(handler ?? InnerTubeClient.DefaultHandler, disposeHandler: false) { Timeout = Timeout.InfiniteTimeSpan };
        this.refreshInterval = refreshInterval ?? TimeSpan.FromHours(12);
        this.time = time ?? TimeProvider.System;
    }

    public async Task<InnerTubeSession> CurrentSessionAsync(CancellationToken cancel = default)
    {
        Task<Fetched> task;
        lock (gate)
        {
            if (state is State.Ready ready && ready.ExpiresAt > time.GetUtcNow()) return ready.Session;
            if (state is State.Fetching fetching) task = fetching.Running;
            else
            {
                // Not the caller's to cancel: one caller giving up must not cancel the others'.
                task = Task.Run(FetchSessionAsync);
                state = new State.Fetching(task);
            }
        }
        var fetched = await task.WaitAsync(cancel).ConfigureAwait(false);
        // Others may have asked, or invalidated, while this call waited: only the fetch still in progress lands.
        lock (gate)
        {
            if (state is State.Fetching current && ReferenceEquals(current.Running, task))
            {
                state = new State.Ready(fetched.Session, time.GetUtcNow() + (fetched.FromPage ? refreshInterval : RetryInterval));
            }
        }
        cancel.ThrowIfCancellationRequested();
        return fetched.Session;
    }

    /// Forgets the cached session, so the next call reads the page again. A read already under way is left to
    /// finish: its answer is as fresh as a new one would be.
    public void Invalidate()
    {
        lock (gate)
        {
            if (state is State.Ready) state = new State.Empty();
        }
    }

    /// The session from the start page, and whether the page could be read. Never throws.
    private async Task<Fetched> FetchSessionAsync()
    {
        var fallback = new Fetched(new InnerTubeSession(FallbackClientVersion, Language: language, Region: region), false);
        try
        {
            using var request = new HttpRequestMessage(HttpMethod.Get, $"https://music.youtube.com/?hl={language}&gl={region}");
            request.Headers.TryAddWithoutValidation("User-Agent", InnerTubeSession.DesktopSafariUserAgent);
            request.Headers.TryAddWithoutValidation("Accept-Language", language);
            request.Headers.TryAddWithoutValidation("Accept", "text/html,application/xhtml+xml");
            // "Reject all" consent: without it, EU visitors are redirected to consent.youtube.com.
            request.Headers.TryAddWithoutValidation("Cookie", "SOCS=CAI");
            using var limit = new CancellationTokenSource(TimeSpan.FromSeconds(15), time);
            using var response = await http.SendAsync(request, limit.Token).ConfigureAwait(false);
            // The page the request ended on, after any redirect, must still be the music site.
            if (!response.IsSuccessStatusCode || (response.RequestMessage ?? request).RequestUri?.Host != "music.youtube.com")
            {
                return fallback;
            }
            var (version, visitorData) = ParseConfig(await response.Content.ReadAsStringAsync(limit.Token).ConfigureAwait(false));
            return version == null
                ? fallback
                : new Fetched(new InnerTubeSession(version, visitorData, language, region), true);
        }
        catch (Exception)
        {
            return fallback;
        }
    }

    /// INNERTUBE_CLIENT_VERSION and VISITOR_DATA from the ytcfg.set({...}) calls of the page.
    internal static (string? ClientVersion, string? VisitorData) ParseConfig(string html)
    {
        string? clientVersion = null, visitorData = null;
        foreach (var objectText in YtcfgObjects(html))
        {
            try
            {
                var json = Json.Parse(objectText);
                clientVersion ??= json.At("INNERTUBE_CLIENT_VERSION").Text();
                visitorData ??= json.At("VISITOR_DATA").Text() ?? json.At("INNERTUBE_CONTEXT", "client", "visitorData").Text();
            }
            catch (Exception error) when (error is JsonException or InvalidOperationException)
            {
                // Not every ytcfg.set argument is JSON.
            }
        }
        // A page that changed how it calls ytcfg: look for the keys anywhere.
        clientVersion ??= FirstStringValue("INNERTUBE_CLIENT_VERSION", html);
        visitorData ??= FirstStringValue("VISITOR_DATA", html);
        return (clientVersion, visitorData);
    }

    /// The object literals passed to ytcfg.set(, found by matching braces outside of strings.
    internal static List<string> YtcfgObjects(string html)
    {
        const string marker = "ytcfg.set(";
        var objects = new List<string>();
        int searchStart = 0;
        while (true)
        {
            int call = html.IndexOf(marker, searchStart, StringComparison.Ordinal);
            if (call < 0) return objects;
            searchStart = call + marker.Length;
            int open = searchStart;
            while (open < html.Length && char.IsWhiteSpace(html[open])) open++;
            if (open >= html.Length || html[open] != '{') continue;
            int depth = 0;
            bool inString = false, escaped = false;
            for (int index = open; index < html.Length; index++)
            {
                char character = html[index];
                if (inString)
                {
                    if (escaped) escaped = false;
                    else if (character == '\\') escaped = true;
                    else if (character == '"') inString = false;
                }
                else if (character == '"') inString = true;
                else if (character == '{') depth++;
                else if (character == '}' && --depth == 0)
                {
                    objects.Add(html[open..(index + 1)]);
                    searchStart = index + 1;
                    break;
                }
            }
        }
    }

    internal static string? FirstStringValue(string key, string html)
    {
        var marker = $"\"{key}\":\"";
        int keyStart = html.IndexOf(marker, StringComparison.Ordinal);
        if (keyStart < 0) return null;
        int valueStart = keyStart + marker.Length;
        int end = html.IndexOf('"', valueStart);
        return end <= valueStart ? null : html[valueStart..end];
    }
}
