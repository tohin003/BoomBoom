using BoomBoom.Core;
using Xunit;

namespace BoomBoom.Logic.Tests;

public sealed class PlaylistIndexTests : IDisposable
{
    /// <summary>A library of playlists, each served in pages.</summary>
    private sealed class LibraryApi(TimeProvider time) : FakeMusicApi
    {
        /// <summary>Playlist id to its pages of song ids. A playlist not listed here fails to load.</summary>
        public Dictionary<string, string[][]> Playlists { get; set; } = [];
        /// <summary>What the library lists, in order (defaults to every playlist).</summary>
        public string[]? Listed { get; set; }
        public HashSet<string> ReadOnly { get; } = [];
        public MusicApiException? LibraryError { get; set; }
        public string? FailingPlaylist { get; set; }
        public MusicApiException PlaylistError { get; set; } = new MusicApiException.Network("down");
        public string[]? SecondPage { get; set; }
        /// <summary>The second page points on to itself, as a library whose pages never end.</summary>
        public bool IsLooping { get; set; }
        /// <summary>How long the library read takes, so two refreshes can overlap.</summary>
        public TimeSpan LibraryDelay { get; set; }
        public string? Description { get; set; }

        public override async Task<BrowsePage> LibraryAsync(LibrarySection section, CancellationToken cancel = default)
        {
            var (error, ids, second) = (LibraryError, Listed ?? [.. Playlists.Keys.Order()], SecondPage);
            if (LibraryDelay > TimeSpan.Zero) await Task.Delay(LibraryDelay, time, cancel);
            if (error is not null) throw error;
            return new BrowsePage(Shelves: [Shelf(ids)], Continuation: second is null ? null : "library#2");
        }

        public override Task<BrowsePage> BrowseContinuationAsync(string token, CancellationToken cancel = default) =>
            Task.FromResult(new BrowsePage(Shelves: [Shelf(SecondPage!)], Continuation: IsLooping ? token : null));

        private static Shelf Shelf(string[] ids) => new("playlists", "Playlists", ShelfLayout.List,
            Items: [.. ids.Select(id => new MusicItem.OfPlaylist(new PlaylistItem(id, id)))]);

        public override Task<PlaylistPage> PlaylistAsync(string id, CancellationToken cancel = default)
        {
            if (id == FailingPlaylist) throw PlaylistError;
            if (!Playlists.TryGetValue(id, out var pages)) throw new MusicApiException.Network("down");
            return Task.FromResult(new PlaylistPage(new PlaylistItem(id, id), Description: Description, Tracks: Songs(pages[0]),
                Continuation: pages.Length > 1 ? $"{id}#1" : null, IsEditable: !ReadOnly.Contains(id)));
        }

        public override Task<SongsContinuation> PlaylistContinuationAsync(string token, CancellationToken cancel = default)
        {
            var parts = token.Split('#');
            var (pages, index) = (Playlists[parts[0]], int.Parse(parts[1]));
            return Task.FromResult(new SongsContinuation(Songs(pages[index]),
                index + 1 < pages.Length ? $"{parts[0]}#{index + 1}" : null));
        }

        private static Song[] Songs(string[] ids) => [.. ids.Select(id => new Song(id, id))];
    }

    private readonly TestLoop loop = new();
    private readonly LibraryApi api;
    private readonly string folder = Directory.CreateTempSubdirectory("boom-playlists-").FullName;

    public PlaylistIndexTests() => api = new LibraryApi(loop);

    public void Dispose() => Directory.Delete(folder, recursive: true);

    private static string[][] Pages(params string[] songs) => [songs];

    private static void Holds(PlaylistIndex index, string song, params string[] playlists) =>
        Assert.Equal(playlists.Order(), index.PlaylistsHolding(song).Order());

