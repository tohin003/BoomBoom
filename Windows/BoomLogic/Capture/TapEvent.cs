using System.Text.Json;

namespace BoomBoom.Logic;

/// <summary>One audio format the player's answer offers for a song.</summary>
/// <param name="MimeType"><c>audio/webm; codecs="opus"</c>.</param>
/// <param name="Bitrate">Bits per second.</param>
public sealed record AudioOffer(int Itag, string MimeType, int Bitrate)
{
    /// <summary>"Opus", "AAC".</summary>
    public string CodecName =>
        MimeType.Contains("opus", StringComparison.OrdinalIgnoreCase) ? "Opus"
        : MimeType.Contains("mp4a", StringComparison.OrdinalIgnoreCase) ? "AAC"
        : "Audio";

    /// <summary>As the script writes it: <c>{"itag":251,"mime":"…","bitrate":134840}</c>.</summary>
    public string ToJson() =>
        $"{{\"itag\":{Itag},\"mime\":\"{JsonEncodedText.Encode(MimeType)}\",\"bitrate\":{Bitrate}}}";

    public static AudioOffer? FromJson(JsonElement json) =>
        json.ValueKind == JsonValueKind.Object && TapEvent.Int(json, "itag") is { } itag && TapEvent.Text(json, "mime") is { } mime
            ? new AudioOffer(itag, mime, TapEvent.Int(json, "bitrate") ?? 0)
            : null;
}

/// <summary>What the script in the hidden tab tells the app (see <c>boom-tap.js</c>, the iPhone app's own script).</summary>
public abstract record TapEvent
{
    private TapEvent() { }

    /// <summary>The script is in place in a freshly loaded page (<paramref name="Href"/>).</summary>
    public sealed record Hello(string MediaSource, string? Href) : TapEvent;

    /// <summary>The player of the page at <paramref name="Href"/> is there to take commands.</summary>
    public sealed record Ready(string? Href) : TapEvent;

    /// <summary>
    /// The player's answer about a song. <paramref name="Token"/> is set when it is the song the app asked for;
    /// <paramref name="Chosen"/> is the one audio format the script left for the player to use (the best on offer).
    /// </summary>
    public sealed record Player(string? Token, string? VideoId, string? Status, string? Reason, double? Seconds, bool IsLive,
        double? LoudnessDb, IReadOnlyList<AudioOffer> Audio, AudioOffer? Chosen) : TapEvent;

    /// <summary>The player opened an audio buffer for the app's song.</summary>
    public sealed record Buffer(string Token, int Id, string MimeType) : TapEvent;

    /// <summary>Bytes the player appended to that buffer.</summary>
    public sealed record Append(string Token, int Id, byte[] Data) : TapEvent;

    /// <summary>The player dropped a partly appended segment and starts a new one (it jumped).</summary>
    public sealed record Restart(string Token, int Id) : TapEvent;

    /// <summary>The player reached the end of the stream.</summary>
    public sealed record End(string Token, int Id, double? Seconds) : TapEvent;

    public sealed record Unsupported(string Reason) : TapEvent;

    public sealed record ScriptError(string Where, string Message) : TapEvent;

    /// <summary>Reads one message of the script. Null for anything else; never throws.</summary>
    public static TapEvent? Parse(string text)
    {
        try
        {
            using var document = JsonDocument.Parse(text);
            return Parse(document.RootElement);
        }
        catch (JsonException)
        {
            return null;
        }
        catch (ArgumentException)
        {
            // Half a surrogate pair: no text the parser can turn into UTF-8.
            return null;
        }
        catch (InvalidOperationException)
        {
            // An escape that stands for half a character.
            return null;
        }
    }

    private static TapEvent? Parse(JsonElement body)
    {
        if (body.ValueKind != JsonValueKind.Object) return null;
        switch (Text(body, "t"))
        {
            case "hello":
                return new Hello(Text(body, "mediaSource") ?? "", Text(body, "href"));
            case "ready":
                return new Ready(Text(body, "href"));
            case "player":
                return new Player(
                    Text(body, "token"), Text(body, "videoId"), Text(body, "status"), Text(body, "reason"),
                    Number(body, "seconds"),
                    body.TryGetProperty("isLive", out var live) && live.ValueKind == JsonValueKind.True,
                    Number(body, "loudnessDb"),
                    body.TryGetProperty("audio", out var audio) && audio.ValueKind == JsonValueKind.Array
                        ? [.. audio.EnumerateArray().Select(AudioOffer.FromJson).OfType<AudioOffer>()]
                        : [],
                    body.TryGetProperty("chosen", out var chosen) ? AudioOffer.FromJson(chosen) : null);
            case "unsupported":
                return new Unsupported(Text(body, "reason") ?? "");
            case "error":
                return new ScriptError(Text(body, "where") ?? "", Text(body, "message") ?? "");
        }

        if (Text(body, "token") is not { } token || Int(body, "id") is not { } id) return null;
        return Text(body, "t") switch
        {
            "buffer" => Text(body, "mime") is { } mime ? new Buffer(token, id, mime) : null,
            // Read straight from the message's bytes: the pieces are nearly all of the traffic (3-8 MB a song).
            "append" => body.TryGetProperty("d", out var data) && data.ValueKind == JsonValueKind.String
                && data.TryGetBytesFromBase64(out var bytes) ? new Append(token, id, bytes) : null,
            "restart" => new Restart(token, id),
            "end" => new End(token, id, Number(body, "seconds")),
            _ => null,
        };
    }

    internal static string? Text(JsonElement json, string key) =>
        json.TryGetProperty(key, out var value) && value.ValueKind == JsonValueKind.String ? value.GetString() : null;

    internal static double? Number(JsonElement json, string key) =>
        json.TryGetProperty(key, out var value) && value.ValueKind == JsonValueKind.Number && value.TryGetDouble(out var number)
            && double.IsFinite(number) ? number : null;

    internal static int? Int(JsonElement json, string key) =>
        Number(json, key) is { } number && number is >= int.MinValue and <= int.MaxValue ? (int)number : null;
}
