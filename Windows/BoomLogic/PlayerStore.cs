using System.Globalization;
using BoomBoom.Core;

namespace BoomBoom.Logic;

/// <summary>Where the current song is, at one moment.</summary>
/// <param name="Position">Seconds into the song.</param>
/// <param name="Duration">The song's length in seconds, 0 until known.</param>
/// <param name="BufferedFraction">How much of the song has been fetched, 0...1 (the lighter part of the scrubber's track).</param>
public sealed record ClockState(double Position = 0, double Duration = 0, double BufferedFraction = 0)
{
    /// <summary>0...1 for a progress bar.</summary>
    public double Progress => Duration > 0 ? Math.Clamp(Position / Duration, 0, 1) : 0;
    public double Remaining => Math.Max(0, Duration - Position);
}

/// <summary>
/// Where the current song is. Kept apart from <see cref="PlayerStore"/> so that only the views showing time redraw as it
/// runs: listen to <see cref="State"/>. It changes about ten times a second while a song plays and somebody listens, once
/// a second while it plays unseen, and not at all otherwise: let go of it when the view goes away.
/// </summary>
public sealed class PlaybackClock
{
    public Observable<ClockState> State { get; } = new(new ClockState());

    public double Position => State.Value.Position;
    public double Duration => State.Value.Duration;
    public double BufferedFraction => State.Value.BufferedFraction;
    public double Progress => State.Value.Progress;
    public double Remaining => State.Value.Remaining;
}

/// <summary>
/// Everything about the player that a screen shows apart from the time: the queue, what is playing and the controls'
/// settings. It changes when the listener or the queue does, so one object is enough.
/// </summary>
public sealed record PlayerState
{
    /// <summary>Everything queued: songs already played, the current one, and what is up next.</summary>
    public IReadOnlyList<QueueEntry> Queue { get; init; } = [];
    public Guid? CurrentEntryId { get; init; }
    public PlaybackStatus Status { get; init; } = new PlaybackStatus.Idle();

    /// <summary>What the queue was started from ("Playing from …").</summary>
    public QueueSource? Source { get; init; }
    public RepeatMode RepeatMode { get; init; }

    /// <summary>True while the songs up next are in shuffled order.</summary>
    public bool IsShuffled { get; init; }
    public SleepTimer? SleepTimer { get; init; }

    /// <summary>True while the queue for a new song or radio is being fetched.</summary>
    public bool IsLoadingQueue { get; init; }

    /// <summary>The audio format being heard: "Opus · 141 kbps · 48 kHz". Null until known.</summary>
    public string? AudioFormat { get; init; }

    /// <summary>Where the sound is going: "Headphones · 48 kHz · not resampled". Null until something plays.</summary>
    public string? AudioOutput { get; init; }

    /// <summary>When on, a radio of similar songs carries on after the last queued song.</summary>
    public bool IsAutoplayEnabled { get; init; } = true;

    /// <summary>True while there is more of the radio to load after the last queued song.</summary>
    public bool HasContinuation { get; init; }

    /// <summary>The player's own volume, 0...1.</summary>
    public double Volume { get; init; } = 1;

    public int? CurrentIndex
    {
        get
        {
            if (CurrentEntryId is not { } id) return null;
            var queue = Queue;
            var count = queue.Count;
            for (var index = 0; index < count; index++)
            {
                if (queue[index].Id == id) return index;
            }
            return null;
        }
    }

    public Song? Current => CurrentIndex is { } index ? Queue[index].Song : null;

    /// <summary>The listener's rating of the current song.</summary>
    public LikeStatus LikeStatus => Current?.LikeStatus ?? LikeStatus.Indifferent;

    /// <summary>The entries after the current one.</summary>
    public IReadOnlyList<QueueEntry> UpNext => CurrentIndex is { } index ? [.. Queue.Skip(index + 1)] : [];

    /// <summary>True when the play button should show "pause": playing, or about to.</summary>
    public bool IsPlayingOrAboutTo => Status is PlaybackStatus.Playing or PlaybackStatus.Loading or PlaybackStatus.Buffering;

    public bool HasNext => CurrentIndex is { } index && (index + 1 < Queue.Count || HasContinuation);
    public bool HasPrevious => (CurrentIndex ?? 0) > 0;
}

/// <summary>
/// The player as the screens see it: the queue, what is playing, and every control.
///
/// Listen to <see cref="State"/> (and <see cref="Clock"/> for time); call the methods from buttons. The store lives on the
/// thread that made it. Every wait (the pass-over pause, the sleep timer, the clock's ticker) and "now" go through the
/// time provider, so a test controls time.
/// </summary>
public sealed class PlayerStore : IPlaybackEngineDelegate
{
    /// <summary>How the player came to the current song. It decides what happens when that song cannot be played.</summary>
    private abstract record Arrival
    {
        /// <summary>The listener picked this very song (a tap on it): a failure is shown, with a way to try again.</summary>
        public sealed record Chosen : Arrival;

