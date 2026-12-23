using BoomBoom.Core;

namespace BoomBoom.Logic.Tests;

/// <summary>A data source with just enough behaviour for the queue: every song's radio is five numbered followers.</summary>
internal class StubApi : FakeMusicApi
{
    /// <summary>How many songs follow in a radio, and come with each request for more.</summary>
    public int RadioLength { get; init; } = 5;
    public int MoreLength { get; init; } = 3;
    /// <summary>How many requests for more fail before one is answered.</summary>
    public int ContinuationFailures { get; set; }
    public TimeSpan QueueDelay { get; init; }
    public TimeSpan ContinuationDelay { get; init; }
    public TimeProvider Time { get; init; } = TimeProvider.System;

    public override async Task<WatchQueue> WatchQueueAsync(WatchEndpoint endpoint, CancellationToken cancel = default)
    {
        if (QueueDelay > TimeSpan.Zero) await Task.Delay(QueueDelay, Time, cancel);
        var seed = endpoint.VideoId ?? endpoint.PlaylistId ?? "x";
        return new WatchQueue(
            [new Song(seed, $"Song {seed}", Duration: 200),
             .. Enumerable.Range(1, RadioLength).Select(i => new Song($"{seed}-r{i}", $"Radio {i}", Duration: 180))],
            Continuation: $"more-{seed}", LyricsBrowseId: $"lyrics-{seed}", RelatedBrowseId: $"related-{seed}");
    }

    public override async Task<SongsContinuation> WatchQueueContinuationAsync(string token, CancellationToken cancel = default)
    {
        if (ContinuationDelay > TimeSpan.Zero) await Task.Delay(ContinuationDelay, Time, cancel);
        if (ContinuationFailures-- > 0) throw new MusicApiException.Network("down");
        return new SongsContinuation(
            [.. Enumerable.Range(1, MoreLength).Select(i => new Song($"{token}-{i}", $"More {i}", Duration: 150))], null);
    }

    public override Task<Lyrics> LyricsAsync(string browseId, CancellationToken cancel = default) =>
        Task.FromResult(new Lyrics([new Lyrics.Line(browseId)]));
}

/// <summary>An engine whose time moves only when a test moves it, in steps a ticking player would report.</summary>
internal sealed class ManualEngine : IPlaybackEngine
{
    private bool isPlaying;
    private double volume = 1;

    public IPlaybackEngineDelegate? Delegate { get; set; }
    public double Position { get; set; }
    public double Duration { get; private set; }
    public double BufferedFraction => 1;
    public string? FormatDescription => null;
    public string? OutputDescription => null;

    /// <summary>What the player asked of the engine, in order: "load a", "prepare b", "prepare nil".</summary>
    public List<string> Calls { get; } = [];
    public List<double> Volumes { get; } = [];

    public double Volume
    {
        get => volume;
        set
        {
            volume = value;
            Volumes.Add(value);
        }
    }

    public void Load(Song song, bool autoplay, double startAt)
    {
        Calls.Add($"load {song.VideoId}");
        Position = startAt;
        Duration = song.Duration ?? 0;
        isPlaying = true;
        Delegate?.EngineDidChange(this, new EngineState.Playing());
    }

    public void PrepareNext(Song? song) => Calls.Add($"prepare {song?.VideoId ?? "nil"}");
    public void FetchAhead(IReadOnlyList<Song> songs) { }

    public void Play()
    {
        isPlaying = true;
        Delegate?.EngineDidChange(this, new EngineState.Playing());
    }

    public void Pause()
    {
        isPlaying = false;
        Delegate?.EngineDidChange(this, new EngineState.Paused());
    }

    public void Seek(double seconds) => Position = seconds;
    public void Stop() { }

    /// <summary>Plays on for some seconds, half a second at a time.</summary>
    public void Advance(double seconds)
    {
        for (var left = seconds; left > 0;)
        {
            var step = Math.Min(0.5, left);
            Position += step;
            left -= step;
            Delegate?.EngineDidChange(this, isPlaying ? new EngineState.Playing() : new EngineState.Paused());
        }
    }
}
