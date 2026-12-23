using BoomBoom.Core;
using BoomBoom.Logic;
using Xunit;

namespace BoomBoom.Logic.Tests;

/// <summary>What the player's tests share: a store on virtual time, and short ways to name songs.</summary>
public abstract class PlayerTests
{
    private protected readonly TestLoop loop = new();

    private protected (PlayerStore Store, SimulatedEngine Engine) MakeStore(
        IMusicApi? api = null, IKeyValueStore? storage = null, Random? random = null)
    {
        var engine = new SimulatedEngine(loop) { LoadDelay = TimeSpan.FromMilliseconds(5) };
        return (new PlayerStore(api ?? new StubApi(), engine, storage ?? new InMemoryKeyValueStore(), loop, random), engine);
    }

    /// <summary>A store whose saved settings a test can look at.</summary>
    private protected (PlayerStore Store, InMemoryKeyValueStore Storage) MakeStoreKeepingStorage()
    {
        var storage = new InMemoryKeyValueStore();
        return (MakeStore(storage: storage).Store, storage);
    }

    private protected static Song Song(string id, double duration) => new(id, id.ToUpperInvariant(), Duration: duration);

    private protected static List<Song> Numbered(int count, string prefix, double duration) =>
        [.. Enumerable.Range(0, count).Select(i => Song($"{prefix}{i}", duration))];

    private protected static List<string> Named(int first, int last, string prefix) =>
        [.. Enumerable.Range(first, last - first + 1).Select(i => $"{prefix}{i}")];

    private protected static string[] Ids(IEnumerable<QueueEntry> entries) => [.. entries.Select(it => it.Song.VideoId)];

    private protected static HashSet<T> Set<T>(params T[] items) => [.. items];
}

public class PlayerStoreTests : PlayerTests
{
    /// <summary>A service that refuses every rating and every queue.</summary>
    private sealed class RefusingApi : FakeMusicApi
    {
        public override Task RateAsync(string videoId, LikeStatus status, CancellationToken cancel = default) =>
            Task.FromException(new MusicApiException.Unauthorized());

        public override Task<WatchQueue> WatchQueueAsync(WatchEndpoint endpoint, CancellationToken cancel = default) =>
            Task.FromException<WatchQueue>(new MusicApiException.Network("down"));
    }

    /// <summary>A service whose answers can be held back, by the song or the token asked for.</summary>
    private sealed class HeldApi : StubApi
    {
        public Dictionary<string, TaskCompletionSource> Held { get; } = [];

        public void Hold(params string[] what)
        {
            foreach (var name in what) Held[name] = new TaskCompletionSource();
        }

        public override async Task<WatchQueue> WatchQueueAsync(WatchEndpoint endpoint, CancellationToken cancel = default)
        {
            if (Held.TryGetValue(endpoint.VideoId ?? "", out var gate)) await gate.Task;
            return await base.WatchQueueAsync(endpoint, cancel);
        }

        public override async Task<SongsContinuation> WatchQueueContinuationAsync(string token, CancellationToken cancel = default)
        {
            if (Held.TryGetValue(token, out var gate)) await gate.Task;
            return await base.WatchQueueContinuationAsync(token, cancel);
        }
    }

    [Fact]
    public void ASlowRequestForAnEarlierQueueDoesNotHoldUpTheNewOnes() => loop.Run(() =>
    {
        var api = new HeldApi { RadioLength = 1 };
        api.Hold("more-a");
        var (store, _) = MakeStore(api);
        store.Play(new WatchEndpoint("a"));
        loop.RunPending();
        store.Next();
        loop.RunPending();
        store.Play(new WatchEndpoint("b"));
        loop.RunPending();
        store.Next();
        loop.RunPending();
        Assert.Equal(["b", "b-r1", "more-b-1", "more-b-2", "more-b-3"], Ids(store.Queue));
    });

    [Fact]
    public void SongsOfTheOldQueueDoNotJoinTheOneAnEndpointStarted() => loop.Run(() =>
    {
        var api = new HeldApi { RadioLength = 1 };
        api.Hold("more-a", "b", "more-b");
        var (store, _) = MakeStore(api);
        store.Play(new WatchEndpoint("a"));
        loop.RunPending();
        // The old queue asks for more while the new one is still on its way.
        store.Play(new WatchEndpoint("b"));
        store.Next();
        loop.RunPending();
        api.Held["b"].SetResult();
        loop.RunPending();
        Assert.Equal(["b", "b-r1"], Ids(store.Queue));
        api.Held["more-a"].SetResult();
        loop.RunPending();
        Assert.Equal(["b", "b-r1"], Ids(store.Queue));
        Assert.False(store.IsLoadingQueue);
    });

    [Fact]
    public void PlayingASongFillsTheQueueWithItsRadio() => loop.Run(async () =>
    {
        var (store, _) = MakeStore();
        store.Play(new Song("abc", "Abc", Duration: 200));
        Assert.Equal("abc", store.Current?.VideoId);
        Assert.IsType<PlaybackStatus.Loading>(store.Status);
        Assert.True(loop.Eventually(() => store.Status is PlaybackStatus.Playing && store.Queue.Count == 6));
        Assert.Equal(["abc", "abc-r1", "abc-r2", "abc-r3", "abc-r4", "abc-r5"], Ids(store.Queue));
        Assert.Equal(QueueSourceKind.Radio, store.Source?.Kind);
        Assert.Equal("lyrics-abc", (await store.LyricsAsync())?.Lines[0].Text);
    });