        /// <summary>
        /// The queue moved on to it (the song before ended, or the listener skipped): an unplayable song is passed over, as
        /// long as that does not happen several times running (then the trouble is not the song).
        /// </summary>
        public sealed record Passing(int FailuresInARow) : Arrival;
    }

    private static class Keys
    {
        public const string RepeatMode = "player.repeatMode";
        public const string Shuffle = "player.shuffle";
        public const string Autoplay = "player.autoplay";
        public const string Volume = "player.volume";
    }

    private sealed record Extras(string? Lyrics, string? Related);

    /// <summary>Where the song was, and when, when the time heard was last looked at.</summary>
    private sealed record HeardMark(double Position, long AtMillis);

    /// <summary>After this many unplayable songs in a row the player stops passing over them.</summary>
    private const int MostSkipsInARow = 3;

    private readonly IMusicApi api;
    private readonly IPlaybackEngine engine;
    private readonly IKeyValueStore storage;
    private readonly TimeProvider time;
    private readonly Random random;

    private Arrival arrival = new Arrival.Chosen();

    /// <summary>The order to put back when shuffle is turned off; null while shuffle is off.</summary>
    private IReadOnlyList<Guid>? orderBefore;

    /// <summary>Loads more of a radio queue.</summary>
    private string? continuation;

    /// <summary>Goes up whenever the queue is replaced, so answers to older requests are dropped.</summary>
    private int generation;

    /// <summary>
    /// The queue (its generation) a request for more is out for; null while none is. A request for an earlier queue does
    /// not hold up this one.
    /// </summary>
    private int? fetchingMoreFor;

    private CancellationTokenSource? skip;
    private CancellationTokenSource? sleep;
    private CancellationTokenSource? ticker;
    private readonly Dictionary<string, Extras> extras = [];

    /// <summary>The level <see cref="ToggleMute"/> brings back: the last volume above zero.</summary>
    private double unmutedVolume = 0.6;

    /// <summary>How long the current song has been heard this time round, in seconds.</summary>
    private double heard;
    private HeardMark? heardMark;
    private bool didCountListen;

    /// <param name="random">What shuffles: a test passes a seeded one.</param>
    public PlayerStore(IMusicApi api, IPlaybackEngine engine, IKeyValueStore storage, TimeProvider? time = null, Random? random = null)
    {
        this.api = api;
        this.engine = engine;
        this.storage = storage;
        this.time = time ?? TimeProvider.System;
        this.random = random ?? Random.Shared;
        var volume = double.TryParse(storage.GetString(Keys.Volume), NumberStyles.Float, CultureInfo.InvariantCulture, out var saved)
            ? ClampedVolume(saved)
            : 1;
        if (volume > 0) unmutedVolume = volume;
        if (storage.GetBoolean(Keys.Shuffle) == true) orderBefore = [];
        State = new(new PlayerState
        {
            RepeatMode = RepeatModes.FromRawValue(storage.GetString(Keys.RepeatMode)) ?? RepeatMode.Off,
            IsAutoplayEnabled = storage.GetBoolean(Keys.Autoplay) ?? true,
            IsShuffled = orderBefore is not null,
            Volume = volume,
        });
        engine.Delegate = this;
        engine.Volume = volume;
    }

    // What the screens read

    /// <summary>Everything a screen shows apart from the time.</summary>
    public Observable<PlayerState> State { get; }

    /// <summary>The time.</summary>
    public PlaybackClock Clock { get; } = new();

    public IReadOnlyList<QueueEntry> Queue => State.Value.Queue;
    public Guid? CurrentEntryId => State.Value.CurrentEntryId;
    public PlaybackStatus Status => State.Value.Status;
    public QueueSource? Source => State.Value.Source;
    public RepeatMode RepeatMode => State.Value.RepeatMode;
    public bool IsShuffled => State.Value.IsShuffled;
    public LikeStatus LikeStatus => State.Value.LikeStatus;
    public SleepTimer? SleepTimer => State.Value.SleepTimer;
    public bool IsLoadingQueue => State.Value.IsLoadingQueue;
    public string? AudioFormat => State.Value.AudioFormat;
    public string? AudioOutput => State.Value.AudioOutput;
    public int? CurrentIndex => State.Value.CurrentIndex;
    public Song? Current => State.Value.Current;
    public IReadOnlyList<QueueEntry> UpNext => State.Value.UpNext;
    public bool IsPlayingOrAboutTo => State.Value.IsPlayingOrAboutTo;
    public bool HasNext => State.Value.HasNext;
    public bool HasPrevious => State.Value.HasPrevious;

