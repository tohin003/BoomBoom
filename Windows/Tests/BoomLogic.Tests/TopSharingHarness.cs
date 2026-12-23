using System.Text.Json;
using System.Text.Json.Nodes;
using BoomBoom.Core;

namespace BoomBoom.Logic.Tests;

/// <summary>Made-up YouTube Music accounts, shared by the devices of a test. The twin of TopSharingHarness.kt and .swift.</summary>
internal sealed class MadeUpService(TestLoop loop)
{
    public const int PageSize = 40;

    public sealed record Playlist(string Title, string Description, PlaylistPrivacy Privacy = PlaylistPrivacy.Private,
        IReadOnlyList<Song>? Tracks = null, bool IsListed = true, bool IsEditable = true)
    {
        public IReadOnlyList<Song> Tracks { get; init; } = Tracks ?? [];
    }

    private int nextTrack;
    private int nextPlaylist;

    /// <summary>Google account to playlist id to playlist.</summary>
    public Dictionary<string, Dictionary<string, Playlist>> Accounts { get; } = [];
    public HashSet<string> RefusedSongs { get; set; } = [];

    /// <summary>A song's id to the one the playlist lists it under, as the service does with an official video.</summary>
    public Dictionary<string, string> OtherIds { get; set; } = [];

    /// <summary>Songs the queue cannot say anything about.</summary>
    public HashSet<string> UnknownSongs { get; set; } = [];

    /// <summary>What the service makes of a description that is written to it.</summary>
    public Func<string, string> KeepsText { get; set; } = it => it;
    public bool ListsNewPlaylists { get; set; } = true;

    /// <summary>Accounts whose name cannot be fetched now, and accounts without a handle.</summary>
    public HashSet<string> UnknownAccounts { get; set; } = [];
    public HashSet<string> AccountsWithoutHandle { get; set; } = [];

    /// <summary>Every account's history of plays before the app.</summary>
    public IReadOnlyList<Song> History { get; set; } = [];

    /// <summary>Playlists that are listed but cannot be opened.</summary>
    public HashSet<string> RefusedPlaylists { get; set; } = [];

    /// <summary>Every write that reached the service, "account create id" and so on.</summary>
    public List<string> Writes { get; } = [];
    public int Requests { get; set; }
    public int HistoryRequests { get; set; }

    /// <summary>The request with this number (counted from <see cref="Requests"/> = 0) fails, before it does anything.</summary>
    public (int Number, Exception Error)? Failing { get; set; }

    /// <summary>Runs after our last check and before the cookies are read: the request goes out as whoever is active then.</summary>
    public Action<int>? OnSending { get; set; }

    /// <summary>Runs while the request with this number is on its way: it was sent as the account before, and answered after.</summary>
    public Func<int, Task>? OnRequest { get; set; }

    /// <summary>Runs once before the next write of this kind is carried out.</summary>
    public (string Kind, Func<Task> Work)? BeforeWrite { get; set; }

    /// <summary>How long every answer takes.</summary>
    public TimeSpan Delay { get; set; }

    public IReadOnlyDictionary<string, Playlist> Playlists(string account = "google-1") =>
        Accounts.GetValueOrDefault(account) ?? [];

    /// <summary>The one playlist of ours, by its marker.</summary>
    public (string Id, Playlist Playlist)? Ours(string account = "google-1") => Playlists(account)
        .Where(it => SharedTopText.IsOurs(it.Value.Description)).OrderBy(it => it.Key, StringComparer.Ordinal)
        .Select(it => ((string, Playlist)?)(it.Key, it.Value)).FirstOrDefault();

    public void Change(string id, Func<Playlist, Playlist> work, string account = "google-1") =>
        Accounts[account][id] = work(Accounts[account][id]);

    public async Task<int> CountAsync()
    {
        var number = Requests++;
        if (Delay > TimeSpan.Zero) await Task.Delay(Delay, loop);
        if (Failing is { } failing && failing.Number == number) throw failing.Error;
        return number;
    }