    [Fact]
    public void OnlyTheListenersOwnPlaylistsAreIndexed() => loop.Run(async () =>
    {
        api.Playlists = new() { ["PLmine"] = Pages("a"), ["PLtheirs"] = Pages("b"), ["LM"] = Pages("c"), ["RDmix"] = Pages("d") };
        api.ReadOnly.Add("PLtheirs");
        var index = new PlaylistIndex(api);
        await index.RefreshAsync();
        Holds(index, "a", "PLmine");
        Assert.False(index.IsSaved("b") || index.IsSaved("c") || index.IsSaved("d"));
        // Nor is the app's own playlist of My Top 100.
        api.Description = "Kept.\nBoomBoomTop100 1";
        await index.RefreshAsync();
        Assert.False(index.IsSaved("a"));
    });

    [Fact]
    public void APlaylistOverSeveralPagesIsReadToTheEnd() => loop.Run(async () =>
    {
        api.Playlists = new() { ["PLlong"] = [["a"], ["b"], ["c"]], ["PLshort"] = Pages("c") };
        var index = new PlaylistIndex(api);
        await index.RefreshAsync();
        Assert.True(index.IsSaved("a") && index.IsSaved("b"));
        Holds(index, "c", "PLlong", "PLshort");
    });

    [Fact]
    public void ALibraryThatCannotBeListedKeepsWhatWasKnown() => loop.Run(async () =>
    {
        api.Playlists = new() { ["PL1"] = Pages("a") };
        var index = new PlaylistIndex(api);
        await index.RefreshAsync();
        api.Playlists = new() { ["PL1"] = Pages("x") };
        api.LibraryError = new MusicApiException.Network("down");
        await index.RefreshAsync();
        Assert.True(index.IsSaved("a") && !index.IsSaved("x"));
    });

    [Fact]
    public void EveryPageOfTheLibraryIsRead() => loop.Run(async () =>
    {
        api.Playlists = new() { ["PL1"] = Pages("a"), ["PL2"] = Pages("b") };
        api.Listed = ["PL1"];
        api.SecondPage = ["PL2"];
        var index = new PlaylistIndex(api);
        await index.RefreshAsync();
        Holds(index, "a", "PL1");
        Holds(index, "b", "PL2");

        // Pages that never end are not a library read in full: what was known stays.
        api.Playlists = new() { ["PL1"] = Pages("x"), ["PL2"] = Pages("y") };
        api.IsLooping = true;
        await index.RefreshAsync();
        Assert.True(index.IsSaved("a") && index.IsSaved("b") && !index.IsSaved("x"));
    });

    [Fact]
    public void AnUnreadablePlaylistKeepsWhatWasKnownOfItAlone() => loop.Run(async () =>
    {
        api.Playlists = new() { ["PL1"] = Pages("a"), ["PL2"] = Pages("b", "shared"), ["PL3"] = Pages("c", "shared") };
        var index = new PlaylistIndex(api);
        await index.RefreshAsync();

        api.Playlists = new() { ["PL1"] = Pages("x"), ["PL2"] = Pages("y"), ["PL3"] = Pages("z") };
        api.FailingPlaylist = "PL2";
        await index.RefreshAsync();
        Holds(index, "x", "PL1");
        Holds(index, "z", "PL3");
        Assert.False(index.IsSaved("a") || index.IsSaved("c") || index.IsSaved("y"));
        // PL2 keeps its earlier songs, and only its own mark on them.
        Holds(index, "b", "PL2");
        Holds(index, "shared", "PL2");

        // A playlist never read before that cannot be read now adds nothing, and the rest is read as usual.
        api.FailingPlaylist = "PL4";
        api.Listed = ["PL1", "PL2", "PL3", "PL4"];
        await index.RefreshAsync();
        Holds(index, "y", "PL2");
        Holds(index, "x", "PL1");
        Holds(index, "z", "PL3");
        Assert.False(index.IsSaved("b") || index.IsSaved("shared"));
    });

