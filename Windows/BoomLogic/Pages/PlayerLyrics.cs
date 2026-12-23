using BoomBoom.Core;

namespace BoomBoom.Logic.Pages;

/// <summary>Whether timed lyrics keep the current line in view.</summary>
public abstract record LyricsFollow
{
    private LyricsFollow() { }

    public sealed record Following : LyricsFollow;
    /// <summary>The listener last scrolled at this moment; following starts again a few seconds later.</summary>
    public sealed record Resting(long SinceMillis) : LyricsFollow;

    private const long Pause = 3000;

    public bool Allows(long now) => this is Following || (this is Resting rest && now - rest.SinceMillis > Pause);
}

public static class LyricsLines
{
    /// <summary>A line is lit a moment before it is sung.</summary>
    private const double Early = 0.15;

    /// <summary>The last line that has started, or null before the first one.</summary>
    public static int? At(IReadOnlyList<Lyrics.Line> lines, double position)
    {
        int? found = null;
        for (var i = 0; i < lines.Count; i++)
            if (lines[i].Start is { } start && start <= position + Early) found = i;
        return found;
    }
}
