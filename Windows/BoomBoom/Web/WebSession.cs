using System.Text.Json;
using System.Text.Json.Serialization;
using BoomBoom.Core;

namespace BoomBoom.Web;

/// <summary>
/// What the hidden tab's page says about how the web app introduces itself, kept per profile. It holds no cookies: the
/// browser's own store is read whenever they are needed, so the sign-in is never copied into the app's files.
/// <see cref="IsSignedIn"/> is remembered so that a profile that is not active can be shown as signed in without loading it.
/// </summary>
internal sealed record PageSession(
    string? ClientVersion = null,
    string? VisitorData = null,
    string? Language = null,
    string? Region = null,
    string? AuthUser = null,
    string? OnBehalfOfUser = null,
    bool IsSignedIn = false)
{
    public string ToJson() => JsonSerializer.Serialize(this, WebJson.Default.PageSession);

    public static PageSession FromJson(string? text) => WebJson.Read(text, WebJson.Default.PageSession) ?? new PageSession();

    /// <summary>Takes the values the page's <c>__boom.session()</c> answered with, keeping known ones the answer lacks.</summary>
    public PageSession Merging(PageSession answer) => this with
    {
        ClientVersion = NotEmpty(answer.ClientVersion) ?? ClientVersion,
        VisitorData = NotEmpty(answer.VisitorData) ?? VisitorData,
        Language = NotEmpty(answer.Language) ?? Language,
        Region = NotEmpty(answer.Region) ?? Region,
        AuthUser = NotEmpty(answer.AuthUser),
        OnBehalfOfUser = NotEmpty(answer.OnBehalfOfUser),
    };

    /// <summary>The same with nothing of the account in it.</summary>
    public PageSession SignedOut() => this with { IsSignedIn = false, AuthUser = null, OnBehalfOfUser = null };

    public static bool AreSignedIn(IReadOnlyDictionary<string, string> cookies) =>
        cookies.ContainsKey("SAPISID") || cookies.ContainsKey("__Secure-3PAPISID");

    // The generated one would print the visitor id into any log that formats a session.
    public override string ToString() => $"PageSession({ClientVersion}, signed {(IsSignedIn ? "in" : "out")})";

    private static string? NotEmpty(string? text) => string.IsNullOrEmpty(text) ? null : text;
}

[JsonSourceGenerationOptions(PropertyNamingPolicy = JsonKnownNamingPolicy.CamelCase, DefaultIgnoreCondition = JsonIgnoreCondition.WhenWritingNull)]
[JsonSerializable(typeof(PageSession))]
[JsonSerializable(typeof(string[]))]
internal sealed partial class WebJson : JsonSerializerContext
{
    /// <summary>Null for anything that cannot be read.</summary>
    public static T? Read<T>(string? text, System.Text.Json.Serialization.Metadata.JsonTypeInfo<T> type) where T : class
    {
        if (text is null) return null;
        try
        {
            return JsonSerializer.Deserialize(text, type);
        }
        catch (JsonException)
        {
            return null;
        }
    }
}

/// <summary>
/// The data client's session: the hidden tab's cookies and the web app's own identifiers, so the listener's sign-in applies
/// to search and the library. Until the page has said which client version it is, the identifiers come from the start page
/// read directly; the cookies and the browser's name always come from the tab.
/// </summary>
internal sealed class WebSessionProvider(HiddenTab tab) : IInnerTubeSessionProviding
{
    private readonly BootstrapSessionProvider bootstrap = new();

    public async Task<InnerTubeSession> CurrentSessionAsync(CancellationToken cancel = default)
    {
        var fromTab = await tab.OnUiAsync(tab.SessionAsync).WaitAsync(cancel).ConfigureAwait(false);
        if (fromTab is not { } known) return await bootstrap.CurrentSessionAsync(cancel).ConfigureAwait(false);
        if (known.Page.ClientVersion is not { } version)
        {
            var start = await bootstrap.CurrentSessionAsync(cancel).ConfigureAwait(false);
            return start with { Cookies = known.Cookies, UserAgent = known.UserAgent, Profile = known.Profile };
        }
        return new InnerTubeSession(version, known.Page.VisitorData, known.Page.Language ?? "en", known.Page.Region ?? "US",
            known.UserAgent, known.Cookies, known.Page.AuthUser ?? "0", known.Page.OnBehalfOfUser, known.Profile);
    }
}