    [Fact]
    public void PlayingAListStartsAtTheChosenSong() => loop.Run(() =>
    {
        var (store, _) = MakeStore();
        store.Play(FakeMusicApi.Songs(5), startAt: 2, source: new QueueSource(QueueSourceKind.Album, "Album", "A"));
        Assert.Equal("v2", store.Current?.VideoId);
        Assert.True(store.HasPrevious && store.HasNext);
        store.Next();
        Assert.Equal("v3", store.Current?.VideoId);
        store.Previous();
        Assert.Equal("v2", store.Current?.VideoId);
        Assert.Equal(["v3", "v4"], Ids(store.UpNext));
    });

    [Fact]
    public void PreviousRestartsTheSongWhenWellIntoIt() => loop.Run(() =>
    {
        var (store, _) = MakeStore();
        store.Play(FakeMusicApi.Songs(3), startAt: 1);
        Assert.True(loop.Eventually(() => store.Status is PlaybackStatus.Playing));
        store.Seek(50);
        store.Previous();
        Assert.Equal("v1", store.Current?.VideoId);
        Assert.Equal(0, store.Clock.Position);
    });

    [Fact]
    public void QueueEdits() => loop.Run(() =>
    {
        var (store, _) = MakeStore();
        store.Play(FakeMusicApi.Songs(4), startAt: 0);
        store.PlayNext([new Song("n", "Next")]);
        store.AddToQueue([new Song("z", "Last")]);
        Assert.Equal(["v0", "n", "v1", "v2", "v3", "z"], Ids(store.Queue));
        store.MoveQueue([5], toOffset: 1);
        Assert.Equal(["v0", "z", "n", "v1", "v2", "v3"], Ids(store.Queue));
        var removed = store.Queue[2].Id;
        store.RemoveFromQueue(Set(removed));
        Assert.Equal(["v0", "z", "v1", "v2", "v3"], Ids(store.Queue));
        // Removing the current song moves on to the next.
        store.RemoveFromQueue(Set(store.Queue[0].Id));
        Assert.Equal("z", store.Current?.VideoId);
        store.ClearUpNext();
        Assert.Equal(["z"], Ids(store.Queue));
    });

    [Fact]
    public void ShuffleKeepsTheCurrentSongAndCanBeUndone() => loop.Run(() =>
    {
        var (store, _) = MakeStore();
        store.Play(FakeMusicApi.Songs(30), startAt: 3);
        var before = Ids(store.Queue);
        store.ToggleShuffle();
        Assert.True(store.IsShuffled);
        Assert.Equal("v3", store.Current?.VideoId);
        Assert.Equal(before.Take(4), Ids(store.Queue).Take(4));
        Assert.Equal(before.ToHashSet(), Ids(store.Queue).ToHashSet());
        Assert.NotEqual(before, Ids(store.Queue));
        store.ToggleShuffle();
        Assert.False(store.IsShuffled);
        Assert.Equal(before, Ids(store.Queue));
    });

    [Fact]
    public void SongsFollowOnByThemselves() => loop.Run(() =>
    {
        var (store, _) = MakeStore();
        var songs = Numbered(2, "s", 0.25);
        store.Play(songs, startAt: 0);
        Assert.True(loop.Eventually(() => store.Current?.VideoId == "s1"));
    });

    [Fact]
    public void ARadioCarriesOnPastTheEndOfAList() => loop.Run(() =>
    {
        var (store, _) = MakeStore();
        Song[] songs = [new Song("only", "Only", Duration: 0.2)];
        store.Play(songs, startAt: 0, source: new QueueSource(QueueSourceKind.Album, "Album", "A"));
        Assert.True(loop.Eventually(() => store.Current?.VideoId == "only-r1"));
        Assert.True(store.Queue.Count > 1);
    });

    [Fact]
    public void LikingTheCurrentSongStaysWithThatSong() => loop.Run(() =>
    {
        var (store, _) = MakeStore();
        store.Play(FakeMusicApi.Songs(3), startAt: 0);
        Assert.Equal(LikeStatus.Indifferent, store.LikeStatus);
        store.SetLike(LikeStatus.Like);
        Assert.Equal(LikeStatus.Like, store.LikeStatus);
        store.Next();
        Assert.Equal(LikeStatus.Indifferent, store.LikeStatus);
        store.Previous();
        Assert.Equal("v0", store.Current?.VideoId);
        Assert.Equal(LikeStatus.Like, store.LikeStatus);
    });

    [Fact]
    public void ReorderingWhileShuffledKeepsTheListenersOrder() => loop.Run(() =>
    {
        var (store, _) = MakeStore();
        store.Play(FakeMusicApi.Songs(8), startAt: 0);
        store.ToggleShuffle();
        store.MoveQueue([7], toOffset: 1);
        var chosen = Ids(store.Queue);
        store.ToggleShuffle();
        Assert.False(store.IsShuffled);
        Assert.Equal(chosen, Ids(store.Queue));
    });

    // Repeat: off, this song forever, this song once more. Nothing wraps from the last song to the first.

    /// <summary>One tap on repeat from off: the plain loop icon. The song starts over every time it ends; the next never comes.</summary>
    [Fact]
    public void OneTapOnRepeatPlaysTheSongForever() => loop.Run(() =>
    {
        var (store, storage) = MakeStoreKeepingStorage();
        var heard = new List<string>();
        store.OnListen = it => heard.Add(it.VideoId);
        store.Play([Song("loop", 0.6), Song("after", 0.6)]);
        Assert.Equal(RepeatMode.Off, store.RepeatMode);
        store.CycleRepeatMode();
        // Saved as the plain loop icon always was.
        Assert.Equal("all", storage.GetString("player.repeatMode"));
        Assert.True(loop.Eventually(() => heard.Count >= 4, 8));
        Assert.Equal(Set("loop"), heard.ToHashSet());
        Assert.Equal("loop", store.Current?.VideoId);
        Assert.Equal(RepeatMode.Forever, store.RepeatMode);
    });

