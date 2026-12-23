using System.Text.Json.Serialization;
using System.Text.RegularExpressions;

namespace BoomBoom.Core;

/// <summary>One rendition of a picture, as YouTube Music lists it. <see cref="Url"/> is an absolute URL.</summary>
public sealed record Thumbnail(string Url, int Width, int Height);

/// <summary>A picture in several sizes, sorted smallest first whatever order it is given in.</summary>
public sealed partial class Artwork : IEquatable<Artwork>
{
    public static readonly Artwork Empty = new();

    public Artwork(IReadOnlyList<Thumbnail>? thumbnails = null) =>
        // OrderBy is stable, as Kotlin's sortedBy is.
        Thumbnails = ValueList.Of(thumbnails?.OrderBy(t => t.Width));

    public IReadOnlyList<Thumbnail> Thumbnails { get; }

    [JsonIgnore] public bool IsEmpty => Thumbnails.Count == 0;

    /// <summary>Width divided by height of the largest rendition (1 for covers, about 1.78 for video stills).</summary>
    [JsonIgnore]
    public double AspectRatio =>
        Thumbnails.Count == 0 || Thumbnails[^1].Height <= 0 ? 1.0 : (double)Thumbnails[^1].Width / Thumbnails[^1].Height;

    /// <summary>
    /// The best URL for drawing at <paramref name="pixelWidth"/> pixels wide. Google's image servers resize on
    /// request, so their URLs are rewritten; for other hosts the smallest listed rendition that is wide enough is
    /// returned, or the largest one.
    /// </summary>
    public string? Url(int pixelWidth)
    {
        if (Thumbnails.Count == 0) return null;
        var largest = Thumbnails[^1];
        var wanted = Math.Max(pixelWidth, 1);
        return ResizedGoogleImageUrl(largest, wanted)
            ?? (Thumbnails.FirstOrDefault(t => t.Width >= wanted) ?? largest).Url;
    }

    /// <summary>The largest rendition as listed.</summary>
    [JsonIgnore] public string? LargestUrl => Thumbnails.Count == 0 ? null : Thumbnails[^1].Url;

    public bool Equals(Artwork? other) => other is not null && other.Thumbnails.Equals(Thumbnails);
    public override bool Equals(object? obj) => Equals(obj as Artwork);
    public override int GetHashCode() => Thumbnails.GetHashCode();
    public override string ToString() => $"Artwork(thumbnails={Thumbnails})";

    [GeneratedRegex(@"^[A-Za-z][A-Za-z0-9+.\-]*://(?:[^/?#@]*@)?([^/?#:]+)")]
    private static partial Regex Host();

    /// <summary>Rewrites <c>...=w120-h120-l90-rj</c> (or <c>=s120...</c>) to the wanted size. Null for hosts that do not resize.</summary>
    private static string? ResizedGoogleImageUrl(Thumbnail thumbnail, int pixelWidth)
    {
        var match = Host().Match(thumbnail.Url);
        if (!match.Success) return null;
        var host = match.Groups[1].Value.ToLowerInvariant();
        if (!(host.EndsWith("googleusercontent.com", StringComparison.Ordinal) || host.EndsWith("ggpht.com", StringComparison.Ordinal))) return null;
        var text = thumbnail.Url;
        var equals = text.LastIndexOf('=');
        if (equals < 0 || text.Length - equals >= 64) return null;
        var start = text[..equals];
        var options = text[(equals + 1)..];
        var ratio = thumbnail.Width > 0 ? (double)thumbnail.Height / thumbnail.Width : 1.0;
        var height = Math.Max((int)Math.Round(pixelWidth * ratio, MidpointRounding.AwayFromZero), 1);
        var pieces = options.Split('-', StringSplitOptions.RemoveEmptyEntries);
        if (options.StartsWith('w'))
        {
            // Keep the flags after the size ("-l90-rj", "-p-l90-rj").
            var flags = string.Join('-', pieces.Skip(2));
            return $"{start}=w{pixelWidth}-h{height}{(flags.Length == 0 ? "" : "-" + flags)}";
        }
        if (options.StartsWith('s'))
        {
            var flags = string.Join('-', pieces.Skip(1));
            return $"{start}=s{pixelWidth}{(flags.Length == 0 ? "" : "-" + flags)}";
        }
        return null;
    }
}
