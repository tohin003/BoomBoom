using System.Globalization;

namespace BoomBoom.UI;

/// The command line. Unknown words are ignored, so that a newer shortcut never stops the app from starting.
public sealed record AppOptions
{
    /// Made-up songs, no network, no hidden tab.
    public bool IsPreview { get; init; }
    public string? Page { get; init; }
    /// "light" or "dark"; null follows Windows.
    public string? Theme { get; init; }
    public (int Width, int Height)? Size { get; init; }
    public string DataFolder { get; init; } = DefaultDataFolder;
    public string? TraceFile { get; init; }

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
}