    public async Task WillWriteAsync(string kind)
    {
        if (BeforeWrite is not { } before || before.Kind != kind) return;
        BeforeWrite = null;
        await before.Work();
    }

    public Song Track(string id) => Top.Song(id.Trim('-')) with { VideoId = id, SetVideoId = $"set{++nextTrack}" };

    public string NewId() => $"PLnew{++nextPlaylist}";
}

internal static class Top
{
    public static string Vid(string name) => name.PadRight(11, '-');

    public static Song Song(string name, string? title = null) =>
        new(Vid(name), title ?? $"Song {name}", [new ArtistRef("Someone")]);
}

/// <summary>The service as one device sees it: with the account that is active there when a request is sent.</summary>
internal sealed class DeviceApi(MadeUpService service, ProfilesBackend backend, string? profile = null) : FakeMusicApi, IMusicApi
{
    public IMusicApi ForProfile(string id) => new DeviceApi(service, backend, id);

    private async Task<string> SignedInAsync()
    {
        var number = await service.CountAsync();
        service.OnSending?.Invoke(number);
        if (profile is not null && profile != backend.Active) throw new MusicApiException.SignedOut();
        var account = backend.ActiveAccount ?? throw new MusicApiException.SignedOut();
        if (service.OnRequest is { } work) await work(number);
        return account;
    }

    private void Change(string account, string id, string kind, Func<MadeUpService.Playlist, MadeUpService.Playlist> work)
    {
        if (service.Playlists(account).GetValueOrDefault(id)?.IsEditable != true)
            throw new MusicApiException.Network("browse/edit_playlist: HTTP 404");
        service.Change(id, work, account);
        service.Writes.Add($"{account} {kind} {id}");
    }

    /// <summary>Two pages: the second one holds all but the first playlist.</summary>
    public override async Task<BrowsePage> LibraryAsync(LibrarySection section, CancellationToken cancel = default) =>
        Page(Listed(await SignedInAsync()).Take(1), "library#2");

    public override async Task<BrowsePage> BrowseContinuationAsync(string token, CancellationToken cancel = default) =>
        Page(Listed(await SignedInAsync()).Skip(1), null);

    private IEnumerable<MusicItem> Listed(string account) => service.Playlists(account).Where(it => it.Value.IsListed)
        .OrderBy(it => it.Key, StringComparer.Ordinal).Select(it => new MusicItem.OfPlaylist(new PlaylistItem(it.Key, it.Value.Title)));

    private static BrowsePage Page(IEnumerable<MusicItem> items, string? continuation) =>
        new(Shelves: [new Shelf("p", "Playlists", ShelfLayout.List, Items: [.. items])], Continuation: continuation);

    public override async Task<PlaylistPage> PlaylistAsync(string id, CancellationToken cancel = default)
    {
        var account = await SignedInAsync();
        if (service.RefusedPlaylists.Contains(id)) throw new MusicApiException.Network("browse: HTTP 404");
        var playlist = service.Playlists(account).GetValueOrDefault(id) ?? throw new MusicApiException.Unreadable("no header");
        return new PlaylistPage(new PlaylistItem(id, playlist.Title), playlist.Description,
            Tracks: [.. playlist.Tracks.Take(MadeUpService.PageSize)],
            Continuation: playlist.Tracks.Count > MadeUpService.PageSize ? $"{id}#{MadeUpService.PageSize}" : null,
            IsEditable: playlist.IsEditable);
    }

    public override async Task<SongsContinuation> PlaylistContinuationAsync(string token, CancellationToken cancel = default)
    {
        var account = await SignedInAsync();
        var parts = token.Split('#');
        var tracks = service.Playlists(account).GetValueOrDefault(parts[0])?.Tracks ?? [];
        var from = int.Parse(parts[1]);
        var to = from + MadeUpService.PageSize;
        return new SongsContinuation([.. tracks.Skip(from).Take(MadeUpService.PageSize)], tracks.Count > to ? $"{parts[0]}#{to}" : null);
    }

