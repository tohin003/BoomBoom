using BoomBoom.Core;
using Xunit;

namespace BoomBoom.Logic.Tests;

public sealed class ListeningStoreTests : IDisposable
{
    private const long Start = 1_800_000_000_000;

    private readonly TestLoop loop = new();
    private readonly string folder = Directory.CreateTempSubdirectory("boom-listening-").FullName;
    private string Counts => Path.Combine(folder, "l.json");

    public void Dispose() => Directory.Delete(folder, recursive: true);

    private static Song Song(string id, string? title = null, SongKind kind = SongKind.Song, bool available = true) =>
        new(id, title ?? $"Song {id}", Kind: kind, IsAvailable: available);

    /// <summary>Seconds after <see cref="Start"/>.</summary>
    private static long At(int seconds) => Start + seconds * 1000L;

    /// <summary>
    /// Downloads with nothing behind them: songs "arrive" at once, so what is kept is the items. Keeping the top list is
    /// switched on, as the listener would, unless <paramref name="keepsTop"/> is false.
    /// </summary>
    private (ListeningStore, DownloadStore) MakeStores(IKeyValueStore? storage = null, string? file = null, bool keepsTop = true)
    {
        storage ??= new InMemoryKeyValueStore();
        var downloads = new DownloadStore(null, storage, time: loop);
        var store = new ListeningStore(downloads, storage, file, loop);
        store.KeepsTopDownloaded = keepsTop;
        return (store, downloads);
    }

    private static string[] Kept(DownloadStore downloads) => [.. downloads.Items.Select(it => it.Id).Order()];

    private static string[] TopSongs(DownloadStore downloads, string collection = ListeningStore.TopCollectionId) =>
        [.. downloads.SongsOf(collection).Select(it => it.Id)];

    private static string[] Ids(IEnumerable<Listen> listens) => [.. listens.Select(it => it.Id)];

    [Fact]
    public void RankingIsMostPlayedThenMostRecent()
    {
        Listen[] listens =
        [
            new(Song("a"), 2, Start), new(Song("b"), 5, Start), new(Song("c"), 2, At(60)), new(Song("d", available: false), 9, Start),
        ];
        Assert.Equal(["b", "c", "a"], Ids(ListeningStore.Ranked(listens, new HashSet<string>(), new HashSet<string>())));
    }

    [Fact]
    public void TheTopListHoldsAtMostAHundred()
    {
        Listen[] listens = [.. Enumerable.Range(0, 150).Select(i => new Listen(Song($"s{i}"), i, Start))];
        var top = ListeningStore.Ranked(listens, new HashSet<string>(), new HashSet<string>());
        Assert.Equal(ListeningStore.TopLimit, top.Count);
        Assert.True(top[0].Id == "s149" && top[^1].Id == "s50");
    }

    [Fact]
    public void PlaysAreCountedAndTheTopIsKept() => loop.Run(() =>
    {
        var (store, downloads) = MakeStores();
        store.Record(Song("a"), Start);
        store.Record(Song("b"), At(1));
        store.Record(Song("a"), At(2));
        store.Record(Song("ep", kind: SongKind.Episode), At(3));
        Assert.Equal(["a", "b"], Ids(store.Listens));
        Assert.Equal([2, 1], store.Listens.Select(it => it.Plays));
        Assert.Equal(["a", "b"], Ids(store.Top));
        var kept = downloads.Collections.Single(it => it.Id == ListeningStore.TopCollectionId);
        Assert.Equal(["a", "b"], kept.SongIds);
        Assert.True(kept.Kind == CollectionKind.Playlist && kept.Title == "My Top 100");
        Assert.IsType<DownloadItem.Status.Downloaded>(downloads.StateOf("a"));
    });

    /// <summary>100 songs played once, then a new one played twice: the oldest of the once-played falls out.</summary>
    private static void PushOut(ListeningStore store)
    {
        for (var i = 0; i < 100; i++) store.Record(Song($"s{i}"), At(i));
        store.Record(Song("new"), At(200));
        store.Record(Song("new"), At(201));
    }