    /// <summary>When on, a radio of similar songs carries on after the last queued song.</summary>
    public bool IsAutoplayEnabled
    {
        get => State.Value.IsAutoplayEnabled;
        set
        {
            Update(state => state with { IsAutoplayEnabled = value });
            storage.Set(Keys.Autoplay, value);
            PrepareNext();
        }
    }

    /// <summary>The player's own volume, 0...1, whatever it is given. Kept across launches.</summary>
    public double Volume
    {
        get => State.Value.Volume;
        set
        {
            var volume = ClampedVolume(value);
            Update(state => state with { Volume = volume });
            storage.Set(Keys.Volume, volume.ToString("R", CultureInfo.InvariantCulture));
            engine.Volume = volume;
            if (volume > 0) unmutedVolume = volume;
        }
    }

    /// <summary>Silences the player, or brings back the last level it had above zero.</summary>
    public void ToggleMute() => Volume = Volume > 0 ? 0 : Math.Max(unmutedVolume, 0.05);

    private static double ClampedVolume(double volume) => double.IsNaN(volume) ? 1 : Math.Clamp(volume, 0, 1);

    /// <summary>Called after anything the system's media controls would show has changed (song, playing or paused, a jump in time).</summary>
    public Action<PlayerStore>? OnChange { get; set; }

    /// <summary>
    /// Called once each time the listener has really heard a song: 30 seconds of it playing, or half of a song shorter than
    /// a minute. Paused time and seeking do not count; a song on repeat counts each time round. Called on the next turn of
    /// the store's thread, never inside the engine's callback that heard it: counting can start downloads on that same engine.
    /// </summary>
    public Action<Song>? OnListen { get; set; }

    // Starting playback

    /// <summary>Plays one song now and fills the queue with a radio based on it (a tap on a song in search or on Home).</summary>
    public void Play(Song song)
    {
        var entry = new QueueEntry(song);
        ReplaceQueue([entry], entry.Id, new QueueSource(QueueSourceKind.Radio, "Radio", song.Title));
        Update(state => state with { IsLoadingQueue = true });
        _ = LoadRadioAsync(song, generation);
    }

    private async Task LoadRadioAsync(Song song, int request)
    {
        await Task.Yield();
        var radio = await Attempt(() => api.WatchQueueAsync(new WatchEndpoint(VideoId: song.VideoId)));
        if (request != generation) return;
        if (radio is not null)
        {
            RememberExtras(song.VideoId, radio);
            // The radio starts with the song itself; everything after it goes up next.
            var start = radio.Songs.TakeWhile(each => each.VideoId != song.VideoId).Count();
            AppendArrivals(radio.Songs.Skip(start < radio.Songs.Count ? start + 1 : 0).Where(each => each.IsAvailable));
            SetContinuation(radio.Continuation);
            PrepareNext();
        }
        Update(state => state with { IsLoadingQueue = false });
    }

    /// <summary>
    /// Plays a list (an album, a playlist, "Top songs") from the song at <paramref name="startAt"/>.
    /// <paramref name="shuffled"/> sets shuffle for it (the list's own Play or Shuffle button); null keeps the listener's
    /// setting (a tap on one of its songs).
    /// </summary>
    public void Play(IReadOnlyList<Song> songs, int startAt = 0, QueueSource? source = null, bool? shuffled = null)
    {
        var entries = new List<QueueEntry>(songs.Count);
        Guid? chosen = null;
        for (var index = 0; index < songs.Count; index++)
        {
            if (!songs[index].IsAvailable && index != startAt) continue;
            entries.Add(new QueueEntry(songs[index]));
            if (index == startAt) chosen = entries[^1].Id;
        }
        if (entries.Count == 0) return;
        ReplaceQueue([.. entries], chosen ?? entries[0].Id, source, shuffled);
    }

    /// <summary>
    /// Plays what a button's endpoint describes: "Shuffle", "Radio", "Play" on a playlist card. The queue keeps the
    /// service's order; <paramref name="shuffled"/> only sets the listener's shuffle (an artist's Shuffle button), null
    /// keeps it.
    /// </summary>
    public void Play(WatchEndpoint endpoint, QueueSource? source = null, bool? shuffled = null)
    {
        generation += 1;
        Update(state => state with { IsLoadingQueue = true });
        if (Queue.Count == 0) SetStatus(new PlaybackStatus.Loading());
        _ = LoadEndpointAsync(endpoint, source, shuffled, generation);
    }

