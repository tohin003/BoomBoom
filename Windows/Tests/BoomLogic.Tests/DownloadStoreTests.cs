using BoomBoom.Core;
using BoomBoom.Logic;
using Xunit;
using Status = BoomBoom.Logic.DownloadItem.Status;

namespace BoomBoom.Logic.Tests;

/// <summary>Stands in for the engine: remembers what it was asked and lets a test say what happens to each song.</summary>
internal sealed class FakeDownloads : IDownloadBackend
{
    private bool isMeteredAllowed;
    private bool isMetered;

    public Action<DownloadEvent>? OnDownloadEvent { get; set; }
    public Action? OnDownloadHoldChange { get; set; }
    public bool IsMeteredAllowed
    {
        get => isMeteredAllowed;
        set { isMeteredAllowed = value; OnDownloadHoldChange?.Invoke(); }
    }
    public bool IsMetered
    {
        get => isMetered;
        set { isMetered = value; OnDownloadHoldChange?.Invoke(); }
    }
    public bool IsWaitingForUnmetered => IsMetered && !IsMeteredAllowed;
    public List<string> Started { get; } = [];
    public List<string> Removed { get; } = [];

    public void StartDownloads(IReadOnlyList<string> videoIds) => Started.AddRange(videoIds);
    public void RemoveDownloads(IReadOnlyList<string> videoIds) => Removed.AddRange(videoIds);

    public void Finish(string videoId, long bytes = 5_000_000) =>
        OnDownloadEvent?.Invoke(new DownloadEvent.Finished(videoId, bytes, "Opus 270 kbps"));

    public void Fail(string videoId) =>
        OnDownloadEvent?.Invoke(new DownloadEvent.Failed(videoId, "This song is not available."));
}

public sealed class DownloadStoreTests : IDisposable
{
    private readonly TestLoop loop = new();
    private readonly string folder = Directory.CreateTempSubdirectory("boom-downloads-").FullName;

    public void Dispose() => Directory.Delete(folder, recursive: true);

    private static Song Song(string id, bool available = true) => new(id, $"Song {id}", IsAvailable: available);

    private DownloadStore Store(FakeDownloads? backend, string? index = null) =>
        new(backend, new InMemoryKeyValueStore(), index, loop);

    private static DownloadCollection Playlist(string id, string title = "A playlist") => new(id, CollectionKind.Playlist, title);
    private static DownloadCollection Album(string id, string title = "An album") => new(id, CollectionKind.Album, title);
    private static IReadOnlyList<string>? SongIds(DownloadStore store, string id) =>
        store.Collections.FirstOrDefault(c => c.Id == id)?.SongIds;

    [Fact]
    public void ASongGoesFromWaitingToDownloaded() => loop.Run(() =>
    {
        var backend = new FakeDownloads();
        var store = Store(backend);
        Assert.Null(store.StateOf("a"));
        store.Download(Song("a"));
        Assert.Equal(new Status.Waiting(), store.StateOf("a"));
        Assert.Equal(["a"], backend.Started);
        Assert.Equal(1, store.PendingCount);
        Assert.Equal(0, store.TotalBytes);
        backend.OnDownloadEvent?.Invoke(new DownloadEvent.Progress("a", 0.5));
        Assert.Equal(new Status.Downloading(0.5), store.StateOf("a"));
        backend.Finish("a", bytes: 6_000_000);
        Assert.Equal(new Status.Downloaded(), store.StateOf("a"));
        Assert.Equal(6_000_000, store.TotalBytes);
        Assert.Equal(0, store.PendingCount);
        Assert.Equal("Opus 270 kbps", store.Items[0].Quality);
        // Asking again changes nothing and fetches nothing.
        store.Download(Song("a"));
        Assert.Equal(["a"], backend.Started);
        Assert.Single(store.Items);
    });

    [Fact]
    public void AnAlbumIsKeptAsAWholeAndRemovedAsAWhole() => loop.Run(() =>
    {
        var backend = new FakeDownloads();
        var store = Store(backend);
        store.Download(Song("solo"));
        var album = Album("MPREb_1") with { Subtitle = "Someone" };
        store.Download([Song("t1"), Song("gone", available: false), Song("t2"), Song("solo")], album);
        // The unplayable track is left out; the song already asked for is not fetched twice.
        Assert.Equal(["t1", "t2", "solo"], SongIds(store, "MPREb_1")!);
        Assert.Equal(["solo", "t1", "t2"], backend.Started);
        Assert.Equal(["t1", "t2", "solo"], store.Items.Select(i => i.Id));
        Assert.Equal(new CollectionProgress(0, 3), store.ProgressOf("MPREb_1"));
        backend.Finish("t1");
        backend.Finish("t2", bytes: 3_000_000);
        backend.Finish("solo");
        Assert.Equal(new CollectionProgress(3, 3), store.ProgressOf("MPREb_1"));
        Assert.Equal(13_000_000, store.BytesOf("MPREb_1"));
        // Removing the album takes its own songs and leaves the one the listener also downloaded by itself.
        store.RemoveCollection("MPREb_1");
        Assert.Empty(store.Collections);
        Assert.Equal(["t1", "t2"], backend.Removed.Order());
        Assert.Equal(["solo"], store.Items.Select(i => i.Id));
        Assert.Equal(5_000_000, store.TotalBytes);
    });

