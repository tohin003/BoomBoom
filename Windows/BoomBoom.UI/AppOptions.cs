using System.Globalization;
using System.Text.RegularExpressions;

namespace BoomBoom.UI;

/// The command line. Unknown words are ignored, so that a newer shortcut never stops the app from starting.
public sealed partial record AppOptions
{
    /// Made-up songs, no network, no hidden tab.
    public bool IsPreview { get; init; }
    /// With the preview: every page fails to load.
    public bool Fails { get; init; }
    /// With the preview: no page ever arrives.
    public bool IsSlow { get; init; }
    /// With the preview: nobody is signed in.
    public bool IsSignedOut { get; init; }
    /// With the preview: a new account, with nothing in its library and nothing played.
    public bool IsEmpty { get; init; }
    /// With the preview: a newer version is there, so that the question about it shows.
    public bool IsUpdate { get; init; }
    /// A page's name, for some with ":" and an id: "home", "albums", "album:MPREb_velour" (`Route.Parse`).
    public string? Page { get; init; }
    /// "light" or "dark"; null follows Windows.
    public string? Theme { get; init; }
    public (int Width, int Height)? Size { get; init; }
    public string DataFolder { get; init; } = DefaultDataFolder;
    public string? TraceFile { get; init; }
    /// The id of a song to play at the start, without anyone touching the screen.
    public string? Play { get; init; }
    /// A WebM or MP4 audio file to play through the whole engine at the start, without the service.
    public string? PlayFile { get; init; }
    /// Plays to the real output, at level 0. The listener's own volume stays as it is saved.
    public bool IsSilent { get; init; }
    /// Measures whether the hidden tab gets its frames, writes it to the trace and ends: exit code 0 when it does, else 1.
    public bool IsTabCheck { get; init; }
    /// Writes to the trace how the screen keeps up while something scrolls.
    public bool WatchesFrames { get; init; }
    /// Looks for a newer version on this very computer instead of on the website: for the check of that look.
    public Uri? Feed { get; init; }

    public static string DefaultDataFolder =>
        Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "BoomBoom");

    public static AppOptions Parse(IReadOnlyList<string> words)
    {
        var options = new AppOptions();
        var hasFolder = false;
        for (var i = 0; i < words.Count; i++)
        {
            string? Next() => i + 1 < words.Count && !words[i + 1].StartsWith("--", StringComparison.Ordinal) ? words[++i] : null;
            switch (words[i])
            {
                case "--preview": options = options with { IsPreview = true }; break;
                case "--fail": options = options with { Fails = true }; break;
                case "--slow": options = options with { IsSlow = true }; break;
                case "--signed-out": options = options with { IsSignedOut = true }; break;
                case "--empty": options = options with { IsEmpty = true }; break;
                case "--update": options = options with { IsUpdate = true }; break;
                case "--page": options = options with { Page = Next() }; break;
                case "--theme": options = options with { Theme = Next() is "light" or "dark" ? words[i] : null }; break;
                case "--size": options = options with { Size = ParseSize(Next()) }; break;
                case "--data": if (Next() is { } folder) (options, hasFolder) = (options with { DataFolder = Path.GetFullPath(folder) }, true); break;
                case "--trace": if (Next() is { } file) options = options with { TraceFile = Path.GetFullPath(file) }; break;
                case "--play": if (Next() is { } song && VideoId().IsMatch(song)) options = options with { Play = song }; break;
                case "--play-file": if (Next() is { } audio) options = options with { PlayFile = Path.GetFullPath(audio) }; break;
                case "--silent": options = options with { IsSilent = true }; break;
                case "--frames": options = options with { WatchesFrames = true }; break;
                case "--feed":
                    if (Uri.TryCreate(Next(), UriKind.Absolute, out var feed) && feed is { Scheme: "http", Host: "localhost" or "127.0.0.1" })
                        options = options with { Feed = feed };
                    break;
                case "--tab-check": options = options with { IsTabCheck = true }; break;
            }
        }
        // It counts as a song heard: never among the listener's own.
        return options.PlayFile is null || hasFolder ? options
            : options with { DataFolder = Path.Combine(Path.GetTempPath(), "BoomBoom-play-file") };
    }

    private static (int, int)? ParseSize(string? text)
    {
        var parts = text?.Split('x');
        return parts is { Length: 2 }
            && int.TryParse(parts[0], NumberStyles.None, CultureInfo.InvariantCulture, out var width)
            && int.TryParse(parts[1], NumberStyles.None, CultureInfo.InvariantCulture, out var height)
            && width is >= 200 and <= 10000 && height is >= 200 and <= 10000 ? (width, height) : null;
    }

    [GeneratedRegex(@"\A[A-Za-z0-9_-]{11}\z")]
    private static partial Regex VideoId();
}