    /// <summary>Two taps: the loop with a 1. When the song ends it starts again once, repeat turns itself off for that extra
    /// play, and then the next song follows. Nothing wraps round after the last song.</summary>
    [Fact]
    public void TwoTapsOnRepeatPlayTheSongOnceMore() => loop.Run(() =>
    {
        var (store, storage) = MakeStoreKeepingStorage();
        store.IsAutoplayEnabled = false;
        var heard = new List<string>();
        store.OnListen = it => heard.Add($"{it.VideoId} repeat={store.RepeatMode}");
        store.Play([Song("once", 0.6), Song("after", 0.6)]);
        store.CycleRepeatMode();
        store.CycleRepeatMode();
        Assert.Equal("one", storage.GetString("player.repeatMode"));
        Assert.True(loop.Eventually(() => heard.Count >= 3, 8));
        loop.Advance(1500);
        Assert.Equal(["once repeat=Once", "once repeat=Off", "after repeat=Off"], heard);
        Assert.Equal("after", store.Current?.VideoId);
        Assert.Equal(RepeatMode.Off, store.RepeatMode);
        Assert.Equal("off", storage.GetString("player.repeatMode"));
    });

    /// <summary>Three taps: off again, and songs follow on as usual.</summary>
    [Fact]
    public void ThreeTapsTurnRepeatOff() => loop.Run(() =>
    {
        var (store, storage) = MakeStoreKeepingStorage();
        store.IsAutoplayEnabled = false;
        var heard = new List<string>();
        store.OnListen = it => heard.Add(it.VideoId);
        for (var tap = 0; tap < 3; tap++) store.CycleRepeatMode();
        Assert.Equal(RepeatMode.Off, store.RepeatMode);
        Assert.Equal("off", storage.GetString("player.repeatMode"));
        store.Play([Song("a", 0.5), Song("b", 0.5)]);
        Assert.True(loop.Eventually(() => heard.SequenceEqual(["a", "b"]), 6));
    });

    /// <summary>No mode repeats the whole list: at its last song there is no next one, and Next does not go back to the first.</summary>
    [Fact]
    public void NothingWrapsToTheFirstSong() => loop.Run(() =>
    {
        foreach (var mode in Enum.GetValues<RepeatMode>())
        {
            var (store, _) = MakeStoreKeepingStorage();
            store.IsAutoplayEnabled = false;
            store.SetRepeatMode(mode);
            store.Play(FakeMusicApi.Songs(3), startAt: 2);
            Assert.False(store.HasNext);
            store.Next();
            loop.RunPending();
            Assert.Equal("v2", store.Current?.VideoId);
        }
    });

    /// <summary>A phone that saved the plain loop icon ("all") keeps it, now meaning this song forever; one that saved the loop
    /// with a 1 ("one") keeps that, now meaning once more.</summary>
    [Fact]
    public void TheSavedSettingKeepsItsIcon() => loop.Run(() =>
    {
        var storage = new InMemoryKeyValueStore();
        storage.Set("player.repeatMode", "all");
        var forever = MakeStore(storage: storage).Store;
        var heard = new List<string>();
        forever.OnListen = it => heard.Add(it.VideoId);
        forever.Play([Song("loop", 0.5), Song("after", 0.5)]);
        Assert.True(loop.Eventually(() => heard.Count >= 3, 8));
        Assert.Equal(["loop"], heard.Distinct());
        forever.Stop();

        storage.Set("player.repeatMode", "one");
        var once = MakeStore(storage: storage).Store;
        once.IsAutoplayEnabled = false;
        var heardOnce = new List<string>();
        once.OnListen = it => heardOnce.Add(it.VideoId);
        once.Play([Song("once", 0.5), Song("after", 0.5)]);
        Assert.True(loop.Eventually(() => heardOnce.Count >= 3, 8));
        Assert.Equal(["once", "once", "after"], heardOnce);
    });

    // Shuffle: the listener's setting. Up next from the service keeps the service's order (AGENTS.Md, rule 8).

    /// <summary>Starting another list (a tap on one of its songs) keeps shuffle on. The chosen song plays first, every other song
    /// of the list follows in random order, and shuffle off puts the list's order back.</summary>
    [Fact]
    public void ShuffleStaysOnWhenAnotherListStarts() => loop.Run(() =>
    {
        var (store, _) = MakeStore();
        store.Play(FakeMusicApi.Songs(5), startAt: 0);
        store.ToggleShuffle();
        var list = Numbered(30, "w", 100);
        store.Play(list, startAt: 4, source: new QueueSource(QueueSourceKind.Playlist, "Playlist", "W"));
        var inOrder = list.Select(it => it.VideoId).Where(it => it != "w4").ToList();
        Assert.True(store.IsShuffled);
        Assert.Equal("w4", store.Current?.VideoId);
        Assert.Equal(inOrder.ToHashSet(), Ids(store.UpNext).ToHashSet());
        Assert.NotEqual(inOrder, Ids(store.UpNext));
        store.ToggleShuffle();
        Assert.False(store.IsShuffled);
        Assert.Equal("w4", store.Current?.VideoId);
        Assert.Equal(inOrder, Ids(store.UpNext));
    });

