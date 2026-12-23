namespace BoomBoom.Logic.Pages;

/// <summary>
/// Which of the bar's less important controls fit in its width (the Mac's MacBarFit). The equaliser goes first, then
/// shuffle and repeat, like, the position line, and last the lyrics. What does not show waits in "…".
/// </summary>
public readonly record struct PlayerBarFit(bool Equalizer, bool ShuffleAndRepeat, bool Like, bool Position, bool Lyrics)
{
    public static PlayerBarFit Of(double width) => new(width >= 640, width >= 600, width >= 480, width >= 420, width >= 340);
}

/// <summary>Now Playing's two columns, from the room offered and never from what they draw.</summary>
public readonly record struct NowPlayingColumns(bool ShowsSide, double Column)
{
    /// <summary>What the title and controls take under the cover, with the margin below.</summary>
    private const double UnderCover = 250;

    public static NowPlayingColumns Of(double width, double height, bool hasSong)
    {
        var side = hasSong && width >= 900;
        var tallest = Math.Max(height - UnderCover, 290);
        var column = Math.Min(Math.Min(side ? Math.Max(width * 0.36, 320) : width - 96, 460), tallest);
        return new(side, Math.Max(column, 160));
    }
}