    [Fact]
    public void SongsAreRemovedOneOrManyAtATime() => loop.Run(() =>
    {
        var backend = new FakeDownloads();
        var store = Store(backend);
        store.Download([Song("a"), Song("b"), Song("c")], Playlist("VLPL1"));
        foreach (var id in new[] { "a", "b", "c" }) backend.Finish(id);
        store.Remove(["a"]);
        Assert.Equal(["b", "c"], SongIds(store, "VLPL1")!);
        Assert.Equal(["a"], backend.Removed);
        store.Remove(["b", "c"]);
        // A playlist with nothing left is gone too.
        Assert.Empty(store.Collections);
        Assert.Empty(store.Items);
        Assert.Equal(0, store.TotalBytes);
        store.Download(Song("d"));
        store.RemoveAll();
        Assert.Empty(store.Items);
        Assert.Contains("d", backend.Removed);
    });

    [Fact]
    public void ASyncedCollectionHoldsExactlyItsSongs() => loop.Run(() =>
    {
        var backend = new FakeDownloads();
        var store = Store(backend);
        var mine = Playlist("mine", "Mine");
        store.Download(Song("solo"));
        store.Download([Song("shared")], Album("other", "Other"));
        store.Sync([Song("a"), Song("b"), Song("solo"), Song("shared"), Song("x", available: false)], mine);
        Assert.Equal(["a", "b", "solo", "shared"], SongIds(store, "mine")!);
        Assert.Equal(["solo", "shared", "a", "b"], backend.Started);
        // The same songs again change nothing; a new order is kept as given.
        store.Sync([Song("a"), Song("b"), Song("solo"), Song("shared")], mine);
        Assert.Equal(4, backend.Started.Count);
        Assert.Empty(backend.Removed);
        store.Sync([Song("b"), Song("c"), Song("solo"), Song("shared")], mine);
        Assert.Equal(["b", "c", "solo", "shared"], SongIds(store, "mine")!);
        Assert.Equal("c", backend.Started[^1]);
        Assert.Equal(["a"], backend.Removed);
        Assert.True(store.IsStandalone("solo") && !store.IsStandalone("b") && !store.IsStandalone("nothing"));
        // Leaving it, the songs kept on their own or by another album stay; with no songs it is gone.
        store.Sync([], mine);
        Assert.Null(SongIds(store, "mine"));
        Assert.Equal(["shared", "solo"], store.Items.Select(i => i.Id).Order());
        Assert.Equal(["a", "b", "c"], backend.Removed.Order());
    });

    [Fact]
    public void AFailureCanBeTriedAgain() => loop.Run(() =>
    {
        var backend = new FakeDownloads();
        var store = Store(backend);
        store.Download(Song("a"));
        backend.Fail("a");
        Assert.Equal(new Status.Failed("This song is not available."), store.StateOf("a"));
        Assert.Equal(1, store.FailedCount);
        store.RetryFailed();
        Assert.Equal(new Status.Waiting(), store.StateOf("a"));
        Assert.Equal(["a", "a"], backend.Started);
    });

    [Fact]
    public void TryingAgainOnMeteredShowsTheWaitForUnmetered() => loop.Run(() =>
    {
        var backend = new FakeDownloads();
        var store = Store(backend);
        store.Download(Song("a"));
        backend.Fail("a");
        backend.IsMetered = true;
        Assert.False(store.IsWaitingForUnmetered); // nothing is pending while it stands as failed
        store.RetryFailed();
        Assert.True(store.IsWaitingForUnmetered);
    });