    [Fact]
    public void ASongPushedOutOfTheTopIsNoLongerKept() => loop.Run(() =>
    {
        var (store, downloads) = MakeStores();
        PushOut(store);
        Assert.True(store.Top.Count == 100 && store.Top[0].Id == "new");
        Assert.DoesNotContain("s0", Ids(store.Top));
        Assert.DoesNotContain("s0", Kept(downloads));
        Assert.Contains("s1", Kept(downloads));
        Assert.Equal(100, TopSongs(downloads).Length);
    });

    [Fact]
    public void ASongPushedOutStaysWhenKeptOnItsOwn() => loop.Run(() =>
    {
        var (store, downloads) = MakeStores();
        downloads.Download(Song("s0"));
        PushOut(store);
        Assert.DoesNotContain("s0", Ids(store.Top));
        Assert.Contains("s0", Kept(downloads));
    });

    [Fact]
    public void ASongPushedOutStaysWhenAnotherCollectionHoldsIt() => loop.Run(() =>
    {
        var (store, downloads) = MakeStores();
        downloads.Download([Song("s0"), Song("x")], new DownloadCollection("VLPL1", CollectionKind.Playlist, "Mine"));
        PushOut(store);
        Assert.Contains("s0", Kept(downloads));
        Assert.Equal(["s0", "x"], downloads.Collections.Single(it => it.Id == "VLPL1").SongIds);
    });

    /// <summary>There is no Bengali rule here: such a song ranks like any other.</summary>
    [Fact]
    public void ABengaliSongIsRankedLikeAnyOther() => loop.Run(() =>
    {
        var (store, downloads) = MakeStores();
        var bengali = Song("bn", "আমার সোনার বাংলা");
        for (var i = 0; i < 5; i++) store.Record(bengali, At(i));
        store.Record(Song("en", "Best BANGLA songs"), At(10));
        Assert.Equal(["bn", "en"], Ids(store.Top));
        Assert.Equal(["bn", "en"], TopSongs(downloads));
    });

    [Fact]
    public void ASongKeptOutLeavesTheTopAndTheDisk() => loop.Run(() =>
    {
        var (store, downloads) = MakeStores();
        store.Record(Song("a"), Start);
        store.Record(Song("b"), At(1));
        store.KeepOut("a");
        Assert.Equal(["b"], Ids(store.Top));
        Assert.Equal(["a"], store.KeptOut);
        Assert.DoesNotContain("a", Kept(downloads));
        // Still counted, still "recently played".
        Assert.Equal(["b", "a"], Ids(store.Listens));
        // Downloaded by the listener, it is let back in.
        downloads.Download(Song("a"));
        Assert.Equal(["b", "a"], Ids(store.Top));
    });

    [Fact]
    public void KeepingOutTheOnlyTopSongRemovesIt() => loop.Run(() =>
    {
        var (store, downloads) = MakeStores();
        store.Record(Song("a"), Start);
        Assert.Equal(["a"], Kept(downloads));
        store.KeepOut("a");
        Assert.Empty(Kept(downloads));
        Assert.Empty(TopSongs(downloads));
    });

    [Fact]
    public void WithKeepingOffARemovedDownloadStaysInTheTopList() => loop.Run(() =>
    {
        var (store, downloads) = MakeStores();
        store.KeepsTopDownloaded = false;
        downloads.Download(Song("a"));
        store.Record(Song("a"), Start);
        store.RemoveDownloads(["a"]);
        Assert.Empty(Kept(downloads));
        Assert.Empty(store.KeptOut);
        Assert.Equal(["a"], Ids(store.Top));
    });

    [Fact]
    public void RemovingATopSongsDownloadKeepsItOff() => loop.Run(() =>
    {
        var (store, downloads) = MakeStores();
        downloads.Download(Song("own"));
        store.Record(Song("a"), Start);
        store.Record(Song("own"), At(1));
        downloads.Download(Song("x"));
        store.RemoveDownloads(["a", "own", "x"]);
        Assert.Empty(Kept(downloads));
        // The next counted plays bring none of them back.
        store.Record(Song("a"), At(2));
        store.Record(Song("own"), At(3));
        store.Record(Song("b"), At(4));
        Assert.Equal(["b"], Kept(downloads));
        // Only songs the top list held are kept out of it.
        Assert.Equal(["a", "own"], store.KeptOut.Order());
        downloads.Download(Song("a"));
        Assert.Contains("a", Ids(store.Top));
    });