    private async Task LoadEndpointAsync(WatchEndpoint endpoint, QueueSource? source, bool? shuffled, int request)
    {
        await Task.Yield();
        var result = await Attempt(() => api.WatchQueueAsync(endpoint));
        if (request != generation) return;
        QueueEntry[] entries = [.. (result?.Songs ?? []).Where(song => song.IsAvailable).Select(song => new QueueEntry(song))];
        if (result is null || entries.Length == 0)
        {
            var trouble = result is null ? "Couldn't load this. Check your connection." : "Nothing to play here.";
            if (Queue.Count == 0) SetStatus(new PlaybackStatus.Failed(trouble));
            Update(state => state with { IsLoadingQueue = false });
            return;
        }
        var wanted = result.Songs.ElementAtOrDefault(result.CurrentIndex)?.VideoId;
        var start = entries.FirstOrDefault(entry => entry.Song.VideoId == wanted) ?? entries[0];
        if (endpoint.VideoId is { } id) RememberExtras(id, result);
        ReplaceQueue(entries, start.Id, source, shuffled, keepsOrder: true);
        SetContinuation(result.Continuation);
    }

    /// <summary>Starts a radio of songs like <paramref name="song"/>.</summary>
    public void StartRadio(Song song) => Play(song);

    // Transport

    public void TogglePlayPause()
    {
        if (IsPlayingOrAboutTo) Pause();
        else if (Status is PlaybackStatus.Paused) Resume();
        else if (Status.IsFailure) Retry();
    }

    public void Resume()
    {
        if (Current is null) return;
        SyncClock();
        // At the very end of the last song, "play" starts it again.
        if (IsAtEnd) Seek(0);
        engine.Play();
    }

    public void Pause() => engine.Pause();

    /// <summary>Tries the current song again after a failure.</summary>
    public void Retry()
    {
        if (Current is not { } song) return;
        skip?.Cancel();
        arrival = new Arrival.Chosen();
        Start(song, 0);
    }

    public void Seek(double seconds)
    {
        if (Current is null) return;
        SyncClock();
        var target = Math.Max(0, Clock.Duration > 0 ? Math.Min(seconds, Clock.Duration) : seconds);
        // Back from the very end of the song: it is played again, a new play.
        if (IsAtEnd && target < Clock.Position) StartListening();
        engine.Seek(target);
        Clock.State.Value = Clock.State.Value with { Position = target };
        heardMark = new HeardMark(target, time.Now());
        OnChange?.Invoke(this);
    }

    private bool IsAtEnd => Clock.Duration > 0 && Clock.Position >= Clock.Duration - 0.25;

    /// <summary>The next song. At the end of the queue: loads more of a radio.</summary>
    public void Next()
    {
        if (CurrentIndex is not { } index) return;
        if (index + 1 < Queue.Count) Move(Queue[index + 1]);
        else FetchMore(thenAdvance: true);
    }

    /// <summary>Back to the start of the song, or to the song before when already near the start.</summary>
    public void Previous()
    {
        if (CurrentIndex is not { } index) return;
        SyncClock();
        if (Clock.Position > 3 || index == 0)
        {
            Seek(0);
            if (Status is PlaybackStatus.Paused) Resume();
        }
        else
        {
            Move(Queue[index - 1]);
        }
    }

    /// <summary>Plays a queued entry now (a tap in "Up next").</summary>
    public void Jump(Guid entryId) => Move(entryId, new Arrival.Chosen());

    public void Stop()
    {
        generation += 1;
        skip?.Cancel();
        engine.Stop();
        SetContinuation(null);
        Update(state => state with { Queue = [], CurrentEntryId = null, Source = null, IsLoadingQueue = false });
        SetStatus(new PlaybackStatus.Idle());
        Clock.State.Value = new ClockState();
        SetSleepTimer(null);
        OnChange?.Invoke(this);
    }

    // Queue

    /// <summary>Puts songs right after the current one.</summary>
    public void PlayNext(IReadOnlyList<Song> songs)
    {
        var entries = Entries(songs.Where(song => song.IsAvailable));
        if (entries.Length == 0) return;
        if (CurrentIndex is not { } index)
        {
            Play(songs);
            return;
        }
        SetQueue([.. Queue.Take(index + 1), .. entries, .. Queue.Skip(index + 1)]);
        // Kept first in the order that shuffle off puts back.
        if (orderBefore is not null) SetShuffle([.. entries.Select(entry => entry.Id), .. orderBefore]);
        PrepareNext();
    }

    /// <summary>Puts songs at the end of the queue.</summary>
    public void AddToQueue(IReadOnlyList<Song> songs)
    {
        if (!songs.Any(song => song.IsAvailable)) return;
        if (CurrentIndex is null)
        {
            Play(songs);
            return;
        }
        AppendArrivals(songs.Where(song => song.IsAvailable));
        PrepareNext();
    }

