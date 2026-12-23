using System.Net;
using System.Text.Json;

namespace BoomBoom.Logic;

/// <summary>A published version of the app.</summary>
public sealed record Release(
    string Version, long Build, string Date, string Url, string Sha256, long Size, string Page, IReadOnlyList<string> Notes)
{
    public IReadOnlyList<string> Notes { get; init => field = BoomBoom.Core.ValueList.Of(value); } =
        BoomBoom.Core.ValueList.Of(Notes);
}

public abstract record UpdateState
{
    public sealed record Idle : UpdateState;
    public sealed record Checking : UpdateState;
    public sealed record Available(Release Release) : UpdateState;
    public sealed record UpToDate : UpdateState;
    public sealed record Failed : UpdateState;
}

/// <summary>
/// Looks whether a newer build is published: shortly after the start, every six hours, and when the listener asks.
/// By itself it speaks only of a newer one.
/// </summary>
public sealed class UpdateStore : IDisposable
{
    private const string Address = "https://getboomboom.vercel.app/releases.json";
    private const int LargestBytes = 64 * 1024;
    private const string LaterBuildKey = "update.laterBuild";
    private const string LaterUntilKey = "update.laterUntil";
    private static readonly TimeSpan Quiet = TimeSpan.FromHours(24);

    private readonly long build;
    private readonly IKeyValueStore storage;
    private readonly TimeProvider time;
    private readonly HttpClient client;
    private readonly Uri address;
    private readonly CancellationTokenSource stop = new();
    private Task? running;
    private bool isAsked;
    private bool isStarted;

    /// <param name="build">The app's own build number.</param>
    public UpdateStore(long build, IKeyValueStore storage, HttpMessageHandler? handler = null, Uri? address = null, TimeProvider? time = null)
    {
        this.build = build;
        this.storage = storage;
        this.time = time ?? TimeProvider.System;
        this.address = address ?? new Uri(Address);
        // No cookies and no following elsewhere: the request says nothing about who asks.
        client = new HttpClient(handler ?? new HttpClientHandler { AllowAutoRedirect = false, UseCookies = false });
    }

    /// <summary>The newer version last heard of.</summary>
    private Release? known;

    public Observable<UpdateState> State { get; } = new(new UpdateState.Idle());

    /// <summary>The release to tell the listener about now; null while they asked for later.</summary>
    public Observable<Release?> Prompt { get; } = new(null);

    public void Start()
    {
        if (isStarted) return;
        isStarted = true;
        _ = WatchAsync();
    }

    /// <summary>The listener asked: the answer is told either way.</summary>
    public Task CheckAsync(CancellationToken cancel = default)
    {
        isAsked = true;
        Set(new UpdateState.Checking());
        return Look().WaitAsync(cancel);
    }

    public void Later()
    {
        if (Prompt.Value is not { } release) return;
        storage.Set(LaterBuildKey, release.Build);
        storage.Set(LaterUntilKey, time.Now() + (long)Quiet.TotalMilliseconds);
        Prompt.Value = null;
    }

    public void Dispose()
    {
        stop.Cancel();
        client.Dispose();
    }

    private async Task WatchAsync()
    {
        try
        {
            for (var wait = TimeSpan.FromSeconds(10); ; wait = TimeSpan.FromHours(6))
            {
                await Task.Delay(wait, time, stop.Token);
                await Look();
            }
        }
        catch (OperationCanceledException)
        {
        }
    }

    private Task Look()
    {
        if (running is null or { IsCompleted: true }) running = LookAsync();
        return running;
    }

    private async Task LookAsync()
    {
        var (release, isNone) = await FetchAsync();
        var asked = isAsked;
        isAsked = false;
        if (stop.IsCancellationRequested) return;
        if (release is null && !isNone)
        {
            // Nothing was learnt: an update that is known stays on offer.
            if (asked) Set(known is null ? new UpdateState.Failed() : new UpdateState.Available(known), byHand: true);
        }
        else if (release?.Build > build) Set(new UpdateState.Available(release), byHand: asked);
        else Set(asked ? new UpdateState.UpToDate() : new UpdateState.Idle());
    }

    private void Set(UpdateState state, bool byHand = false)
    {
        State.Value = state;
        // Looking again does not take a shown prompt away.
        if (state is UpdateState.Checking) return;
        known = (state as UpdateState.Available)?.Release;
        Prompt.Value = known is not null && (byHand || !IsQuietAbout(known.Build)) ? known : null;
    }

    private bool IsQuietAbout(long newer)
    {
        if (storage.GetLong(LaterBuildKey) != newer || storage.GetLong(LaterUntilKey) is not { } until) return false;
        var left = until - time.Now();
        // More than a day left means the clock was set back.
        return left > 0 && left <= (long)Quiet.TotalMilliseconds;
    }

    /// <summary>
    /// No release for no network and for every answer that is not exactly what is expected. "None" is a sound list that has
    /// nothing for Windows.
    /// </summary>
    private async Task<(Release? Release, bool IsNone)> FetchAsync()
    {
        try
        {
            using var limit = new CancellationTokenSource(TimeSpan.FromSeconds(30), time);
            using var either = CancellationTokenSource.CreateLinkedTokenSource(limit.Token, stop.Token);
            using var request = new HttpRequestMessage(HttpMethod.Get, address);
            using var response = await client.SendAsync(request, HttpCompletionOption.ResponseHeadersRead, either.Token);
            if (response.StatusCode != HttpStatusCode.OK) return default;
            await using var body = await response.Content.ReadAsStreamAsync(either.Token);
            var bytes = new byte[LargestBytes + 1];
            var length = await body.ReadAtLeastAsync(bytes, bytes.Length, throwOnEndOfStream: false, either.Token);
            if (length > LargestBytes) return default;
            using var document = JsonDocument.Parse(new MemoryStream(bytes, 0, length));
            var root = document.RootElement;
            if (root.ValueKind == JsonValueKind.Object && !root.TryGetProperty("windows", out _)) return (null, true);
            return (Read(root), false);
        }
        catch (Exception)
        {
            // Whatever goes wrong on the way, there is nothing to tell the listener by itself.
            return default;
        }
    }

    /// <summary>A wrong type or a missing name throws, which the caller takes as no answer.</summary>
    private static Release? Read(JsonElement root)
    {
        var windows = root.GetProperty("windows");
        string Text(string name) => windows.GetProperty(name).GetString() ?? throw new FormatException(name);
        var release = new Release(
            Text("version"),
            windows.GetProperty("build").GetInt64(),
            Text("date"),
            Text("url"),
            Text("sha256"),
            windows.GetProperty("size").GetInt64(),
            Text("page"),
            [.. windows.GetProperty("notes").EnumerateArray().Select(n => n.GetString() ?? throw new FormatException("notes"))]);
        var isSound = IsOurs(release.Url) && IsOurs(release.Page) && release.Size > 0
            && release.Sha256.Length == 64 && release.Sha256.All(char.IsAsciiHexDigit);
        return isSound ? release : null;
    }

    private static bool IsOurs(string text) =>
        Uri.TryCreate(text, UriKind.Absolute, out var url) && url.Scheme == Uri.UriSchemeHttps && url.IsDefaultPort
        && url.UserInfo.Length == 0
        // Everybody has pages on GitHub.
        && (url.Host == "getboomboom.vercel.app" || (url.Host == "github.com" && url.AbsolutePath.StartsWith("/tohin003/BoomBoom/", StringComparison.Ordinal)));
}
