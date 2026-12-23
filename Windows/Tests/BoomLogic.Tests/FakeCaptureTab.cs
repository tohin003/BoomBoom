using System.Text.Json;
using System.Text.RegularExpressions;
using BoomBoom.Logic;

namespace BoomBoom.Logic.Tests;

/// <summary>
/// A stand-in tab: its events go in, and what the broker asks of the page comes out as plain lines (<c>load T1 a</c>,
/// <c>pump T1 1.605</c>, <c>cancel T1</c>, <c>held true</c>), each job's token written as T1, T2… in the order they first
/// appear.
/// </summary>
internal sealed partial class FakeCaptureTab(TabPhase phase) : ICaptureTab
{
    private readonly Dictionary<string, string> names = [];
    private List<string> log = [];

    public TabPhase Phase { get; set; } = phase;
    public bool IsOnSongPage { get; set; }
    public bool IsSignedIn { get; set; }
    public string ActiveProfileId { get; set; } = "default";
    public event Action<TapEvent>? EventReceived;
    public event Action? PhaseChanged;

    /// <summary>What the page does when it is told to load a song (its token and id). Null: it only says "ok".</summary>
    public Action<string, string>? OnLoad { get; set; }

    /// <summary>Set: the page's answer to a load comes only when the test gives it.</summary>
    public Task<string?>? LoadAnswer { get; set; }

    public bool IsBusy
    {
        get;
        set
        {
            field = value;
            log.Add($"held {(value ? "true" : "false")}");
        }
    }

    public async Task<string?> CallAsync(string expression)
    {
        // As in a real tab, the page gets to it a moment later.
        await Task.Yield();
        var tokens = Token().Matches(expression).Select(match => match.Value);
        foreach (var token in tokens) names.TryAdd(token, $"T{names.Count + 1}");
        log.Add(Line(expression));
        if (!expression.StartsWith("window.__boom.load(", StringComparison.Ordinal)) return null;
        var texts = expression.Split('"');
        OnLoad?.Invoke(texts[1], texts[3]);
        return LoadAnswer is { } later ? await later : "\"ok\"";
    }

    public void Open(string url) => log.Add($"open {url}");
    public void Reload() => log.Add("reload");

    /// <summary>The tab's phase changes, as the real tab reports it.</summary>
    public void Turn(TabPhase to)
    {
        Phase = to;
        PhaseChanged?.Invoke();
    }

    /// <summary>The token the broker gave its n-th job (1-based).</summary>
    public string Token(int number) => names.First(name => name.Value == $"T{number}").Key;

    /// <summary>A message from the page's script, as <c>boom-tap.js</c> posts it.</summary>
    public void Post(string message) =>
        EventReceived?.Invoke(TapEvent.Parse(message) ?? throw new ArgumentException($"Not a tab message: {message}"));

    /// <summary>The player's answer about a song.</summary>
    public void Player(string? token, string videoId, double seconds, string status = "OK", double? loudness = null, int bitrate = 0, string? reason = null) =>
        Post($$"""
            {"t":"player","token":{{Text(token)}},"videoId":"{{videoId}}","status":"{{status}}","reason":{{Text(reason)}},"seconds":{{seconds}},
             "isLive":false,"loudnessDb":{{loudness?.ToString() ?? "null"}},"audio":[],
             "chosen":{{(bitrate == 0 ? "null" : $$"""{"itag":251,"mime":"audio/webm; codecs=\"opus\"","bitrate":{{bitrate}}}""")}}}
            """);

    public void Buffer(string token, int id, string mime = "audio/mp4; codecs=\\\"mp4a.40.2\\\"") =>
        Post($$"""{"t":"buffer","token":"{{token}}","id":{{id}},"mime":"{{mime}}"}""");

    public void Append(string token, int id, params byte[] data) =>
        Post($$"""{"t":"append","token":"{{token}}","id":{{id}},"d":"{{Convert.ToBase64String(data)}}"}""");

    public void End(string token, int id) => Post($$"""{"t":"end","token":"{{token}}","id":{{id}}}""");

    public List<string> TakeLog()
    {
        var taken = log;
        log = [];
        return taken;
    }

    /// <summary><c>window.__boom.load("…", "a")</c> as <c>load T1 a</c>. Anything else stays as it is, and fails the test.</summary>
    private string Line(string expression)
    {
        if (Call().Match(expression) is not { Success: true } call) return expression;
        var arguments = call.Groups[2].Value.Split(", ").Select(part => part.Trim('"')).Select(part => names.GetValueOrDefault(part, part));
        return $"{call.Groups[1].Value} {string.Join(' ', arguments)}";
    }

    private static string Text(string? text) => text is null ? "null" : $"\"{JsonEncodedText.Encode(text)}\"";

    [GeneratedRegex("[0-9A-F]{8}(-[0-9A-F]{4}){3}-[0-9A-F]{12}")]
    private static partial Regex Token();

    [GeneratedRegex(@"^window\.__boom\.(\w+)\((.*)\)$")]
    private static partial Regex Call();
}