    /// <summary>
    /// Reorders the queue (drag in "Up next"). Offsets are positions in the queue; <paramref name="toOffset"/> is counted
    /// before the move.
    /// </summary>
    public void MoveQueue(IReadOnlyCollection<int> fromOffsets, int toOffset)
    {
        var from = fromOffsets.Where(offset => offset >= 0 && offset < Queue.Count).ToHashSet();
        if (from.Count == 0) return;
        var moving = Queue.Where((_, offset) => from.Contains(offset));
        var before = Queue.Where((_, offset) => offset < toOffset && !from.Contains(offset));
        var after = Queue.Where((_, offset) => offset >= toOffset && !from.Contains(offset));
        SetQueue([.. before, .. moving, .. after]);
        // The listener has put the queue in an order of their own: that is now the order to keep.
        if (IsShuffled) SetShuffle([.. Queue.Select(entry => entry.Id)]);
        PrepareNext();
    }

    public void RemoveFromQueue(IReadOnlySet<Guid> entryIds)
    {
        if (entryIds.Count == 0) return;
        if (CurrentIndex is { } index && entryIds.Contains(Queue[index].Id))
        {
            // The current song goes: carry on with the next that stays, or stop.
            var successor = Queue.Skip(index + 1).FirstOrDefault(entry => !entryIds.Contains(entry.Id));
            if (successor is null)
            {
                Stop();
                return;
            }
            SetQueue([.. Queue.Where(entry => !entryIds.Contains(entry.Id))]);
            Move(successor);
            return;
        }
        SetQueue([.. Queue.Where(entry => !entryIds.Contains(entry.Id))]);
        PrepareNext();
    }

    /// <summary>Empties "Up next", keeping what has played and the current song.</summary>
    public void ClearUpNext()
    {
        if (CurrentIndex is not { } index) return;
        SetQueue([.. Queue.Take(index + 1)]);
        SetContinuation(null);
        PrepareNext();
    }

    public void ToggleShuffle()
    {
        var played = (CurrentIndex ?? -1) + 1;
        QueueEntry[] upcoming = [.. Queue.Skip(played)];
        if (orderBefore is not { } order)
        {
            SetShuffle([.. upcoming.Select(entry => entry.Id)]);
            random.Shuffle(upcoming);
        }
        else
        {
            SetShuffle(null);
            // Back to the order from before, for the entries that are still queued; newer ones keep their place after them.
            var rank = new Dictionary<Guid, int>(order.Count);
            for (var position = 0; position < order.Count; position++) rank.TryAdd(order[position], position);
            upcoming = [.. upcoming.OrderBy(entry => rank.GetValueOrDefault(entry.Id, int.MaxValue))];
        }
        if (upcoming.Length > 0) SetQueue([.. Queue.Take(played), .. upcoming]);
        PrepareNext();
    }

    public void CycleRepeatMode() => SetRepeatMode(RepeatMode switch
    {
        RepeatMode.Off => RepeatMode.Forever,
        RepeatMode.Forever => RepeatMode.Once,
        _ => RepeatMode.Off,
    });

    public void SetRepeatMode(RepeatMode mode)
    {
        Update(state => state with { RepeatMode = mode });
        storage.Set(Keys.RepeatMode, mode.RawValue());
        PrepareNext();
    }

    // The current song's extras

    /// <summary>Rates the current song. Shows at once; put back if the service refuses.</summary>
    public void SetLike(LikeStatus newStatus)
    {
        if (CurrentIndex is not { } index) return;
        var entry = Queue[index];
        SetRating(entry.Id, newStatus);
        OnChange?.Invoke(this);
        _ = SendRatingAsync(entry, newStatus);
    }

    private async Task SendRatingAsync(QueueEntry entry, LikeStatus newStatus)
    {
        await Task.Yield();
        try
        {
            await api.RateAsync(entry.Song.VideoId, newStatus);
        }
        catch (Exception)
        {
            // Refused: put the rating back on that entry, wherever in the queue it is now.
            if (Queue.FirstOrDefault(each => each.Id == entry.Id)?.Song.LikeStatus != newStatus) return;
            SetRating(entry.Id, entry.Song.LikeStatus);
            OnChange?.Invoke(this);
        }
    }

    private void SetRating(Guid entryId, LikeStatus? rating) =>
        SetQueue([.. Queue.Select(entry => entry.Id == entryId ? entry with { Song = entry.Song with { LikeStatus = rating } } : entry)]);

    /// <summary>The current song's lyrics, or null when it has none. Throws when they cannot be fetched.</summary>
    public async Task<Lyrics?> LyricsAsync(CancellationToken cancel = default)
    {
        if (Current is not { } song) return null;
        var browseId = (await ExtrasAsync(song, cancel)).Lyrics;
        return browseId is null ? null : await api.LyricsAsync(browseId, cancel);
    }