    /// <summary>Shuffle switched on before a tapped song's radio arrives: the radio still comes in the order the service gave.</summary>
    [Fact]
    public void ARadioArrivingAfterShuffleIsOnKeepsTheServicesOrder() => loop.Run(() =>
    {
        var api = new StubApi { RadioLength = 30 };
        var (store, _) = MakeStore(api);
        store.Play(Song("abc", 200));
        store.ToggleShuffle();
        Assert.True(loop.Eventually(() => store.Queue.Count == 31));
        var radio = Named(1, 30, "abc-r");
        Assert.True(store.IsShuffled);
        Assert.Equal("abc", store.Current?.VideoId);
        Assert.Equal(radio, Ids(store.UpNext));
        store.ToggleShuffle();
        Assert.Equal(radio, Ids(store.UpNext));
    });

    /// <summary>More of a radio, fetched while shuffled, joins in the order the service gave, and stays so when shuffle goes off.</summary>
    [Fact]
    public void MoreOfARadioWhileShuffledKeepsTheServicesOrder() => loop.Run(() =>
    {
        var api = new StubApi { MoreLength = 30 };
        var (store, _) = MakeStore(api);
        store.Play(Song("abc", 200));
        Assert.True(loop.Eventually(() => store.Queue.Count == 6));
        store.ToggleShuffle();
        // Near the end of the queue, more of the radio is asked for.
        store.Jump(store.Queue[4].Id);
        Assert.True(loop.Eventually(() => store.Queue.Count == 36));
        var more = Named(1, 30, "more-abc-");
        Assert.Equal(more, store.Queue.TakeLast(30).Select(it => it.Song.VideoId));
        store.ToggleShuffle();
        Assert.Equal(more, store.Queue.TakeLast(30).Select(it => it.Song.VideoId));
    });

    /// <summary>The autoplay radio after a list ends, with shuffle on, joins in the order the service gave.</summary>
    [Fact]
    public void TheAutoplayRadioAfterAListKeepsTheServicesOrderWhileShuffled() => loop.Run(() =>
    {
        var api = new StubApi { RadioLength = 30 };
        var (store, _) = MakeStore(api);
        store.Play([Song("only", 0.2)], startAt: 0, source: new QueueSource(QueueSourceKind.Album, "Album", "A"), shuffled: true);
        Assert.True(store.IsShuffled);
        Assert.True(loop.Eventually(() => store.Queue.Count == 31));
        Assert.Equal(["only", .. Named(1, 30, "only-r")], Ids(store.Queue));
    });

    /// <summary>A song added by hand keeps its place when shuffle goes off, ahead of songs that arrived later.</summary>
    [Fact]
    public void SongsAddedByHandKeepTheirPlaceWhenShuffleGoesOff() => loop.Run(() =>
    {
        var (store, _) = MakeStore();
        store.Play(Song("abc", 200));
        Assert.True(loop.Eventually(() => store.Queue.Count == 6));
        store.ToggleShuffle();
        store.PlayNext([Song("X", 100)]);
        store.ToggleShuffle();
        Assert.Equal("X", store.UpNext.First().Song.VideoId);
    });

    [Fact]
    public void ASongAddedToTheQueueStaysBeforeLaterArrivals() => loop.Run(() =>
    {
        var (store, _) = MakeStore();
        store.Play(Song("abc", 200));
        Assert.True(loop.Eventually(() => store.Queue.Count == 6));
        store.ToggleShuffle();
        store.AddToQueue([Song("Y", 100)]);
        store.Jump(store.Queue[4].Id);
        Assert.True(loop.Eventually(() => store.Queue.Count == 10));
        store.ToggleShuffle();
        Assert.Equal(["Y", "more-abc-1", "more-abc-2", "more-abc-3"], store.Queue.TakeLast(4).Select(it => it.Song.VideoId));
    });

    /// <summary>The artist's Shuffle button plays an endpoint with shuffle on.</summary>
    [Fact]
    public void PlayingAnEndpointShuffledTurnsShuffleOn() => loop.Run(() =>
    {
        var (store, _) = MakeStore();
        store.Play(new WatchEndpoint("abc"), shuffled: true);
        Assert.True(loop.Eventually(() => store.Queue.Count == 6));
        Assert.True(store.IsShuffled);
    });

    /// <summary>A queue the service returns for an endpoint plays in the service's order with shuffle on, and stays so.</summary>
    [Fact]
    public void AnEndpointQueueKeepsTheServicesOrderWhileShuffleIsOn() => loop.Run(() =>
    {
        var api = new StubApi { RadioLength = 30 };
        var (store, _) = MakeStore(api);
        store.ToggleShuffle();
        Assert.True(store.IsShuffled);
        store.Play(new WatchEndpoint("abc"));
        Assert.True(loop.Eventually(() => store.Queue.Count == 31));
        List<string> order = ["abc", .. Named(1, 30, "abc-r")];
        Assert.True(store.IsShuffled);
        Assert.Equal(order, Ids(store.Queue));
        store.ToggleShuffle();
        Assert.False(store.IsShuffled);
        Assert.Equal(order, Ids(store.Queue));
    });

    /// <summary>The artist's Shuffle button asks the service for its own shuffled mix: shuffle lights, the order is kept.</summary>
    [Fact]
    public void AnEndpointPlayedShuffledKeepsTheServicesOrder() => loop.Run(() =>
    {
        var api = new StubApi { RadioLength = 30 };
        var (store, _) = MakeStore(api);
        store.Play(new WatchEndpoint("abc"), shuffled: true);
        Assert.True(loop.Eventually(() => store.Queue.Count == 31));
        List<string> order = ["abc", .. Named(1, 30, "abc-r")];
        Assert.True(store.IsShuffled);
        Assert.Equal(order, Ids(store.Queue));
        store.ToggleShuffle();
        Assert.Equal(order, Ids(store.Queue));
    });

