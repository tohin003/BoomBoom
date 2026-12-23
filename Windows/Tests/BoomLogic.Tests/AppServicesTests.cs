using BoomBoom.Core;
using Xunit;

namespace BoomBoom.Logic.Tests;

public class AppServicesTests
{
    private readonly TestLoop loop = new();

    [Fact]
    public void TheAppCountsWhatThePlayerHears() => loop.Run(() =>
    {
        var engine = new ManualEngine();
        var storage = new InMemoryKeyValueStore();
        var api = new StubApi();
        var player = new PlayerStore(api, engine, storage, loop);
        var services = new AppServices(api, player, new EqualizerStore(storage, new ManagedSoundMath(), loop),
            SessionStore.Preview(api, null), new CacheStore(null, storage), new DownloadStore(null, storage, time: loop));
        player.Play([new Song("a", "A", Duration: 200)]);
        engine.Advance(31);
        Assert.Empty(services.Listening.Listens);
        loop.RunPending();
        Assert.Equal(["a"], services.Listening.Listens.Select(it => it.Id));
    });

    [Fact]
    public void APreviewSetOfServicesPlaysSilentlyAndKeepsDownloadsInMemory() => loop.Run(() =>
    {
        var services = AppServices.Preview(new FakeMusicApi(), new Account("Me"), time: loop);
        services.Player.Play(FakeMusicApi.Songs(3), startAt: 1);
        Assert.True(loop.Eventually(() => services.Player.Status is PlaybackStatus.Playing));
        Assert.Equal("v1", services.Player.Current?.VideoId);
        services.Equalizer.SetGain(3, 0);
        Assert.True(services.Equalizer.Settings.IsEnabled);
        services.Downloads.Download(FakeMusicApi.Songs(1)[0]);
        Assert.True(services.Downloads.Items[0].IsDownloaded);
        Assert.True(services.Session.IsSignedIn);
        Assert.Equal(2_000_000_000L, services.Cache.LimitBytes);
        Assert.False(services.Player.IsLoadingQueue);
        Assert.NotNull(services.Updates);
    });

    /// <summary>One account, signed in from the start.</summary>
    private sealed class SignedIn : ISessionBackend
    {
        public BackendState State => new BackendState.Ready();
        public bool IsSignedIn => true;
        public event Action? Changed;
        public void Report() => Changed?.Invoke();
        public IReadOnlyList<SessionProfile> Profiles => [new("p1", true, true)];
        public int ProfileLimit => 3;
        public void SwitchProfile(string id) { }
        public string? AddProfile() => null;
        public Task RemoveProfileAsync(string id) => Task.CompletedTask;
        public Task DidFinishSignInAsync(string profile) => Task.CompletedTask;
        public Task SignOutAsync() => Task.CompletedTask;
        public void Reload() { }
    }

    private class AccountApi : StubApi
    {
        public override Task<Account?> AccountAsync(CancellationToken cancel = default) =>
            Task.FromResult<Account?>(new Account("Me", "@me"));

        public override Task<BrowsePage> HistoryAsync(CancellationToken cancel = default) =>
            Task.FromResult(new BrowsePage(Shelves: [new Shelf("h", "Today", ShelfLayout.List,
                Items: [new MusicItem.OfSong(new Song("old", "Old"))])]));

        public override Task<BrowsePage> LibraryAsync(LibrarySection section, CancellationToken cancel = default) =>
            Task.FromResult(new BrowsePage(Shelves: [new Shelf("p", "Playlists", ShelfLayout.List,
                Items: [new MusicItem.OfPlaylist(new PlaylistItem("PL1", "Mine"))])]));

        public override Task<PlaylistPage> PlaylistAsync(string id, CancellationToken cancel = default) =>
            Task.FromResult(new PlaylistPage(new PlaylistItem(id, id), Tracks: [new Song("kept", "Kept")], IsEditable: true));
    }

    private sealed class Feed : HttpMessageHandler
    {
        public int Looks { get; private set; }

        protected override Task<HttpResponseMessage> SendAsync(HttpRequestMessage request, CancellationToken cancel)
        {
            Looks++;
            return Task.FromResult(new HttpResponseMessage(System.Net.HttpStatusCode.NotFound));
        }
    }

    [Fact]
    public void TheRunningAppReadsTheAccountsPlaylistsStartsItsListAndLooksForANewerVersion() => CaptureRig.Run(async rig =>
    {
        var folder = Path.Combine(rig.Folder, "data");
        var feed = new Feed();
        var backend = new SignedIn();
        using var runtime = new BoomRuntime(new AccountApi(), rig.Tab, backend, rig.Native, rig.Network, rig.Storage, folder,
            time: rig.Clock, build: 1, updateHandler: feed);
        runtime.Start();
        rig.Pass(11);
        await rig.SettleAsync();
        Assert.True(runtime.Playlists.IsSaved("kept"));
        Assert.Equal(["old"], runtime.Listening.Listens.Select(it => it.Id));
        Assert.Equal(1, feed.Looks);
        Assert.True(File.Exists(Path.Combine(folder, "Listening.json")));
        Assert.True(File.Exists(Path.Combine(folder, "Playlists.json")));
    });