    /// <summary>The shelves of the player's "Related" tab for the current song. Throws when they cannot be fetched.</summary>
    public async Task<IReadOnlyList<Shelf>> RelatedAsync(CancellationToken cancel = default)
    {
        if (Current is not { } song) return [];
        var browseId = (await ExtrasAsync(song, cancel)).Related;
        return browseId is null ? [] : await api.RelatedAsync(browseId, cancel);
    }

    /// <summary>Pauses after a while, or at the end of the song. Null turns the timer off.</summary>
    public void SetSleepTimer(SleepTimer? timer)
    {
        sleep?.Cancel();
        Update(state => state with { SleepTimer = timer });
        if (timer is not SleepTimer.At at) return;
        sleep = new CancellationTokenSource();
        _ = SleepAsync(TimeSpan.FromMilliseconds(Math.Max(0, at.AtMillis - time.Now())), sleep.Token);
    }

    private async Task SleepAsync(TimeSpan wait, CancellationToken cancel)
    {
        await Task.Delay(wait, time, cancel);
        Pause();
        Update(state => state with { SleepTimer = null });
    }

    // From the engine

    public void EngineDidChange(IPlaybackEngine engine, EngineState state)
    {
        // What was heard since the last look still belongs to the state that ends here.
        if (Status is PlaybackStatus.Playing) SyncClock();
        SetStatus(state switch
        {
            EngineState.Loading => new PlaybackStatus.Loading(),
            EngineState.Playing => new PlaybackStatus.Playing(),
            EngineState.Buffering => new PlaybackStatus.Buffering(),
            EngineState.Failed failed => new PlaybackStatus.Failed(failed.Message),
            _ => new PlaybackStatus.Paused(),
        });
        if (Status.IsFailure) PassOverIfUnplayable();
        if (Status is PlaybackStatus.Playing && arrival is Arrival.Passing) arrival = new Arrival.Passing(0);
        SyncClock();
        OnChange?.Invoke(this);
    }

    public void EngineDidAdvanceToPreparedSong(IPlaybackEngine engine)
    {
        if (SuccessorForAutoAdvance() is not { } index) return;
        Update(state => state with { CurrentEntryId = Queue[index].Id });
        StartListening();
        DidChangeSong();
        if (SleepTimer is not SleepTimer.EndOfSong) return;
        Pause();
        Update(state => state with { SleepTimer = null });
    }

    public void EngineDidFinishSong(IPlaybackEngine engine)
    {
        if (SleepTimer is SleepTimer.EndOfSong)
        {
            Update(state => state with { SleepTimer = null });
            RestAtEnd();
        }
        else if (RepeatMode != RepeatMode.Off && Current is { } song)
        {
            StartListening();
            Start(song, 0);
            // After the load, so the song that now follows is prepared behind this last play.
            if (RepeatMode == RepeatMode.Once) SetRepeatMode(RepeatMode.Off);
        }
        else if (SuccessorForAutoAdvance() is { } index)
        {
            Move(Queue[index]);
        }
        else if (IsAutoplayEnabled && (continuation is not null || Source?.Kind != QueueSourceKind.Radio))
        {
            FetchMore(thenAdvance: true, songEnded: true);
        }
        else
        {
            RestAtEnd();
        }
    }

    private void RestAtEnd()
    {
        SetStatus(new PlaybackStatus.Paused());
        SyncClock();
        OnChange?.Invoke(this);
    }

    // Inside: the state

    private void Update(Func<PlayerState, PlayerState> change) => State.Value = change(State.Value);

    private void SetQueue(QueueEntry[] queue) => Update(state => state with { Queue = queue });

    /// <summary>The clock's ticker follows the status here and nowhere else.</summary>
    private void SetStatus(PlaybackStatus status)
    {
        Update(state => state with { Status = status });
        RestartTicker();
    }

    /// <summary>
    /// Shuffle is either off (null), or on together with the order to put back. It is the listener's setting, like repeat:
    /// it stays on for every list started after it, and across launches.
    /// </summary>
    private void SetShuffle(IReadOnlyList<Guid>? order)
    {
        orderBefore = order;
        Update(state => state with { IsShuffled = order is not null });
        storage.Set(Keys.Shuffle, order is not null);
    }

    private void SetContinuation(string? token)
    {
        continuation = token;
        Update(state => state with { HasContinuation = token is not null });
    }

    private static QueueEntry[] Entries(IEnumerable<Song> songs) => [.. songs.Select(song => new QueueEntry(song))];

    // Inside: moving through the queue

