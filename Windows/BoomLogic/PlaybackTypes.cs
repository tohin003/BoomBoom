using BoomBoom.Core;

namespace BoomBoom.Logic;

/// <summary>What the player is doing, in the terms a screen shows.</summary>
public abstract record PlaybackStatus
{
    /// <summary>Nothing is loaded.</summary>
    public sealed record Idle : PlaybackStatus;

    /// <summary>A song was asked for and its first audio has not arrived yet.</summary>
    public sealed record Loading : PlaybackStatus;

    public sealed record Playing : PlaybackStatus;

    public sealed record Paused : PlaybackStatus;

    /// <summary>Playing, but waiting for more audio (a slow connection).</summary>
    public sealed record Buffering : PlaybackStatus;

    /// <summary>The song could not be played. The text is for the listener.</summary>
    public sealed record Failed(string Message) : PlaybackStatus;

    public bool IsFailure => this is Failed;
}

/// <summary>What happens when the playing song ends by itself. No mode repeats the whole queue.</summary>
public enum RepeatMode
{
    Off,

    /// <summary>The plain loop icon: this song again, every time it ends.</summary>
    Forever,

    /// <summary>The loop with a 1: this song one more time, then repeat turns itself off.</summary>
    Once,
}

/// <summary>The stored values are the ones each icon always had, so a saved setting keeps its icon.</summary>
public static class RepeatModes
{
    public static string RawValue(this RepeatMode mode) => mode switch
    {
        RepeatMode.Forever => "all",
        RepeatMode.Once => "one",
        _ => "off",
    };

    public static RepeatMode? FromRawValue(string? raw) => raw switch
    {
        "off" => RepeatMode.Off,
        "all" => RepeatMode.Forever,
        "one" => RepeatMode.Once,
        _ => null,
    };
}

/// <summary>One place in the queue. The same song can be queued twice, so entries have their own identity.</summary>
public sealed record QueueEntry(Guid Id, Song Song)
{
    public QueueEntry(Song song) : this(Guid.NewGuid(), song) { }
}

public enum QueueSourceKind { Album, Playlist, Artist, Radio, Search, Library, Other }

/// <summary>Where the queue came from, for the "Playing from" line of the player.</summary>
/// <param name="Label">"Album", "Playlist", "Radio".</param>
/// <param name="Title">The album's or playlist's name, or the song a radio grew from.</param>
/// <param name="Endpoint">Opens the album or playlist from the player.</param>
public sealed record QueueSource(QueueSourceKind Kind, string Label, string Title, BrowseEndpoint? Endpoint = null);

public abstract record SleepTimer
{
    /// <summary>Playback pauses at this moment (milliseconds since 1970).</summary>
    public sealed record At(long AtMillis) : SleepTimer;

    /// <summary>Playback pauses when the current song ends.</summary>
    public sealed record EndOfSong : SleepTimer;
}
