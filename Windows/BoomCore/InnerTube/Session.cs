namespace BoomBoom.Core;

// The contract between the hidden browser (which owns the Google sign-in) and the data client.

/// What a request to YouTube Music's web API needs to look like the web app's own request.
public sealed record InnerTubeSession(
    // INNERTUBE_CLIENT_VERSION of the WEB_REMIX client, as the live page reports it ("1.20261105.01.00").
    string ClientVersion,
    // VISITOR_DATA: sent as X-Goog-Visitor-Id and in the request context.
    string? VisitorData = null,
    string Language = "en",
    string Region = "US",
    string UserAgent = InnerTubeSession.DesktopSafariUserAgent,
    // The .youtube.com cookies by name. Empty when signed out.
    IReadOnlyDictionary<string, string>? Cookies = null,
    // X-Goog-AuthUser: which of the browser's Google accounts.
    string AuthUser = "0",
    // A brand account's id (DELEGATED_SESSION_ID), sent as context.user.onBehalfOfUser.
    string? OnBehalfOfUser = null,
    // The browser profile the cookies are from. Never sent.
    string? Profile = null)
{
    /// The hidden browser and the data client present themselves as desktop Safari, so both get the same web app.
    /// (The page script and the web app do not mind that the WebView is really Chromium.)
    public const string DesktopSafariUserAgent =
        "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) " +
        "Version/26.0 Safari/605.1.15";

    public IReadOnlyDictionary<string, string> Cookies { get; init; } = Cookies ?? new Dictionary<string, string>();

    /// The cookie the SAPISIDHASH authorization is computed from.
    public string? Sapisid =>
        Cookies.TryGetValue("SAPISID", out var first) ? first : Cookies.GetValueOrDefault("__Secure-3PAPISID");

    public bool IsSignedIn => Sapisid != null;

    // The generated ToString would print the cookies into any log that formats a session.
    public override string ToString() => $"InnerTubeSession({ClientVersion}, signed {(IsSignedIn ? "in" : "out")})";
}

/// Supplies the session for each request. In the app this is backed by the hidden browser; in tests and before the
/// browser has loaded, by BootstrapSessionProvider (signed out).
public interface IInnerTubeSessionProviding
{
    Task<InnerTubeSession> CurrentSessionAsync(CancellationToken cancel = default);
}
