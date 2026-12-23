using System.Text.Json;
using System.Text.RegularExpressions;

namespace BoomBoom.Logic;

/// <summary>
/// Requests to ad and tracking hosts are refused outright: the iPhone app's <c>ad-rules.json</c> (WebKit content rules),
/// read here as regular expressions over the address. The ad instructions inside the player's answers are removed by the
/// page script; this is the second line. <c>tab-rules.json</c>, what the hidden page only shows (pictures, fonts, its
/// look), is read the same way.
/// <para>Only the rules that block are applied: the one that hides the page would take away the layout its player needs.</para>
/// <para>No rule may ever match the media requests themselves (<c>googlevideo.com/videoplayback</c>): one that refused
/// requests marked <c>ctier=A</c> refused every stream of a Premium account. So media requests are let through before any
/// rule is looked at, and a rule that would match one is dropped when the rules are read.</para>
/// </summary>
public sealed class AdRules
{
    private sealed record Filter(Regex Address, bool OnlyStyleSheets);

    /// <summary>Stand for the media requests in the check made on the rules when they are read.</summary>
    private static readonly string[] MediaSamples =
    [
        "https://rr3---sn-abcdefgh.googlevideo.com/videoplayback?expire=1&ctier=A&itag=251&mime=audio%2Fwebm",
        "https://rr1---sn-n8v7znze.googlevideo.com/videoplayback?ctier=SH&source=youtube&itag=140",
    ];

    private readonly IReadOnlyList<Filter> filters;
    private long refused;

    private AdRules(IReadOnlyList<Filter> filters) => this.filters = filters;

    /// <summary>How many requests were refused since launch, for the trace.</summary>
    public long Refused => Interlocked.Read(ref refused);

    /// <summary>True when a rule blocks the request for this address. Any thread.</summary>
    public bool Refuses(string url, bool isStyleSheet = false)
    {
        if (IsMedia(url)) return false;
        if (!filters.Any(filter => (isStyleSheet || !filter.OnlyStyleSheets) && filter.Address.IsMatch(url))) return false;
        Interlocked.Increment(ref refused);
        return true;
    }

    public static bool IsMedia(string url)
    {
        var schemeEnd = url.IndexOf("://", StringComparison.Ordinal);
        if (schemeEnd < 0) return false;
        var hostStart = schemeEnd + 3;
        var pathStart = url.IndexOf('/', hostStart) is >= 0 and var slash ? slash : url.Length;
        var host = url[hostStart..pathStart].Split(':')[0];
        return (host.Equals("googlevideo.com", StringComparison.OrdinalIgnoreCase)
                || host.EndsWith(".googlevideo.com", StringComparison.OrdinalIgnoreCase))
            && url.AsSpan(pathStart).StartsWith("/videoplayback", StringComparison.Ordinal);
    }

    /// <summary>Rules that cannot be read are left out; a text that is no list of rules refuses nothing.</summary>
    public static AdRules Parse(string text, Action<string>? trace = null)
    {
        var filters = new List<Filter>();
        try
        {
            using var document = JsonDocument.Parse(text);
            if (document.RootElement.ValueKind != JsonValueKind.Array) throw new JsonException();
            var index = -1;
            foreach (var rule in document.RootElement.EnumerateArray())
            {
                index++;
                if (Read(rule) is not { } filter) continue;
                if (MediaSamples.Any(filter.Address.IsMatch)) trace?.Invoke($"ad rule {index} would refuse the media requests: left out");
                else filters.Add(filter);
            }
        }
        catch (JsonException)
        {
            trace?.Invoke("ad rules are not readable JSON");
        }
        return new AdRules(filters);
    }

    private static Filter? Read(JsonElement rule)
    {
        if (rule.ValueKind != JsonValueKind.Object
            || !rule.TryGetProperty("action", out var action) || action.ValueKind != JsonValueKind.Object
            || TapEvent.Text(action, "type") != "block"
            || !rule.TryGetProperty("trigger", out var trigger) || trigger.ValueKind != JsonValueKind.Object
            || TapEvent.Text(trigger, "url-filter") is not { Length: > 0 } pattern)
        {
            return null;
        }
        var onlyStyleSheets = trigger.TryGetProperty("resource-type", out var types);
        // The other kinds of request are not told apart here.
        if (onlyStyleSheets && !(types.ValueKind == JsonValueKind.Array && types.GetArrayLength() == 1
            && types[0].ValueKind == JsonValueKind.String && types[0].ValueEquals("style-sheet")))
        {
            return null;
        }
        var isCaseSensitive = trigger.TryGetProperty("url-filter-is-case-sensitive", out var flag) && flag.ValueKind == JsonValueKind.True;
        try
        {
            return new Filter(
                new Regex(pattern, RegexOptions.CultureInvariant | (isCaseSensitive ? RegexOptions.None : RegexOptions.IgnoreCase)),
                onlyStyleSheets);
        }
        catch (ArgumentException)
        {
            return null;
        }
    }
}