    public override async Task<string> CreatePlaylistAsync(string title, string description, PlaylistPrivacy privacy,
        IReadOnlyList<string> videoIds, CancellationToken cancel = default)
    {
        var account = await SignedInAsync();
        await service.WillWriteAsync("create");
        var id = service.NewId();
        service.Accounts.TryAdd(account, []);
        service.Accounts[account][id] = new MadeUpService.Playlist(title, service.KeepsText(description), privacy,
            [.. videoIds.Select(service.Track)], IsListed: service.ListsNewPlaylists);
        service.Writes.Add($"{account} create {id}");
        return id;
    }

    public override async Task EditPlaylistAsync(string id, string? title, string? description, PlaylistPrivacy? privacy,
        CancellationToken cancel = default)
    {
        var account = await SignedInAsync();
        await service.WillWriteAsync("text");
        Change(account, id, "text", it => it with
        {
            Description = description is null ? it.Description : service.KeepsText(description),
            Title = title ?? it.Title, Privacy = privacy ?? it.Privacy,
        });
    }

    public override async Task AddToPlaylistAsync(string id, IReadOnlyList<string> videoIds, CancellationToken cancel = default)
    {
        var account = await SignedInAsync();
        await service.WillWriteAsync("add");
        var refused = new MusicApiException.Unreadable("edit playlist: STATUS_FAILED");
        if (videoIds.Any(service.RefusedSongs.Contains)) throw refused;
        // A song that is there already, under either of its ids, or twice in the batch: nothing of it is added.
        var there = (service.Playlists(account).GetValueOrDefault(id)?.Tracks ?? []).Select(it => it.VideoId).ToHashSet();
        string[] listed = [.. videoIds.Select(it => service.OtherIds.GetValueOrDefault(it, it))];
        foreach (var (sent, other) in videoIds.Zip(listed))
        {
            if (there.Contains(sent) || there.Contains(other)) throw refused;
            there.UnionWith([sent, other]);
        }
        Change(account, id, "add", it => it with { Tracks = [.. it.Tracks, .. listed.Select(service.Track)] });
    }

    public override async Task RemoveFromPlaylistAsync(string id, IReadOnlyList<Song> songs, CancellationToken cancel = default)
    {
        var account = await SignedInAsync();
        await service.WillWriteAsync("remove");
        Change(account, id, "remove", it => it with
        {
            Tracks = [.. it.Tracks.Where(track => songs.All(song => song.SetVideoId != track.SetVideoId))],
        });
    }

    public override async Task<WatchQueue> WatchQueueAsync(WatchEndpoint endpoint, CancellationToken cancel = default)
    {
        await service.CountAsync();
        return endpoint.VideoId is { } id && !service.UnknownSongs.Contains(id)
            ? new WatchQueue([service.Track(id)]) : throw new MusicApiException.Unreadable("no queue");
    }

    public override Task DeletePlaylistAsync(string id, CancellationToken cancel = default) =>
        throw new MusicApiException.Unreadable("nothing may delete a playlist");

    /// <summary>Not counted among the requests: the session asks for it on its own.</summary>
    public override Task<Account?> AccountAsync(CancellationToken cancel = default)
    {
        if (backend.ActiveAccount is not { } account) return Task.FromResult<Account?>(null);
        if (service.UnknownAccounts.Contains(account)) throw new MusicApiException.Network("down");
        return Task.FromResult<Account?>(new Account(account, service.AccountsWithoutHandle.Contains(account) ? null : "@" + account));
    }

    public override async Task<BrowsePage> HistoryAsync(CancellationToken cancel = default)
    {
        service.HistoryRequests++;
        if (service.Delay > TimeSpan.Zero) await Task.Delay(service.Delay, Time);
        return new BrowsePage(Shelves: [new Shelf("h", "Today", ShelfLayout.List,
            Items: [.. service.History.Select(it => new MusicItem.OfSong(it))])]);
    }

    private TimeProvider Time => backend.Time;
}

/// <summary>Browser profiles, each signed in to a Google account or to none.</summary>
internal sealed class ProfilesBackend : ISessionBackend
{
    /// <summary>Profile to Google account, in this order.</summary>
    private readonly List<(string Profile, string Account)> accounts = [];