    /// <summary>The account already holds another device's list.</summary>
    private sealed class SharedAccountApi : AccountApi
    {
        private string text = SharedTopText.Write([new TopRecord("theOther", 1_700_000_000, [new("aaaaaaaaaaa", 4)], [])]);

        public int LibraryRequests { get; private set; }
        public int HistoryRequests { get; private set; }

        public override Task<BrowsePage> HistoryAsync(CancellationToken cancel = default)
        {
            HistoryRequests++;
            return base.HistoryAsync(cancel);
        }

        public override Task<BrowsePage> LibraryAsync(LibrarySection section, CancellationToken cancel = default)
        {
            LibraryRequests++;
            return Task.FromResult(new BrowsePage(Shelves: [new Shelf("p", "Playlists", ShelfLayout.List,
                Items: [new MusicItem.OfPlaylist(new PlaylistItem("PL1", "My Top 100"))])]));
        }

        public override Task<PlaylistPage> PlaylistAsync(string id, CancellationToken cancel = default) => Task.FromResult(
            new PlaylistPage(new PlaylistItem(id, "My Top 100"), text, Tracks: [new Song("aaaaaaaaaaa", "A", SetVideoId: "1")], IsEditable: true));

        public override Task EditPlaylistAsync(string id, string? title, string? description, PlaylistPrivacy? privacy,
            CancellationToken cancel = default)
        {
            text = description ?? text;
            return Task.CompletedTask;
        }
    }

    [Fact]
    public void TheRunningAppShowsTheAccountsListAndLooksAgainWhenItsWindowIsShown() => CaptureRig.Run(async rig =>
    {
        var api = new SharedAccountApi();
        using var runtime = new BoomRuntime(api, rig.Tab, new SignedIn(), rig.Native, rig.Network, rig.Storage,
            Path.Combine(rig.Folder, "data"), time: rig.Clock);
        runtime.Start();
        rig.Pass(1);
        // Nothing is made up from the history: it would count on the other devices too.
        Assert.Equal(["aaaaaaaaaaa"], runtime.Listening.Top.Select(it => it.Id));
        Assert.Empty(runtime.Listening.Listens);
        Assert.Equal(0, api.HistoryRequests);
        Assert.False(runtime.Playlists.IsSaved("aaaaaaaaaaa"));

        runtime.Player.OnListen!(new Song("bbbbbbbbbbb", "B"));
        var asked = api.LibraryRequests;
        runtime.LookSoon();
        rig.Pass(1);
        Assert.Equal(asked, api.LibraryRequests);
        rig.Pass(120);
        runtime.LookSoon();
        rig.Pass(1);
        Assert.Equal(asked + 1, api.LibraryRequests);
        Assert.Equal(2, SharedTopText.Read((await api.PlaylistAsync("PL1")).Description).Count);
    });

    private sealed class Events : IPlaybackEngineDelegate
    {
        public List<string> Seen { get; } = [];
        public void EngineDidChange(IPlaybackEngine engine, EngineState state) => Seen.Add(state.GetType().Name);
        public void EngineDidAdvanceToPreparedSong(IPlaybackEngine engine) => Seen.Add("advanced");
        public void EngineDidFinishSong(IPlaybackEngine engine) => Seen.Add("finished");
    }

    [Fact]
    public void TheSimulatedEngineKeepsTimeAndJoinsOnToThePreparedSong() => loop.Run(() =>
    {
        var events = new Events();
        var engine = new SimulatedEngine(loop) { LoadDelay = TimeSpan.FromMilliseconds(50), Delegate = events };
        engine.Load(new Song("a", "A", Duration: 1), autoplay: true, startAt: 0.25);
        engine.PrepareNext(new Song("b", "B", Duration: 1));
        Assert.Single(events.Seen);
        loop.Advance(60);
        Assert.Equal(2, events.Seen.Count);
        loop.Advance(400);
        Assert.InRange(engine.Position, 0.6, 0.7);
        engine.Pause();
        loop.Advance(5_000);
        Assert.InRange(engine.Position, 0.6, 0.7);
        engine.Play();
        loop.Advance(1_000);
        Assert.Equal("advanced", events.Seen[^1]);
        Assert.Equal(1, engine.Duration);
        loop.Advance(1_200);
        Assert.Equal("finished", events.Seen[^1]);
        Assert.Equal(1, engine.Position);
        engine.Stop();
        Assert.Equal(0, engine.Duration);
    });
}