    /// <summary>A list's own Shuffle button: the player shows shuffle on, and shuffle off puts the list's order back. Its Play
    /// button plays the list in order, with shuffle off.</summary>
    [Fact]
    public void AListsShuffleButtonTurnsShuffleOn() => loop.Run(() =>
    {
        var (store, _) = MakeStore();
        var list = Numbered(30, "w", 100);
        var source = new QueueSource(QueueSourceKind.Album, "Album", "W");
        // What the album, playlist, "My Top 100" and downloads screens do for their Shuffle button.
        store.Play(list, startAt: Random.Shared.Next(list.Count), source: source, shuffled: true);
        Assert.True(store.IsShuffled);
        var first = store.Current!.VideoId;
        var others = list.Select(it => it.VideoId).Where(it => it != first).ToList();
        Assert.Equal(others.ToHashSet(), Ids(store.UpNext).ToHashSet());
        store.ToggleShuffle();
        Assert.Equal(first, store.Current?.VideoId);
        Assert.Equal(others, Ids(store.UpNext));

        store.ToggleShuffle();
        store.Play(list, startAt: 0, source: source, shuffled: false);
        Assert.False(store.IsShuffled);
        Assert.Equal(list.Skip(1).Select(it => it.VideoId), Ids(store.UpNext));
    });

    /// <summary>Like repeat, shuffle is still on after the app is opened again.</summary>
    [Fact]
    public void ShuffleIsRememberedLikeRepeat() => loop.Run(() =>
    {
        var (store, storage) = MakeStoreKeepingStorage();
        store.Play(FakeMusicApi.Songs(5), startAt: 0);
        store.ToggleShuffle();
        store.SetRepeatMode(RepeatMode.Forever);
        var reopened = MakeStore(storage: storage).Store;
        Assert.Equal(RepeatMode.Forever, reopened.RepeatMode);
        Assert.True(reopened.IsShuffled);
    });

    [Fact]
    public void AnUnplayableSongInTheQueueIsPassedOver() => loop.Run(() =>
    {
        var (store, engine) = MakeStore();
        engine.Unplayable = Set("v1");
        var songs = Numbered(3, "v", 0.2);
        store.Play(songs, startAt: 0);
        // v0 plays to its end, v1 fails and is passed over, v2 plays.
        Assert.True(loop.Eventually(() => store.Current?.VideoId == "v2" && store.Status is PlaybackStatus.Playing, 5));
    });

    [Fact]
    public void AnUnplayableSongTheListenerPickedShowsItsFailure() => loop.Run(() =>
    {
        var (store, engine) = MakeStore();
        engine.Unplayable = Set("v1");
        store.Play(FakeMusicApi.Songs(3), startAt: 1);
        Assert.True(loop.Eventually(() => store.Status is PlaybackStatus.Failed));
        loop.Advance(1500);
        Assert.Equal("v1", store.Current?.VideoId);
        Assert.True(store.Status is PlaybackStatus.Failed);
        // Trying again once it can be played works.
        engine.Unplayable = Set<string>();
        store.Retry();
        Assert.True(loop.Eventually(() => store.Status is PlaybackStatus.Playing));
    });

    [Fact]
    public void ARunOfUnplayableSongsStopsThePassingOver() => loop.Run(() =>
    {
        var (store, engine) = MakeStore();
        engine.Unplayable = Set("v1", "v2", "v3", "v4", "v5");
        store.Play(FakeMusicApi.Songs(8), startAt: 0);
        store.Next();
        // Passed over v1 and v2; on the third failure in a row it stays put (most likely the network is down).
        Assert.True(loop.Eventually(() => store.Current?.VideoId == "v3" && store.Status is PlaybackStatus.Failed, 6));
        loop.Advance(1600);
        Assert.Equal("v3", store.Current?.VideoId);
    });

    [Fact]
    public void SleepTimerAtEndOfSongPauses() => loop.Run(() =>
    {
        var (store, _) = MakeStore();
        var songs = Numbered(2, "s", 0.25);
        store.Play(songs, startAt: 0);
        store.SetSleepTimer(new SleepTimer.EndOfSong());
        Assert.True(loop.Eventually(() => store.Status is PlaybackStatus.Paused && store.SleepTimer == null));
        Assert.Null(store.SleepTimer);
    });

    // Tests of my own: parts of the Swift store that its own tests do not reach.

    [Fact]
    public void AnUnplayableSongThatTheQueueMovesOnToIsPassedOverAfterAPause() => loop.Run(() =>
    {
        var (store, engine) = MakeStore();
        engine.Unplayable = Set("v1");
        store.Play(FakeMusicApi.Songs(3), startAt: 0);
        Assert.True(loop.Eventually(() => store.Status is PlaybackStatus.Playing));
        store.Next();
        Assert.True(loop.Eventually(() => store.Status is PlaybackStatus.Failed));
        Assert.Equal("v1", store.Current?.VideoId);
        // The failure is on show for a moment (1.2 seconds) before the queue moves on.
        loop.Advance(1000);
        Assert.Equal("v1", store.Current?.VideoId);
        Assert.True(loop.Eventually(() => store.Current?.VideoId == "v2" && store.Status is PlaybackStatus.Playing));
    });

