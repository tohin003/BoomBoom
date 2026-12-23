using BoomBoom.Core;

namespace BoomBoom.Logic;

/// <summary>An engine without sound that keeps time as a real one does. For tests, previews and the gallery.</summary>
public sealed class SimulatedEngine(TimeProvider? timeProvider = null) : IPlaybackEngine
{
    private readonly TimeProvider time = timeProvider ?? TimeProvider.System;
    private Song? song;
    private Song? prepared;
    private bool isPlaying;
    private double anchorPosition;
    private long anchorMillis;
    private CancellationTokenSource? ticker;
    private CancellationTokenSource? loading;

    public IPlaybackEngineDelegate? Delegate { get; set; }

    /// <summary>How long a song takes to "load" before it plays.</summary>
    public TimeSpan LoadDelay { get; set; } = TimeSpan.FromMilliseconds(250);

    /// <summary>Songs (by video id) that fail to load, to try out how the player deals with unplayable ones.</summary>
    public IReadOnlySet<string> Unplayable { get; set; } = new HashSet<string>();

    public double Volume { get; set; } = 1;
    public double Duration => song?.Duration ?? 0;
    public double BufferedFraction => song is null ? 0 : 1;
    public string? FormatDescription => null;
    public string? OutputDescription => null;

    public double Position
    {
        get
        {
            if (!isPlaying) return anchorPosition;
            var now = anchorPosition + (time.Now() - anchorMillis) / 1000.0;
            return Duration > 0 ? Math.Min(now, Duration) : now;
        }
    }

    public void Load(Song song, bool autoplay, double startAt)
    {
        loading?.Cancel();
        ticker?.Cancel();
        this.song = song;
        prepared = null;
        isPlaying = false;
        anchorPosition = Math.Max(0, startAt);
        Delegate?.EngineDidChange(this, new EngineState.Loading());
        loading = new CancellationTokenSource();
        _ = FinishLoadingAsync(song, autoplay, loading.Token);
    }

    private async Task FinishLoadingAsync(Song song, bool autoplay, CancellationToken cancel)
    {
        await Task.Delay(LoadDelay, time, cancel);
        if (Unplayable.Contains(song.VideoId)) Delegate?.EngineDidChange(this, new EngineState.Failed("This song can't be played."));
        else if (autoplay) Play();
        else Delegate?.EngineDidChange(this, new EngineState.Paused());
    }

    public void PrepareNext(Song? song) => prepared = song;

    public void FetchAhead(IReadOnlyList<Song> songs) { }

    public void Play()
    {
        if (song is null || isPlaying) return;
        anchorMillis = time.Now();
        isPlaying = true;
        Delegate?.EngineDidChange(this, new EngineState.Playing());
        ticker?.Cancel();
        ticker = new CancellationTokenSource();
        _ = TickAsync(ticker.Token);
    }

    public void Pause()
    {
        if (!isPlaying) return;
        anchorPosition = Position;
        isPlaying = false;
        ticker?.Cancel();
        Delegate?.EngineDidChange(this, new EngineState.Paused());
    }

    public void Seek(double seconds)
    {
        anchorPosition = Math.Max(0, Duration > 0 ? Math.Min(seconds, Duration) : seconds);
        anchorMillis = time.Now();
    }

    public void Stop()
    {
        loading?.Cancel();
        ticker?.Cancel();
        song = null;
        prepared = null;
        isPlaying = false;
        anchorPosition = 0;
    }

    private async Task TickAsync(CancellationToken cancel)
    {
        while (true)
        {
            await Task.Delay(TimeSpan.FromMilliseconds(100), time, cancel);
            if (!isPlaying) return;
            if (Duration <= 0 || Position < Duration) continue;
            if (prepared is null)
            {
                anchorPosition = Duration;
                isPlaying = false;
                Delegate?.EngineDidFinishSong(this);
                return;
            }
            song = prepared;
            prepared = null;
            anchorPosition = 0;
            anchorMillis = time.Now();
            Delegate?.EngineDidAdvanceToPreparedSong(this);
        }
    }
}