    [Fact]
    public void SeedingFillsOnlyAnEmptyStoreAndSkipsEpisodes() => loop.Run(() =>
    {
        var (store, downloads) = MakeStores();
        store.Seed([Song("x"), Song("ep", kind: SongKind.Episode), Song("y"), Song("x"), Song("z")], Start);
        Assert.Equal(["x", "y", "z"], Ids(store.Listens));
        Assert.All(store.Listens, it => Assert.Equal(1, it.Plays));
        Assert.Equal(["x", "y", "z"], Ids(store.Top));
        Assert.Equal(["x", "y", "z"], TopSongs(downloads));
        store.Seed([Song("w")], Start);
        Assert.Equal(["x", "y", "z"], Ids(store.Listens));

        var (counted, _) = MakeStores();
        counted.Record(Song("a"), Start);
        counted.Seed([Song("w")], Start);
        Assert.Equal(["a"], Ids(counted.Listens));
    });

    [Fact]
    public void TheStoreReadsBackWhatItWrote() => loop.Run(() =>
    {
        var (first, _) = MakeStores(file: Counts);
        first.Record(Song("a"), Start);
        first.Record(Song("a"), At(1));
        first.Record(Song("b"), At(2));
        first.KeepOut("b");

        var (second, downloads) = MakeStores(file: Counts);
        Assert.Equal(first.Listens, second.Listens);
        Assert.Equal(["b"], second.KeptOut);
        Assert.Equal(["a"], TopSongs(downloads));

        foreach (var damaged in new[] { "not json", "{}", "null", """{"part":null,"others":[]}""",
            """{"part":{"id":"boom.top100","owner":{},"listens":[null],"keptOut":[]},"others":[]}""" })
        {
            File.WriteAllText(Counts, damaged);
            var (third, _) = MakeStores(file: Counts);
            Assert.Empty(third.Listens);
            Assert.Empty(third.KeptOut);
            // Kept for whoever wants to look at it.
            Assert.Equal(damaged, File.ReadAllText(Counts + ".damaged"));
        }
    });

    private static readonly string[] LostKept = ["a", "d", "c", "b"];

    /// <summary>The top list keeps four songs, then the counts file becomes unreadable: the store that starts next.</summary>
    private (ListeningStore, DownloadStore) RestartedWithLostCounts()
    {
        var storage = new InMemoryKeyValueStore();
        var (first, downloads) = MakeStores(storage, Counts);
        first.Record(Song("a"), Start);
        foreach (var (id, i) in new[] { "a", "b", "c", "d" }.Select((id, i) => (id, i))) first.Record(Song(id), At(i + 1));
        Assert.Equal(LostKept, TopSongs(downloads));
        File.WriteAllText(Counts, "not json");
        return (new ListeningStore(downloads, storage, Counts, loop), downloads);
    }

    [Fact]
    public void LostCountsLeaveTheKeptSongs() => loop.Run(() =>
    {
        var (restarted, downloads) = RestartedWithLostCounts();
        // Counted again from what the top list keeps: falling from the first song, the last with 2 plays.
        Assert.Equal(LostKept, Ids(restarted.Listens));
        Assert.Equal([5, 4, 3, 2], restarted.Listens.Select(it => it.Plays));
        Assert.Equal(LostKept, TopSongs(downloads));
        Assert.Equal(LostKept.Order(), Kept(downloads));
    });

    [Fact]
    public void APlayAfterLostCountsRemovesNoKeptSong() => loop.Run(() =>
    {
        var (restarted, downloads) = RestartedWithLostCounts();
        restarted.Record(Song("new"), At(100));
        Assert.Equal(LostKept.Append("new").Order(), Kept(downloads));
        Assert.Equal(1, restarted.Listens.Single(it => it.Id == "new").Plays);
        Assert.Equal(LostKept.Append("new").Order(), TopSongs(downloads).Order());
    });

    [Fact]
    public void AFirstPlayAfterLostCountsOnAFullListRemovesNoKeptSong() => loop.Run(() =>
    {
        var storage = new InMemoryKeyValueStore();
        var (first, downloads) = MakeStores(storage, Counts);
        for (var i = 0; i < 100; i++) first.Record(Song($"s{i}"), At(i));
        var kept = TopSongs(downloads);
        Assert.Equal(100, kept.Length);
        File.WriteAllText(Counts, "not json");
        var restarted = new ListeningStore(downloads, storage, Counts, loop);
        restarted.Record(Song("new"), At(200));
        Assert.Equal(kept.Order(), Kept(downloads));
        Assert.Equal(1, restarted.Listens.Single(it => it.Id == "new").Plays);
        // The ordinary rule is back: a second play ties the last kept song's two plays and wins on recency.
        restarted.Record(Song("new"), At(201));
        Assert.Equal(kept[..^1].Append("new").Order(), Kept(downloads));
    });