    /// <summary>
    /// <paramref name="shuffled"/> sets shuffle for the new queue; null keeps it as it is. Shuffled, the chosen song comes
    /// first and every other one follows in random order, unless <paramref name="keepsOrder"/>: a queue the service returned
    /// keeps its order, and shuffle on then records that same order for when it goes off.
    /// </summary>
    private void ReplaceQueue(QueueEntry[] entries, Guid current, QueueSource? source, bool? shuffled = null, bool keepsOrder = false)
    {
        generation += 1;
        if (shuffled ?? IsShuffled)
        {
            var chosen = entries.First(entry => entry.Id == current);
            QueueEntry[] others = [.. entries.Where(entry => entry.Id != current)];
            SetShuffle([.. others.Select(entry => entry.Id)]);
            if (!keepsOrder)
            {
                random.Shuffle(others);
                entries = [chosen, .. others];
            }
        }
        else
        {
            SetShuffle(null);
        }
        SetContinuation(null);
        Update(state => state with { Queue = entries, Source = source, IsLoadingQueue = false });
        Move(current, new Arrival.Chosen());
    }

    /// <summary>
    /// Songs that join the end of the queue. They keep the order they came in, shuffle or not, and that order is recorded
    /// for when shuffle goes off.
    /// </summary>
    private void AppendArrivals(IEnumerable<Song> songs)
    {
        var entries = Entries(songs);
        if (orderBefore is not null) SetShuffle([.. orderBefore, .. entries.Select(entry => entry.Id)]);
        SetQueue([.. Queue, .. entries]);
    }

    /// <summary>
    /// Makes an entry the current song and starts it. <paramref name="next"/> says whether the listener picked it or the
    /// queue moved on to it (null); passing over keeps count of failures in a row.
    /// </summary>
    private void Move(Guid entryId, Arrival? next = null)
    {
        if (Queue.FirstOrDefault(entry => entry.Id == entryId) is { } entry) Move(entry, next);
    }

    private void Move(QueueEntry entry, Arrival? next = null)
    {
        skip?.Cancel();
        arrival = next ?? (arrival is Arrival.Passing && Status.IsFailure ? arrival : new Arrival.Passing(0));
        Update(state => state with { CurrentEntryId = entry.Id });
        StartListening();
        Start(entry.Song, 0);
        DidChangeSong();
    }

    /// <summary>The current song cannot be played. If the queue was passing through it, move on after a moment.</summary>
    private void PassOverIfUnplayable()
    {
        if (arrival is not Arrival.Passing passing || CurrentIndex is not { } index) return;
        if (passing.FailuresInARow + 1 >= MostSkipsInARow || index + 1 >= Queue.Count) return;
        arrival = new Arrival.Passing(passing.FailuresInARow + 1);
        skip?.Cancel();
        skip = new CancellationTokenSource();
        _ = PassOverAsync(CurrentEntryId, skip.Token);
    }

    private async Task PassOverAsync(Guid? failed, CancellationToken cancel)
    {
        // Long enough to read what went wrong.
        await Task.Delay(TimeSpan.FromMilliseconds(1200), time, cancel);
        if (CurrentIndex is not { } index || CurrentEntryId != failed || !Status.IsFailure || index + 1 >= Queue.Count) return;
        Move(Queue[index + 1]);
    }

    /// <summary>Loads the song into the engine. Not a new play by itself: a retry carries on the play that failed.</summary>
    private void Start(Song song, double seconds)
    {
        Clock.State.Value = new ClockState(seconds, song.Duration ?? 0);
        SetStatus(new PlaybackStatus.Loading());
        engine.Load(song, autoplay: true, startAt: seconds);
    }

    private void DidChangeSong()
    {
        SyncClock();
        RestartTicker();
        PrepareNext();
        if (CurrentIndex is { } index && index >= Queue.Count - 3) FetchMore(thenAdvance: false);
        OnChange?.Invoke(this);
    }

    /// <summary>The place in the queue that follows by itself when the current song ends.</summary>
    private int? SuccessorForAutoAdvance() =>
        RepeatMode == RepeatMode.Off && CurrentIndex is { } index && index + 1 < Queue.Count ? index + 1 : null;

    private void PrepareNext()
    {
        var successor = SuccessorForAutoAdvance();
        engine.PrepareNext(successor is { } at ? Queue[at].Song : null);
        // And the few after that, for fetching ahead.
        engine.FetchAhead(successor is { } from ? [.. Queue.Skip(from + 1).Take(3).Select(entry => entry.Song)] : []);
    }

    /// <summary>
    /// Loads more of the radio. At the end of a plain list, starts a radio from its last song when autoplay is on.
    /// <paramref name="songEnded"/> says that nothing plays while it loads.
    /// </summary>
    private void FetchMore(bool thenAdvance, bool songEnded = false)
    {
        if (fetchingMoreFor == generation || Queue.Count == 0) return;
        if (continuation is null && !(IsAutoplayEnabled && thenAdvance)) return;
        fetchingMoreFor = generation;
        _ = FetchMoreAsync(continuation, Queue[^1].Song.VideoId, thenAdvance, songEnded, generation);
    }

