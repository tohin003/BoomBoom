using System.Globalization;
using System.Text.RegularExpressions;

namespace BoomBoom.UI;

/// The command line. Unknown words are ignored, so that a newer shortcut never stops the app from starting.
public sealed partial record AppOptions
{
    /// Made-up songs, no network, no hidden tab.
    public bool IsPreview { get; init; }
    public string? Page { get; init; }
    /// "light" or "dark"; null follows Windows.
    public string? Theme { get; init; }
    public (int Width, int Height)? Size { get; init; }
    public string DataFolder { get; init; } = DefaultDataFolder;
    public string? TraceFile { get; init; }
    /// The id of a song to play at the start, without anyone touching the screen.
    public string? Play { get; init; }
    /// Plays to the real output, at level 0. The listener's own volume stays as it is saved.
    public bool IsSilent { get; init; }
    /// Measures whether the hidden tab gets its frames, writes it to the trace and ends: exit code 0 when it does, else 1.
    public bool IsTabCheck { get; init; }

    public static string DefaultDataFolder =>
        Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "BoomBoom");

    public static AppOptions Parse(IReadOnlyList<string> words)
    {
        var options = new AppOptions();
        for (var i = 0; i < words.Count; i++)
        {
            string? Next() => i + 1 < words.Count && !words[i + 1].StartsWith("--", StringComparison.Ordinal) ? words[++i] : null;
            switch (words[i])
            {
                case "--preview": options = options with { IsPreview = true }; break;
                case "--page": options = options with { Page = Next() }; break;
                case "--theme": options = options with { Theme = Next() is "light" or "dark" ? words[i] : null }; break;
                case "--size": options = options with { Size = ParseSize(Next()) }; break;
                case "--data": if (Next() is { } folder) options = options with { DataFolder = Path.GetFullPath(folder) }; break;
                case "--trace": if (Next() is { } file) options = options with { TraceFile = Path.GetFullPath(file) }; break;
                case "--play": if (Next() is { } song && VideoId().IsMatch(song)) options = options with { Play = song }; break;
                case "--silent": options = options with { IsSilent = true }; break;
                case "--tab-check": options = options with { IsTabCheck = true }; break;
            }
        }
        return options;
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