    public ProfilesBackend(string? account, TimeProvider time)
    {
        Time = time;
        if (account is not null) accounts.Add(("default", account));
    }

    public TimeProvider Time { get; }
    public string Active { get; private set; } = "default";
    public BackendState State => new BackendState.Ready();
    public event Action? Changed;
    public int ProfileLimit => 3;
    public string? ActiveAccount => accounts.FirstOrDefault(it => it.Profile == Active).Account;
    public bool IsSignedIn => ActiveAccount is not null;

    public IReadOnlyList<SessionProfile> Profiles => [.. accounts.Select(it => it.Profile).Append(Active).Distinct()
        .Select(it => new SessionProfile(it, accounts.Any(known => known.Profile == it), it == Active))];

    public void SignIn(string account, string profile)
    {
        accounts.RemoveAll(it => it.Profile == profile);
        accounts.Add((profile, account));
        Active = profile;
        Changed?.Invoke();
    }

    public void SwitchProfile(string id)
    {
        Active = id;
        Changed?.Invoke();
    }

    public void SignOut()
    {
        accounts.RemoveAll(it => it.Profile == Active);
        Active = accounts.Count > 0 ? accounts[0].Profile : "default";
        Changed?.Invoke();
    }

    public string? AddProfile() => null;
    public Task RemoveProfileAsync(string id) => throw new NotSupportedException();
    public Task DidFinishSignInAsync(string profile) => Task.CompletedTask;

    public Task SignOutAsync()
    {
        SignOut();
        return Task.CompletedTask;
    }

    public void Reload() { }
}

/// <summary>A test's service, clock and devices, and the folder their files are in.</summary>
internal sealed class TopRig : IDisposable
{
    private readonly string folder = Directory.CreateTempSubdirectory("boom-shared-").FullName;
    private readonly List<Device> devices = [];

    public TopRig()
    {
        // The versions in the text are seconds since 1970, of ten digits.
        Loop.Advance(1_800_000_000_000);
        Service = new MadeUpService(Loop);
    }

    public TestLoop Loop { get; } = new();
    public MadeUpService Service { get; set; }

    public static void Run(Func<TopRig, Task> body)
    {
        using var rig = new TopRig();
        rig.Loop.Run(() => body(rig));
    }

    /// <param name="isKept">Whether the counts are in a file, for a test that opens the app again. Every play waits for the
    /// disk then.</param>
    public Device Device(string? account = "google-1", Device? copyOf = null, bool isKept = false)
    {
        var device = new Device(Loop, Service, Path.Combine(folder, $"{devices.Count}.json"), account, copyOf, isKept);
        devices.Add(device);
        return device;
    }

    public void Pass(long seconds) => Loop.Advance(seconds * 1000);

    public string Text => Service.Ours()?.Playlist.Description ?? "";
    public IReadOnlyList<TopRecord> Records => SharedTopText.Read(Text);
    public string[] Tracks => [.. (Service.Ours()?.Playlist.Tracks ?? []).Select(it => it.VideoId.Trim('-'))];
    public string[] SortedTracks => [.. Tracks.Order(StringComparer.Ordinal)];
    public void Change(Func<MadeUpService.Playlist, MadeUpService.Playlist> work) => Service.Change(Service.Ours()!.Value.Id, work);

    public async Task LooksAsync(IEnumerable<Device> which, int times = 1)
    {
        Device[] all = [.. which];
        for (var i = 0; i < times; i++) foreach (var device in all) await device.LookAsync();
    }

    public void Dispose()
    {
        foreach (var device in devices) device.Sharing.Dispose();
        Directory.Delete(folder, recursive: true);
    }
}

/// <summary>One phone or computer: its counts, its downloads (songs "arrive" at once), its sign-in and its sharing.</summary>
internal sealed class Device
{
    private readonly TestLoop loop;
    private readonly DeviceApi api;
    private readonly InMemoryKeyValueStore storage = new();
    private bool isKept;

