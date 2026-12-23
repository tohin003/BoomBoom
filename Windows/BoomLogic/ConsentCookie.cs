namespace BoomBoom.Logic;

/// <summary>The site's cookie that holds the listener's answer to its consent page.</summary>
public static class ConsentCookie
{
    public const string Name = "SOCS";

    /// <summary>"Reject all", as the data client sends it.</summary>
    public const string RejectAll = "CAI";

    /// <summary>An empty value is no answer: the site would ask again.</summary>
    /// <param name="cookies">The site's cookies by name.</param>
    public static bool IsMissing(IReadOnlyDictionary<string, string> cookies) => string.IsNullOrEmpty(cookies.GetValueOrDefault(Name));
}