    [Fact]
    public void TheSleepTimerAtAMomentPausesThen() => loop.Run(() =>
    {
        var (store, _) = MakeStore();
        store.Play(FakeMusicApi.Songs(3), startAt: 0);
        Assert.True(loop.Eventually(() => store.Status is PlaybackStatus.Playing));
        store.SetSleepTimer(new SleepTimer.At(loop.Now + 30_000));
        loop.Advance(29_000);
        Assert.IsType<PlaybackStatus.Playing>(store.Status);
        loop.Advance(1_100);
        Assert.IsType<PlaybackStatus.Paused>(store.Status);
        Assert.Null(store.SleepTimer);
        // A timer that was cancelled does not fire.
        store.Resume();
        store.SetSleepTimer(new SleepTimer.At(loop.Now + 5_000));
        store.SetSleepTimer(null);
        loop.Advance(10_000);
        Assert.IsType<PlaybackStatus.Playing>(store.Status);
    });

    [Fact]
    public void TheClockFollowsTheEngineAndPlayAtTheEndStartsAgain() => loop.Run(() =>
    {
        var (store, _) = MakeStore();
        store.Play([new Song("a", "A", Duration: 10)], startAt: 0);
        Assert.True(loop.Eventually(() => store.Status is PlaybackStatus.Playing));
        loop.Advance(4_000);
        Assert.InRange(store.Clock.Position, 3.5, 4.5);
        Assert.Equal(10, store.Clock.Duration);
        Assert.InRange(store.Clock.Progress, 0.3, 0.5);
        store.Pause();
        store.Seek(10);
        Assert.Equal(0, store.Clock.Remaining);
        store.Resume();
        Assert.True(store.Clock.Position < 1);
    });

    [Fact]
    public void RepeatModeAndAutoplayAreRemembered() => loop.Run(() =>
    {
        var (first, storage) = MakeStoreKeepingStorage();
        first.CycleRepeatMode();
        Assert.Equal(RepeatMode.Forever, first.RepeatMode);
        first.CycleRepeatMode();
        first.IsAutoplayEnabled = false;
        var second = MakeStore(storage: storage).Store;
        Assert.Equal(RepeatMode.Once, second.RepeatMode);
        Assert.False(second.IsAutoplayEnabled);
        second.CycleRepeatMode();
        Assert.Equal(RepeatMode.Off, second.RepeatMode);
    });

    [Fact]
    public void ARefusedRatingIsPutBack() => loop.Run(() =>
    {
        var store = MakeStore(new RefusingApi()).Store;
        store.Play(FakeMusicApi.Songs(2), startAt: 0);
        store.SetLike(LikeStatus.Like);
        Assert.Equal(LikeStatus.Like, store.LikeStatus);
        loop.RunPending();
        Assert.Equal(LikeStatus.Indifferent, store.LikeStatus);
    });

    [Fact]
    public void PlayingAnEndpointReplacesTheQueueAndAFailureOnAnEmptyQueueIsShown() => loop.Run(() =>
    {
        var (store, _) = MakeStore();
        store.Play(new WatchEndpoint("e"), source: new QueueSource(QueueSourceKind.Other, "Radio", "E"));
        Assert.True(store.IsLoadingQueue);
        Assert.True(loop.Eventually(() => store.Status is PlaybackStatus.Playing));
        Assert.Equal("e", store.Current?.VideoId);
        Assert.Equal(6, store.Queue.Count);
        Assert.False(store.IsLoadingQueue);

        var empty = MakeStore(new RefusingApi()).Store;
        empty.Play(new WatchEndpoint("e"));
        loop.RunPending();
        Assert.Equal(new PlaybackStatus.Failed("Couldn't load this. Check your connection."), empty.Status);
        Assert.False(empty.IsLoadingQueue);
    });

    [Fact]
    public void ASeededShuffleIsRepeatable() => loop.Run(() =>
    {
        string[] Shuffled(int seed)
        {
            var store = MakeStore(random: new Random(seed)).Store;
            store.Play(FakeMusicApi.Songs(20), startAt: 0);
            store.ToggleShuffle();
            return Ids(store.Queue);
        }
        Assert.Equal(Shuffled(7), Shuffled(7));
        Assert.NotEqual(Shuffled(7), Shuffled(8));
    });

    // Tests the Swift store has and the Kotlin one has not.

    /// <summary>One lost request for more does not end the radio: the next one asks again with the same token.</summary>
    [Fact]
    public void AFailedRequestForMoreDoesNotEndTheRadio() => loop.Run(() =>
    {
        var (store, _) = MakeStore(new StubApi { ContinuationFailures = 1 });
        store.IsAutoplayEnabled = false;
        store.Play(Song("x", 200));
        Assert.True(loop.Eventually(() => store.Queue.Count == 6));
        for (var step = 0; step < 5; step++)
        {
            store.Next();
            loop.Advance(30);
        }
        Assert.Equal("x-r5", store.Current?.VideoId);
        Assert.True(store.HasNext);
        store.Next();
        Assert.True(loop.Eventually(() => Ids(store.Queue).Contains("more-x-1")));
    });

    /// <summary>A request for more that hangs belongs to the queue that asked; the next queue's radio does not wait for it.</summary>
    [Fact]
    public void AHangingRequestForMoreDoesNotStopTheNextQueuesAutoplay() => loop.Run(() =>
    {
        var (store, _) = MakeStore(new StubApi { ContinuationDelay = TimeSpan.FromSeconds(10), Time = loop });
        store.Play(Song("abc", 200));
        Assert.True(loop.Eventually(() => store.Queue.Count == 6));
        store.Jump(store.Queue[3].Id);
        store.Play([Song("only", 0.2)], startAt: 0, source: new QueueSource(QueueSourceKind.Album, "Album", "A"));
        Assert.True(loop.Eventually(() => store.Current?.VideoId == "only-r1"));
    });