    [Fact]
    public void AnAlbumDownloadedAgainTriesItsFailedSongsAgainButASyncedListDoesNot() => loop.Run(() =>
    {
        var backend = new FakeDownloads();
        var store = Store(backend);
        var album = Album("MPREb_1");
        store.Download([Song("t1"), Song("t2")], album);
        backend.Fail("t1");
        store.Download([Song("t1"), Song("t2")], album);
        Assert.Equal(["t1", "t2", "t1"], backend.Started);

        var mine = Playlist("mine", "Mine");
        store.Sync([Song("a"), Song("b")], mine);
        backend.Fail("a");
        backend.Started.Clear();
        store.Sync([Song("b"), Song("a"), Song("c")], mine);
        Assert.Equal(["c"], backend.Started);
        Assert.IsType<Status.Failed>(store.StateOf("a"));
    });

    [Fact]
    public void TheListSurvivesARestartAndCarriesOn() => loop.Run(() =>
    {
        var index = Path.Combine(folder, "downloads.json");
        var backend = new FakeDownloads();
        var first = Store(backend, index);
        first.Download([Song("a"), Song("b"), Song("c")], Playlist("VLPL1"));
        backend.Finish("a");
        backend.OnDownloadEvent?.Invoke(new DownloadEvent.Progress("b", 0.4));
        first.SaveNow();

        var later = new FakeDownloads();
        var second = Store(later, index);
        Assert.Equal(["a", "b", "c"], second.Items.Select(i => i.Id));
        Assert.Equal(new Status.Downloaded(), second.StateOf("a"));
        Assert.Equal(new Status.Waiting(), second.StateOf("b"));
        Assert.Equal("A playlist", second.Collections.FirstOrDefault()?.Title);
        Assert.Equal(first.Items[0], second.Items[0]);
        Assert.Equal(first.Collections[0], second.Collections[0]);
        // The kept song is checked against its file, the others are asked for again.
        Assert.Equal(["a", "b", "c"], later.Started);
    });

    [Fact]
    public void DownloadsWaitForUnmeteredUnlessMeteredIsAllowed() => loop.Run(() =>
    {
        var backend = new FakeDownloads();
        var store = Store(backend);
        backend.IsMetered = true;
        Assert.False(store.IsWaitingForUnmetered); // nothing to download yet
        store.Download(Song("a"));
        Assert.True(store.IsWaitingForUnmetered);
        store.IsMeteredAllowed = true;
        Assert.True(backend.IsMeteredAllowed);
        Assert.False(store.IsWaitingForUnmetered);
    });

    [Fact]
    public void TheListIsWrittenAMomentAfterAChangeNotBefore() => loop.Run(() =>
    {
        var index = Path.Combine(folder, "nested", "downloads.json");
        var store = Store(new FakeDownloads(), index);
        store.Download(Song("a"));
        loop.Advance(200);
        Assert.False(File.Exists(index), "events come in bursts: the write waits 300 ms");
        loop.Advance(150);
        Assert.Contains("\"a\"", File.ReadAllText(index));
        Assert.False(File.Exists(index + ".tmp"));
    });

    [Fact]
    public void AListSavedByAnOlderVersionOrDamagedStillOpens() => loop.Run(() =>
    {
        var index = Path.Combine(folder, "downloads.json");
        // Written without `isStandalone`, `bytes` and `quality`, with a field of a later version.
        File.WriteAllText(index,
            """{"items":[{"song":{"videoId":"x","title":"X"},"state":{"type":"downloaded"},"addedAt":5,"later":1}],"collections":[]}""");
        var store = Store(new FakeDownloads(), index);
        Assert.Equal(new Status.Downloaded(), store.StateOf("x"));
        Assert.False(store.Items[0].IsStandalone);
        File.WriteAllText(index, "{ nonsense");
        var backend = new FakeDownloads();
        Assert.Empty(Store(backend, index).Items);
        // The damaged list is kept, and nothing is deleted because of it.
        Assert.Equal("{ nonsense", File.ReadAllText(index + ".damaged"));
        Assert.Empty(backend.Removed);
    });

    [Fact]
    public void WithoutABackendSongsDownloadAtOnce() => loop.Run(() =>
    {
        var store = Store(null);
        store.Download(Song("a"));
        Assert.Equal(new Status.Downloaded(), store.StateOf("a"));
        Assert.Equal(6_400_000, store.TotalBytes);
    });

    [Fact]
    public void TheMeteredChoiceIsRemembered() => loop.Run(() =>
    {
        var storage = new InMemoryKeyValueStore();
        var first = new DownloadStore(new FakeDownloads(), storage, time: loop);
        Assert.False(first.IsMeteredAllowed);
        first.IsMeteredAllowed = true;
        var backend = new FakeDownloads();
        var second = new DownloadStore(backend, storage, time: loop);
        Assert.True(second.IsMeteredAllowed && backend.IsMeteredAllowed);
    });
}