    [Fact]
    public void SignedOutEmptiesIt() => loop.Run(async () =>
    {
        api.Playlists = new() { ["PL1"] = Pages("a") };
        var index = new PlaylistIndex(api);
        await index.RefreshAsync();
        api.LibraryError = new MusicApiException.SignedOut();
        await index.RefreshAsync();
        Assert.False(index.IsSaved("a"));

        // Signed out while reading one playlist is the whole account, not that playlist.
        api.LibraryError = null;
        await index.RefreshAsync();
        Assert.True(index.IsSaved("a"));
        api.FailingPlaylist = "PL1";
        api.PlaylistError = new MusicApiException.SignedOut();
        await index.RefreshAsync();
        Assert.False(index.IsSaved("a"));
    });

    [Fact]
    public void NoteAddedMarksAtOnceAndSurvivesARefreshThatMissedIt() => loop.Run(async () =>
    {
        api.Playlists = new() { ["PL1"] = Pages("a") };
        var index = new PlaylistIndex(api);
        index.NoteAdded(["b", "c"], "VLPL1");
        Holds(index, "b", "PL1");
        Assert.True(index.IsSaved("c"));

        // An add made while a refresh is reading may be missing from what it read.
        api.LibraryDelay = TimeSpan.FromMilliseconds(100);
        var refreshing = index.RefreshAsync();
        loop.Advance(20);
        index.NoteAdded(["d"], "PL1");
        await refreshing;
        Assert.True(index.IsSaved("a") && index.IsSaved("d"));
        Assert.False(index.IsSaved("b"));
    });

    [Fact]
    public void ClearForgetsEverythingAndARefreshFromBeforeItIsDropped() => loop.Run(async () =>
    {
        api.Playlists = new() { ["PL1"] = Pages("a") };
        var index = new PlaylistIndex(api);
        await index.RefreshAsync();
        index.Clear();
        Assert.False(index.IsSaved("a"));

        api.LibraryDelay = TimeSpan.FromMilliseconds(100);
        var old = index.RefreshAsync();
        loop.Advance(20);
        index.Clear();
        await old;
        Assert.False(index.IsSaved("a"));
    });

    [Fact]
    public void TwoRefreshesAtOnceKeepTheLaterOne() => loop.Run(async () =>
    {
        api.Playlists = new() { ["PL1"] = Pages("old") };
        api.LibraryDelay = TimeSpan.FromMilliseconds(150);
        var index = new PlaylistIndex(api);
        var first = index.RefreshAsync();
        loop.Advance(20);
        api.Listed = ["PL2"];
        api.Playlists["PL2"] = Pages("new");
        api.LibraryDelay = TimeSpan.Zero;
        await index.RefreshAsync();
        await first;
        Assert.True(index.IsSaved("new") && !index.IsSaved("old"));
    });

    [Fact]
    public void TheIndexReadsBackWhatItWrote() => loop.Run(async () =>
    {
        var file = Path.Combine(folder, "p.json");
        api.Playlists = new() { ["PL1"] = Pages("a") };
        var first = new PlaylistIndex(api, file);
        await first.RefreshAsync();
        first.NoteAdded(["b"], "PL2");

        var second = new PlaylistIndex(api, file);
        Holds(second, "a", "PL1");
        Holds(second, "b", "PL2");

        foreach (var damaged in new[] { "not json", """{"a":null}""", "null" })
        {
            File.WriteAllText(file, damaged);
            Assert.False(new PlaylistIndex(api, file).IsSaved("a"));
        }
    });

    [Fact]
    public void TheVLFormOfAPlaylistMatches() => loop.Run(async () =>
    {
        // The library hands out the "VL" form; the playlist is read and kept by its plain id.
        api.Listed = ["VLPL1"];
        api.Playlists = new() { ["PL1"] = Pages("a") };
        var index = new PlaylistIndex(api);
        await index.RefreshAsync();
        Holds(index, "a", "PL1");
        index.NoteAdded(["b"], "VLPL1");
        index.NoteAdded(["b"], "PL1");
        Holds(index, "b", "PL1");
    });
}
