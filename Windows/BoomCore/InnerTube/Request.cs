using System.Net.Http.Headers;
using System.Security.Cryptography;
using System.Text;
using System.Text.Json.Nodes;

namespace BoomBoom.Core;

/// Builds requests that look like the YouTube Music web app's own (WEB_REMIX) calls.
internal static class InnerTubeRequest
{
    public const string Origin = "https://music.youtube.com";

    /// X-Youtube-Client-Name of WEB_REMIX.
    public const string ClientNameNumber = "67";

    public static Uri Url(string endpoint) => new($"{Origin}/youtubei/v1/{endpoint}?prettyPrint=false");

    /// The context every call carries: the client, the language and region, and the brand account if any.
    public static JsonObject Context(InnerTubeSession session)
    {
        var client = new JsonObject
        {
            ["clientName"] = "WEB_REMIX",
            ["clientVersion"] = session.ClientVersion,
            ["hl"] = session.Language,
            ["gl"] = session.Region,
        };
        client["visitorData"] = session.VisitorData;
        var user = new JsonObject();
        if (session.OnBehalfOfUser is { Length: > 0 } brand) user["onBehalfOfUser"] = brand;
        return new JsonObject { ["client"] = client, ["user"] = user };
    }

    /// The POST for the endpoint. Cookies are never taken from a jar: the session's own go in the header (only when
    /// signed in). The caller sets the timeouts.
    public static HttpRequestMessage Make(string endpoint, JsonObject body, InnerTubeSession session, long nowSeconds)
    {
        var fullBody = (JsonObject)body.DeepClone();
        fullBody["context"] = Context(session);
        var content = new ByteArrayContent(Encoding.UTF8.GetBytes(Json.Sorted(fullBody)));
        content.Headers.ContentType = new MediaTypeHeaderValue("application/json");
        var request = new HttpRequestMessage(HttpMethod.Post, Url(endpoint))
        {
            Content = content,
            Version = System.Net.HttpVersion.Version20,
            VersionPolicy = HttpVersionPolicy.RequestVersionOrLower,
        };
        foreach (var (name, value) in Headers(session, nowSeconds))
        {
            // A header value with a line break or non-ASCII text would be an injection or an exception later.
            if (value.Any(c => c is (< ' ' and not '\t') or > '~'))
            {
                request.Dispose();
                throw new MusicApiException.Unreadable($"{endpoint}: bad request header");
            }
            request.Headers.TryAddWithoutValidation(name, value);
        }
        return request;
    }

    public static List<(string Name, string Value)> Headers(InnerTubeSession session, long nowSeconds)
    {
        // Content-Type goes with the content, not the request's own headers.
        List<(string, string)> headers =
        [
            ("Accept", "*/*"),
            ("Accept-Language", session.Language),
            ("User-Agent", session.UserAgent),
            ("Origin", Origin),
            ("X-Origin", Origin),
            ("Referer", $"{Origin}/"),
            ("X-Youtube-Client-Name", ClientNameNumber),
            ("X-Youtube-Client-Version", session.ClientVersion),
        ];
        if (session.VisitorData is { } visitor) headers.Add(("X-Goog-Visitor-Id", visitor));
        // Signed out, no cookie at all: the API answers without one, and the visitor id carries the region.
        if (session.Sapisid is { } sapisid)
        {
            headers.Add(("Cookie", CookieHeader(session.Cookies)));
            headers.Add(("X-Goog-AuthUser", session.AuthUser));
            headers.Add(("Authorization", Authorization(sapisid, nowSeconds)));
        }
        return headers;
    }

    /// SAPISIDHASH <unix>_<sha1("<unix> <SAPISID> <origin>")>.
    public static string Authorization(string sapisid, long timestamp, string origin = Origin)
    {
        var digest = SHA1.HashData(Encoding.UTF8.GetBytes($"{timestamp} {sapisid} {origin}"));
        return $"SAPISIDHASH {timestamp}_{Convert.ToHexStringLower(digest)}";
    }

    /// All cookies as one header, sorted by name so the header is stable.
    public static string CookieHeader(IReadOnlyDictionary<string, string> cookies) =>
        string.Join("; ", cookies.OrderBy(entry => entry.Key, StringComparer.Ordinal).Select(entry => $"{entry.Key}={entry.Value}"));
}