    [Fact]
    public void VolumeStaysBetweenSilentAndFull() => loop.Run(() =>
    {
        var (store, storage) = MakeStoreKeepingStorage();
        Assert.Equal(1, store.Volume);
        store.Volume = 1.5;
        Assert.Equal(1, store.Volume);
        store.Volume = -0.2;
        Assert.Equal(0, store.Volume);
        Assert.Equal(0, MakeStore(storage: storage).Store.Volume);
        store.Volume = double.NaN;
        Assert.Equal(1, store.Volume);
    });

    [Fact]
    public void UnmutingReturnsToTheLastAudibleLevel() => loop.Run(() =>
    {
        var (store, _) = MakeStore();
        store.Volume = 0.8;
        store.ToggleMute();
        Assert.Equal(0, store.Volume);
        store.ToggleMute();
        Assert.Equal(0.8, store.Volume);
        store.Volume = 0.1;
        store.Volume = 0;
        store.ToggleMute();
        Assert.Equal(0.1, store.Volume);
    });

    [Fact]
    public void VolumeSurvivesARestartAndReachesTheEngine() => loop.Run(() =>
    {
        var (first, storage) = MakeStoreKeepingStorage();
        first.Volume = 0.4;
        var engine = new ManualEngine();
        var store = new PlayerStore(new StubApi(), engine, storage, loop);
        Assert.Equal(0.4, store.Volume);
        Assert.Equal([0.4], engine.Volumes);
        store.Volume = 0.25;
        store.Volume = 2;
        Assert.Equal([0.4, 0.25, 1], engine.Volumes);
    });

    // The Windows store's own.

    [Fact]
    public void TheClockTicksOnlyWhilePlayingAndSlowlyWhenNobodyShowsIt() => loop.Run(() =>
    {
        var (store, _) = MakeStore();
        store.Play(FakeMusicApi.Songs(1));
        Assert.True(loop.Eventually(() => store.Status is PlaybackStatus.Playing));
        loop.Advance(1_000);
        var ticks = 0;
        Action<ClockState> count = _ => ticks++;
        store.Clock.State.Changed += count;
        loop.Advance(2_000);
        ticks = 0;
        loop.Advance(5_000);
        Assert.InRange(ticks, 40, 52);

        store.Pause();
        loop.RunPending();
        ticks = 0;
        var timers = loop.TimersStarted;
        loop.Advance(60_000);
        Assert.Equal(0, ticks);
        Assert.Equal(timers, loop.TimersStarted);

        // An engine that starts no timers of its own shows what the store alone does.
        var unseen = new PlayerStore(new StubApi(), new ManualEngine(), new InMemoryKeyValueStore(), loop);
        unseen.Play(FakeMusicApi.Songs(1));
        loop.Advance(1_000);
        timers = loop.TimersStarted;
        loop.Advance(10_000);
        Assert.InRange(loop.TimersStarted - timers, 1, 12);
    });

    /// <summary>A list chosen while an endpoint is still loading takes over, and the late answer changes nothing.</summary>
    [Fact]
    public void AListChosenWhileAnotherLoadsTakesOver() => loop.Run(() =>
    {
        var (store, _) = MakeStore(new StubApi { QueueDelay = TimeSpan.FromSeconds(1), Time = loop });
        store.Play(new WatchEndpoint("e"));
        Assert.True(store.IsLoadingQueue);
        store.Play(FakeMusicApi.Songs(3), source: new QueueSource(QueueSourceKind.Album, "Album", "A"));
        Assert.False(store.IsLoadingQueue);
        loop.Advance(2_000);
        Assert.Equal(["v0", "v1", "v2"], Ids(store.Queue));
    });

    [Fact]
    public void TenThousandSongsStayQuick() => loop.Run(() =>
    {
        var (store, _) = MakeStore();
        store.IsAutoplayEnabled = false;
        var songs = FakeMusicApi.Songs(10_000);
        // The best of three: what the store needs, not what else this machine is doing.
        void Quick(string what, Action action, double limit = 50)
        {
            var best = Enumerable.Range(0, 3).Min(_ =>
            {
                var watch = System.Diagnostics.Stopwatch.StartNew();
                action();
                return watch.Elapsed.TotalMilliseconds;
            });
            Assert.True(best < limit, $"{what} took {best} ms");
        }
        Quick("play", () => store.Play(songs, startAt: 5_000));
        Quick("next", store.Next);
        Quick("previous", store.Previous);
        Quick("shuffle", store.ToggleShuffle);
        Quick("shuffled next", store.Next);
        Quick("remove one", () => store.RemoveFromQueue(Set(store.Queue[9_000].Id)));
        Quick("move", () => store.MoveQueue([9_000], toOffset: 2));
        Quick("add", () => store.AddToQueue([Song("z", 100)]));
        Quick("jump", () => store.Jump(store.Queue[8_000].Id));
        Quick("a hundred times next", () => { for (var i = 0; i < 100; i++) store.Next(); }, limit: 500);
        Quick("remove nearly all", () => store.RemoveFromQueue(store.Queue.Skip(1).Take(3_000).Select(it => it.Id).ToHashSet()));
        Assert.Equal(10_000 + 3 - 3 - 9_000, store.Queue.Count);
    });
}

/// <summary>When a play counts as heard.</summary>
public class ListenCountingTests : PlayerTests
{
    /// <summary><c>Heard</c> lets the store's thread take its next turn first, which is when a play is reported.</summary>
    private (PlayerStore Store, ManualEngine Engine, Func<IReadOnlyList<string>> Heard) MakeManual()
    {
        var engine = new ManualEngine();
        var store = new PlayerStore(new StubApi(), engine, new InMemoryKeyValueStore(), loop);
        var heard = new List<string>();
        store.OnListen = it => heard.Add(it.VideoId);
        return (store, engine, () =>
        {
            loop.RunPending();
            return [.. heard];
        });
    }