    [Fact]
    public void TheFirstDaySeedAfterLostCountsRemovesNoKeptSong() => loop.Run(() =>
    {
        var (restarted, downloads) = RestartedWithLostCounts();
        restarted.Seed([Song("h1"), Song("h2"), Song("b")], At(100));
        Assert.Superset(LostKept.ToHashSet(), Kept(downloads).ToHashSet());
        Assert.Superset(LostKept.ToHashSet(), TopSongs(downloads).ToHashSet());
    });

    [Fact]
    public void TurningKeepingOffRemovesTheListAndLeavesSongsKeptOnTheirOwn() => loop.Run(() =>
    {
        var storage = new InMemoryKeyValueStore();
        var (store, downloads) = MakeStores(storage);
        downloads.Download(Song("b"));
        store.Record(Song("a"), Start);
        store.Record(Song("b"), At(1));
        store.KeepsTopDownloaded = false;
        Assert.DoesNotContain(downloads.Collections, it => it.Id == ListeningStore.TopCollectionId);
        Assert.Equal(["b"], Kept(downloads));
        Assert.False(new ListeningStore(downloads, storage, time: loop).KeepsTopDownloaded);
        store.KeepsTopDownloaded = true;
        Assert.Equal(["b", "a"], TopSongs(downloads));
    });

    [Fact]
    public void AFreshInstallKeepsNothingUntilTheListenerSwitchesItOn() => loop.Run(() =>
    {
        var storage = new InMemoryKeyValueStore();
        var downloads = new DownloadStore(null, storage, time: loop);
        var store = new ListeningStore(downloads, storage, time: loop);
        Assert.False(store.KeepsTopDownloaded);
        Assert.True(store.SharesTop);
        store.Seed([Song("x"), Song("y")], Start);
        store.Record(Song("a"), At(1));
        Assert.Equal(["a", "x", "y"], Ids(store.Top));
        Assert.Empty(downloads.Items);
        Assert.Empty(downloads.Collections);
        store.KeepsTopDownloaded = true;
        store.SharesTop = false;
        Assert.Equal(["a", "x", "y"], TopSongs(downloads));
        // The listener's choice wins over the default at the next start.
        var next = new ListeningStore(downloads, storage, time: loop);
        Assert.True(next.KeepsTopDownloaded);
        Assert.False(next.SharesTop);
    });

    [Fact]
    public void LostSettingsDoNotCostTheKeptList() => loop.Run(() =>
    {
        var index = Path.Combine(folder, "downloads.json");
        var file = Path.Combine(folder, "Listening.json");
        var storage = new InMemoryKeyValueStore();
        var before = new DownloadStore(null, storage, index, loop);
        var store = new ListeningStore(before, storage, file, loop) { KeepsTopDownloaded = true };
        store.Record(Song("a"), Start);
        store.Record(Song("b"), At(1));
        before.SaveNow();
        // Settings that could not be read are empty ones; the two other files are whole.
        var fresh = new InMemoryKeyValueStore();
        var downloads = new DownloadStore(null, fresh, index, loop);
        Assert.True(new ListeningStore(downloads, fresh, file, loop).KeepsTopDownloaded);
        Assert.Equal(["b", "a"], TopSongs(downloads));
    });

    [Fact]
    public void ADamagedFileIsToldInWordsAndAnAudioFileIsNot()
    {
        Assert.Null(DamagedFiles.Words([]));
        Assert.Null(DamagedFiles.Words(["abcdefghijk.audio"]));
        Assert.StartsWith("BoomBoom couldn't read your settings and the list of your downloads and", DamagedFiles.Words(["settings.json", "index.json"]));
    }