    public Device(TestLoop loop, MadeUpService service, string file, string? account, Device? copyOf, bool isKept)
    {
        this.loop = loop;
        FilePath = file;
        Backend = new ProfilesBackend(account, loop);
        api = new DeviceApi(service, Backend);
        storage.Set("listening.keepsTopDownloaded", true);
        Session = new SessionStore(api, Backend, storage);
        Downloads = new DownloadStore(null, storage, time: loop);
        if (copyOf is not null) File.Copy(copyOf.FilePath, file);
        this.isKept = isKept || copyOf is not null;
        (Store, Sharing) = Open();
        Session.State.Changed += state => Store.Follow(state.Accounts);
        loop.RunPending();
    }

    public ProfilesBackend Backend { get; }
    public SessionStore Session { get; }
    public DownloadStore Downloads { get; }
    public string FilePath { get; }
    public ListeningStore Store { get; private set; }
    public TopSharing Sharing { get; private set; }

    private (ListeningStore, TopSharing) Open()
    {
        var store = new ListeningStore(Downloads, storage, isKept ? FilePath : null, loop);
        store.Follow(Session.Accounts);
        return (store, new TopSharing(api, Session, store, loop));
    }

    /// <summary>The app is closed and opened again.</summary>
    public void Restart()
    {
        if (!isKept) throw new InvalidOperationException("Its counts are in no file.");
        Sharing.Dispose();
        (Store, Sharing) = Open();
    }

    /// <summary>Opened again with these counts, of nobody yet. Without <paramref name="shared"/> as the first builds wrote them.</summary>
    public void Restart(IReadOnlyList<Listen> listens, IEnumerable<string>? keptOut = null, string? shared = null)
    {
        var part = new JsonObject
        {
            ["id"] = "boom.top100", ["owner"] = new JsonObject(),
            ["listens"] = JsonSerializer.SerializeToNode([.. listens], ListeningJson.Default.ListListen),
            ["keptOut"] = new JsonArray([.. (keptOut ?? []).Select(it => JsonValue.Create(it))]),
        };
        if (shared is not null) part["shared"] = JsonNode.Parse(shared);
        isKept = true;
        File.WriteAllText(FilePath, new JsonObject { ["part"] = part, ["others"] = new JsonArray() }.ToJsonString());
        Restart();
    }

    public void Play(string name, int times = 1)
    {
        for (var i = 0; i < times; i++)
        {
            loop.Advance(1000);
            Store.Record(Top.Song(name));
        }
    }

    public async Task LookAsync(int times = 1)
    {
        for (var i = 0; i < times; i++)
        {
            loop.Advance(1000);
            await Sharing.LookAsync();
        }
    }

    /// <summary>Signs in, and waits until the account's handle is known.</summary>
    public async Task SignInAsync(string account, string profile = "default")
    {
        Backend.SignIn(account, profile);
        await Session.RefreshAccountAsync();
    }

    public async Task UseAsync(string profile)
    {
        Backend.SwitchProfile(profile);
        await Session.RefreshAccountAsync();
    }

    public SharedTop Shared => Store.State.Value.Shared;
    public TopSharing.Status Status => TopSharing.StatusOf(Store.State.Value, Session.State.Value);

    /// <summary>"b 7" and so on, in the list's order.</summary>
    public string[] List => [.. Store.Top.Select(it => $"{it.Id.Trim('-')} {it.Plays}")];
    public string[] Names => [.. Store.Top.Select(it => it.Id.Trim('-'))];
    public string[] Kept => [.. Downloads.SongsOf(Store.CollectionId).Select(it => it.Id.Trim('-'))];
    public string[] OnPhone => [.. Downloads.Items.Select(it => it.Id.Trim('-')).Order(StringComparer.Ordinal)];

    public State Now => new(ValueList.Of(List), ValueList.Of(Kept), ValueList.Of(OnPhone), ValueList.Of(Store.Listens),
        ValueList.Of(Store.KeptOut.Order(StringComparer.Ordinal)));

    public sealed record State(ValueList<string> List, ValueList<string> Kept, ValueList<string> OnPhone,
        ValueList<Listen> Listens, ValueList<string> KeptOut);
}
