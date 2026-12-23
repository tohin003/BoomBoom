using BoomBoom.Core;

namespace BoomBoom.Logic.Pages;

/// <summary>The player's words and small sums, in the Mac's words.</summary>
public static class PlayerWords
{
    public static readonly IReadOnlyList<int> SleepMinutes = [5, 10, 15, 30, 45, 60];

    /// <summary>How much one press of Ctrl+Up or Ctrl+Down changes the volume.</summary>
    public const double VolumeStep = 0.1;

    public static string PlayingFrom(PlayerState player) =>
        player.Current is null ? "Not playing"
        : player.Source is not { } source ? "Playing from your queue"
        // A radio is named after the song or artist it began with.
        : $"Playing from {source.Title}" + (source.Kind == QueueSourceKind.Radio ? " radio" : "");

    public static string Repeat(RepeatMode mode) => mode switch
    {
        RepeatMode.Forever => "Repeat this song",
        RepeatMode.Once => "Repeat once",
        _ => "Repeat off",
    };

    /// <summary>What stands beside the moon: the time left, "End", or nothing.</summary>
    public static string SleepLeft(SleepTimer? timer, long now) => timer switch
    {
        SleepTimer.At at => ItemTexts.Time(Math.Ceiling(Math.Max(0, at.AtMillis - now) / 1000.0)),
        SleepTimer.EndOfSong => "End",
        _ => "",
    };

    /// <summary>The volume moved to the next mark of the step's grid, so ten presses go from silent to full.</summary>
    public static double Stepped(double volume, int steps)
    {
        var place = volume / VolumeStep;
        // A hair of slack, so a level already on a mark (0.3 is 2.9999...) moves one whole step.
        var mark = steps > 0 ? Math.Floor(place + 0.01) : Math.Ceiling(place - 0.01);
        return Math.Clamp((mark + steps) * VolumeStep, 0, 1);
    }
}