    private async Task FetchMoreAsync(string? token, string lastId, bool thenAdvance, bool songEnded, int request)
    {
        var known = Queue.Select(entry => entry.Song.VideoId).ToHashSet();
        var entryId = CurrentEntryId;
        await Task.Yield();
        IReadOnlyList<Song> songs = [];
        string? nextToken = null;
        var failed = false;
        if (token is not null)
        {
            var more = await Attempt(() => api.WatchQueueContinuationAsync(token));
            failed = more is null;
            songs = more?.Songs ?? [];
            nextToken = more?.Continuation;
        }
        else if (await Attempt(() => api.WatchQueueAsync(new WatchEndpoint(VideoId: lastId))) is { } radio)
        {
            songs = radio.Songs;
            nextToken = radio.Continuation;
        }
        if (fetchingMoreFor == request) fetchingMoreFor = null;
        if (request != generation) return;
        if (failed)
        {
            // The radio's place is kept, so that it carries on the next time more is asked for, instead of ending here.
            if (songEnded && entryId == CurrentEntryId) RestAtEnd();
            return;
        }
        SetContinuation(nextToken);
        AppendArrivals(songs.Where(song => song.IsAvailable && !known.Contains(song.VideoId)));
        PrepareNext();
        if (!thenAdvance) return;
        if (CurrentIndex is { } index && index + 1 < Queue.Count)
        {
            Move(Queue[index + 1]);
        }
        else
        {
            SetStatus(new PlaybackStatus.Paused());
            OnChange?.Invoke(this);
        }
    }

    private void RememberExtras(string videoId, WatchQueue queue) =>
        extras[videoId] = new Extras(queue.LyricsBrowseId, queue.RelatedBrowseId);

    private async Task<Extras> ExtrasAsync(Song song, CancellationToken cancel)
    {
        if (extras.TryGetValue(song.VideoId, out var known)) return known;
        RememberExtras(song.VideoId, await api.WatchQueueAsync(new WatchEndpoint(VideoId: song.VideoId), cancel));
        return extras[song.VideoId];
    }

    /// <summary>A call whose failure is met with "nothing came back". A timeout is a failure too: nobody cancels these.</summary>
    private static async Task<T?> Attempt<T>(Func<Task<T>> call) where T : class
    {
        try
        {
            return await call();
        }
        catch (Exception)
        {
            return null;
        }
    }

    // Inside: time

    private void SyncClock()
    {
        var duration = engine.Duration;
        Clock.State.Value = new ClockState(engine.Position, duration > 0 ? duration : Clock.Duration, engine.BufferedFraction);
        var format = engine.FormatDescription;
        var output = format is null ? null : engine.OutputDescription;
        if (format != AudioFormat || output != AudioOutput)
        {
            Update(state => state with { AudioFormat = format, AudioOutput = output });
        }
        NoteListening();
    }

    /// <summary>A song starts (again): nothing of it heard yet.</summary>
    private void StartListening()
    {
        heard = 0;
        heardMark = null;
        didCountListen = false;
    }

    private double NeededToCount => Clock.Duration is > 0 and < 60 ? Clock.Duration / 2 : 30;

    /// <summary>Adds the time heard since the last look, and counts the song once enough of it has been heard.</summary>
    private void NoteListening()
    {
        var now = time.Now();
        var mark = heardMark;
        heardMark = new HeardMark(Clock.Position, now);
        if (Status is not PlaybackStatus.Playing || didCountListen || mark is null || Current is not { } song) return;
        var moved = Clock.Position - mark.Position;
        // The position can only run as fast as time passes: a bigger jump is a seek, not listening.
        if (moved > 0 && moved <= (now - mark.AtMillis) / 1000.0 + 1) heard += moved;
        if (heard < NeededToCount) return;
        didCountListen = true;
        _ = ReportListenAsync(song);
    }

    private async Task ReportListenAsync(Song song)
    {
        await Task.Yield();
        OnListen?.Invoke(song);
    }

    private void RestartTicker()
    {
        ticker?.Cancel();
        ticker = null;
        if (!IsPlayingOrAboutTo || CurrentEntryId is null) return;
        ticker = new CancellationTokenSource();
        _ = TickAsync(ticker.Token);
    }

    private async Task TickAsync(CancellationToken cancel)
    {
        while (true)
        {
            // Unseen, the clock only has to be right enough to count what is heard.
            var wait = Clock.State.HasObservers ? 0.1 : didCountListen ? 1 : Math.Clamp(NeededToCount - heard, 0.1, 1);
            await Task.Delay(TimeSpan.FromSeconds(wait), time, cancel);
            SyncClock();
        }
    }
}