    [Fact]
    public void ASongCountsAfterThirtySecondsOfPlaying() => loop.Run(() =>
    {
        var (store, engine, heard) = MakeManual();
        store.Play([Song("long", 200)]);
        engine.Advance(29);
        Assert.True(heard().Count == 0);
        engine.Advance(1.5);
        Assert.Equal(["long"], heard());
        engine.Advance(100);
        Assert.Equal(["long"], heard());
    });

    [Fact]
    public void SeekingForwardIsNotHearing() => loop.Run(() =>
    {
        var (store, engine, heard) = MakeManual();
        store.Play([Song("long", 200)]);
        engine.Advance(10);
        store.Seek(120);
        engine.Advance(10);
        // A jump the player did not make through the store is not hearing either.
        engine.Position += 40;
        engine.Advance(5);
        Assert.True(heard().Count == 0);
        engine.Advance(6);
        Assert.Equal(["long"], heard());
    });

    [Fact]
    public void HalfOfAShortSongCounts() => loop.Run(() =>
    {
        var (store, engine) = MakeStore();
        engine.LoadDelay = TimeSpan.FromMilliseconds(1);
        var heard = new List<string>();
        store.OnListen = it => heard.Add(it.VideoId);
        store.Play([Song("short", 1.2)]);
        loop.Advance(300);
        Assert.True(heard.Count == 0);
        Assert.True(loop.Eventually(() => heard.SequenceEqual(["short"])));
    });

    /// <summary>A pause longer than the song needs: nothing counts during it or on resuming, only once enough more has played.</summary>
    [Fact]
    public void TimePausedDoesNotCount() => loop.Run(() =>
    {
        var (store, engine, heard) = MakeManual();
        store.Play([Song("short", 2)]);
        engine.Advance(0.5);
        store.Pause();
        loop.Advance(1500);
        Assert.True(heard().Count == 0);
        store.Resume();
        Assert.True(heard().Count == 0);
        engine.Advance(0.5);
        Assert.Equal(["short"], heard());
    });

    /// <summary>The engine moves on to the prepared song by itself, with no gap: that song is a new play too.</summary>
    [Fact]
    public void TheSongAfterAGaplessHandOverIsCounted() => loop.Run(() =>
    {
        var (store, engine, heard) = MakeManual();
        store.Play([Song("a", 200), Song("b", 200)]);
        engine.Advance(31);
        engine.Position = 0.0;
        store.EngineDidAdvanceToPreparedSong(engine);
        Assert.Equal("b", store.Current?.VideoId);
        engine.Advance(31);
        Assert.Equal(["a", "b"], heard());
    });

    /// <summary>"This song once more": the song after the extra play is prepared during it, so it joins on without a gap and is
    /// not loaded afresh.</summary>
    [Fact]
    public void TheSongAfterTheExtraPlayOfRepeatOnceIsThePreparedOne() => loop.Run(() =>
    {
        var (store, engine, _) = MakeManual();
        store.Play([Song("a", 200), Song("b", 200)]);
        store.CycleRepeatMode();
        store.CycleRepeatMode();
        Assert.Equal(RepeatMode.Once, store.RepeatMode);
        engine.Calls.Clear();
        store.EngineDidFinishSong(engine);
        Assert.Equal(RepeatMode.Off, store.RepeatMode);
        Assert.Equal("prepare b", engine.Calls.Last());
        Assert.Contains("load a", engine.Calls);
        engine.Position = 0.0;
        store.EngineDidAdvanceToPreparedSong(engine);
        Assert.Equal("b", store.Current?.VideoId);
        Assert.DoesNotContain("load b", engine.Calls);
    });

    /// <summary>A song that ended with nothing after it, played again from its end, is a second play.</summary>
    [Fact]
    public void PlayingAFinishedSongAgainCountsAgain() => loop.Run(() =>
    {
        var (store, engine, heard) = MakeManual();
        store.IsAutoplayEnabled = false;
        store.Play([Song("a", 40)]);
        engine.Advance(40);
        store.EngineDidFinishSong(engine);
        Assert.True(store.Status is PlaybackStatus.Paused && heard().SequenceEqual(["a"]));
        store.Resume();
        engine.Advance(31);
        Assert.Equal(["a", "a"], heard());
    });

    /// <summary>Trying a song again after a failure is the same play: counted once, before or after the failure.</summary>
    [Fact]
    public void ARetryNeverCountsAPlayTwice() => loop.Run(() =>
    {
        var (store, engine, heard) = MakeManual();
        store.Play([Song("a", 200)]);
        engine.Advance(31);
        store.EngineDidChange(engine, new EngineState.Failed("lost"));
        store.Retry();
        engine.Advance(60);
        Assert.Equal(["a"], heard());

        var other = MakeManual();
        other.Store.Play([Song("b", 200)]);
        other.Engine.Advance(10);
        other.Store.EngineDidChange(other.Engine, new EngineState.Failed("lost"));
        other.Store.Retry();
        other.Engine.Advance(31);
        Assert.Equal(["b"], other.Heard());
    });

    [Fact]
    public void ASongOnRepeatCountsEachTimeRound() => loop.Run(() =>
    {
        var (store, _) = MakeStore();
        var heard = new List<string>();
        store.OnListen = it => heard.Add(it.VideoId);
        store.SetRepeatMode(RepeatMode.Forever);
        store.Play([Song("loop", 0.8)]);
        Assert.True(loop.Eventually(() => heard.Count >= 3, 6));
        Assert.Equal(Set("loop"), heard.ToHashSet());
    });
}