    [Fact]
    public void AFailedTopSongIsNotFetchedAgainByEveryPlay() => loop.Run(() =>
    {
        var storage = new InMemoryKeyValueStore();
        var index = Path.Combine(folder, "downloads.json");
        var backend = new FakeDownloads();
        var downloads = new DownloadStore(backend, storage, index, loop);
        var store = new ListeningStore(downloads, storage, time: loop) { KeepsTopDownloaded = true };
        store.Record(Song("a"), Start);
        store.Record(Song("b"), At(1));
        backend.Finish("b");
        backend.Fail("a");
        backend.Started.Clear();

        // Plays that change the list fetch only the song new to it; a play, a song kept out and a removed download.
        store.Record(Song("c"), At(2));
        store.Record(Song("b"), At(3));
        store.Record(Song("d"), At(4));
        store.KeepOut("d");
        store.Record(Song("e"), At(5));
        store.RemoveDownloads(["e"]);
        Assert.Equal(["c", "d", "e"], backend.Started);
        Assert.IsType<DownloadItem.Status.Failed>(downloads.StateOf("a"));
        Assert.Contains("a", TopSongs(downloads));

        // Asked for by the listener, it is tried again.
        downloads.RetryFailed();
        Assert.Equal("a", backend.Started[^1]);
        backend.Fail("a");
        // Switching keeping off and on tries it again.
        store.KeepsTopDownloaded = false;
        backend.Started.Clear();
        store.KeepsTopDownloaded = true;
        Assert.Contains("a", backend.Started);
        backend.Fail("a");
        downloads.SaveNow();

        // So does the next start of the app, once.
        var later = new FakeDownloads();
        var reopened = new DownloadStore(later, storage, index, loop);
        Assert.IsType<DownloadItem.Status.Failed>(reopened.StateOf("a"));
        var again = new ListeningStore(reopened, storage, time: loop);
        Assert.Contains("a", later.Started);
        later.Fail("a");
        later.Started.Clear();
        again.Record(Song("f"), At(6));
        Assert.Equal(["f"], later.Started);
    });

    [Fact]
    public void TheCountsStayBounded() => loop.Run(() =>
    {
        var (store, _) = MakeStores(keepsTop: false);
        store.Record(Song("loved"), Start);
        store.Record(Song("loved"), Start);
        for (var i = 0; i < 2000; i++) store.Record(Song($"o{i}"), At(i + 1));
        Assert.Equal(2000, store.Listens.Count);
        Assert.Contains("loved", Ids(store.Listens));
        Assert.DoesNotContain("o0", Ids(store.Listens));
        Assert.Equal("o1999", store.Listens[0].Id);
    });

    private static SessionAccount Profile(string id, string? handle, bool isActive) =>
        new(id, handle is null ? null : new Account(handle, handle), isActive);

    [Fact]
    public void EachAccountCountsAndKeepsItsOwnList() => loop.Run(() =>
    {
        var (store, downloads) = MakeStores(file: Counts);
        store.Record(Song("before"), Start);
        // The first account to sign in gets what was counted before.
        store.Follow([Profile("p1", "@one", true)]);
        Assert.Equal(["before"], Ids(store.Listens));
        store.Follow([Profile("p1", "@one", false), Profile("p2", "@two", true)]);
        Assert.Empty(store.Listens);
        store.Record(Song("second"), At(1));
        var second = store.State.Value.TopCollectionId;
        Assert.True(ListeningStore.IsTop(second) && second != ListeningStore.TopCollectionId);
        Assert.Equal(["second"], TopSongs(downloads, second));
        Assert.Equal(["before"], TopSongs(downloads));
        Assert.Equal("My Top 100 · @two", downloads.Collections.Single(it => it.Id == second).Title);

        // Signed out and in again with another browser profile, the account finds its counts.
        store.Follow([Profile("p2", "@two", true)]);
        store.Follow([Profile("p2", "@two", false), Profile("p3", null, true)]);
        store.Record(Song("late"), At(2));
        store.Follow([Profile("p2", "@two", false), Profile("p3", "@one", true)]);
        Assert.Equal(["late", "before"], Ids(store.Listens));
        Assert.Equal(ListeningStore.TopCollectionId, store.State.Value.TopCollectionId);

        // And after a restart each part is still its owner's.
        var (next, _) = MakeStores(file: Counts);
        next.Follow([Profile("p2", "@two", true)]);
        Assert.Equal(["second"], Ids(next.Listens));
    });
}
