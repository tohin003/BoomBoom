using System.Globalization;
using BoomBoom.Core;

namespace BoomBoom.Logic.Pages;

/// <summary>
/// A complete <see cref="IMusicApi"/> on invented data, for `--preview` and the pages' tests. Answers come after a short
/// random wait, so that loading states show. The same answers as in the other BoomBoom apps.
/// </summary>
/// <param name="delays">Wait before answering.</param>
/// <param name="signedIn">Library calls answer (otherwise they throw SignedOut) and there is an account.</param>
/// <param name="failsBrowsing">Every page request throws a network error, to see error states.</param>
/// <param name="delayOverride">Fixed waits for tests: (call, input) → wait, null for the normal one.</param>
/// <param name="failOverride">Calls that fail for tests: (call, input) → fails, decided when the call answers.</param>
/// <param name="isEmpty">The library and the history hold nothing.</param>
public sealed class PreviewMusicApi(TimeProvider? time = null, bool delays = true, bool signedIn = true, bool failsBrowsing = false,
    Func<string, string, TimeSpan?>? delayOverride = null, Func<string, string, bool>? failOverride = null, bool isEmpty = false) : IMusicApi
{
    private readonly TimeProvider time = time ?? TimeProvider.System;

    public PreviewCatalog Catalog { get; } = new();

    /// <summary>Every call as "call:input", in order, for tests.</summary>
    public List<string> Log { get; } = [];

    /// <summary>The listener the preview pretends is signed in.</summary>
    public static Account Account { get; } = new("Alex Rivera", "@alexrivera", PreviewCatalog.Square("listener"));

    private static readonly string[] HomeChips =
        ["Energize", "Relax", "Workout", "Focus", "Commute", "Feel good", "Party", "Romance", "Sad", "Sleep"];

    private async Task WaitAsync(string call, string input, CancellationToken cancel, bool page = false)
    {
        Log.Add($"{call}:{input}");
        if (delayOverride?.Invoke(call, input) is { } wait) await Task.Delay(wait, time, cancel);
        else if (delays) await Task.Delay(TimeSpan.FromMilliseconds(Random.Shared.Next(100, 301)), time, cancel);
        if (page && failsBrowsing) throw new MusicApiException.Network("Preview: browsing is set to fail.");
        if (failOverride?.Invoke(call, input) == true) throw new MusicApiException.Network("Preview: this call is set to fail.");
    }

    private async Task WaitSignedInAsync(string call, string input, CancellationToken cancel, bool page = false)
    {
        await WaitAsync(call, input, cancel, page);
        if (!signedIn) throw new MusicApiException.SignedOut();
    }

    private static IReadOnlyList<MusicItem> Of(IEnumerable<Song> songs) => [.. songs.Select(it => new MusicItem.OfSong(it))];
    private static IReadOnlyList<MusicItem> Of(IEnumerable<AlbumItem> albums) => [.. albums.Select(it => new MusicItem.OfAlbum(it))];
    private static IReadOnlyList<MusicItem> Of(IEnumerable<ArtistItem> artists) => [.. artists.Select(it => new MusicItem.OfArtist(it))];
    private static IReadOnlyList<MusicItem> Of(IEnumerable<PlaylistItem> playlists) => [.. playlists.Select(it => new MusicItem.OfPlaylist(it))];

    private static int Hash(string text) => PreviewArt.StableHash(text);

    // Search

    public async Task<IReadOnlyList<SearchSuggestion>> SearchSuggestionsAsync(string input, CancellationToken cancel = default)
    {
        await WaitAsync("suggestions", input, cancel);
        var typed = input.Trim().ToLowerInvariant();
        if (typed.Length == 0) return [];
        string[] history = ["juniper vale", "low orbit", "lofi beats to study"];
        string[] phrases =
        [
            "lofi beats to study", "love songs", "lo-fi chill", "lonely nights playlist", "live sessions", "late night drive",
            "summer hits", "sad songs", "workout mix", "acoustic covers", "jazz for rainy days", "new music friday",
            "party anthems", "piano focus",
        ];
        var queries = Catalog.AllArtists.Select(it => it.Name).Concat(Catalog.AllAlbums.Select(it => it.Title))
            .Concat(Catalog.AllSongs.Select(it => it.Title).Distinct().Order(StringComparer.Ordinal)).Concat(phrases)
            .Select(it => it.ToLowerInvariant()).Distinct()
            .Where(text => text.StartsWith(typed, StringComparison.Ordinal)
                || text.Split(' ').Any(it => it.StartsWith(typed, StringComparison.Ordinal)))
            .Select(text => SuggestedQuery.Of(text,
                text == typed ? [new(text, false)]
                    : text.StartsWith(typed, StringComparison.Ordinal) ? [new(typed, false), new(text[typed.Length..], true)] : [new(text, true)],
                history.Contains(text)))
            .OrderBy(it => !it.IsFromHistory).ThenBy(it => !it.Text.StartsWith(typed, StringComparison.Ordinal));
        bool Starts(string text) => text.StartsWith(typed, StringComparison.OrdinalIgnoreCase);
        var items = Of(Catalog.AllArtists.Where(it => Starts(it.Name)).Take(1))
            .Concat(Of(Catalog.AllSongs.Where(it => Starts(it.Title)).Take(2)))
            .Concat(Of(Catalog.AllAlbums.Where(it => Starts(it.Title)).Take(1)));
        return
        [
            .. queries.Take(7).Select(it => new SearchSuggestion.Query(it)),
            .. items.Take(3).Select(it => new SearchSuggestion.Item(it)),
        ];
    }

    private sealed record Matches(IReadOnlyList<Song> Songs, IReadOnlyList<Song> Videos, IReadOnlyList<AlbumItem> Albums, IReadOnlyList<ArtistItem> Artists)
    {
        public bool IsEmpty => Songs.Count + Videos.Count + Albums.Count + Artists.Count == 0;
    }

    private Matches Match(string words)
    {
        bool Hits(string text) => words.Length > 0 && text.Contains(words, StringComparison.OrdinalIgnoreCase);
        return new Matches(
            [.. Catalog.AllSongs.Where(it => Hits(it.Title) || it.Artists.Any(a => Hits(a.Name)))],
            [.. Catalog.AllVideos.Where(it => Hits(it.Title) || it.Artists.Any(a => Hits(a.Name)))],
            [.. Catalog.AllAlbums.Where(it => Hits(it.Title) || it.Artists.Any(a => Hits(a.Name)))],
            [.. Catalog.AllArtists.Where(it => Hits(it.Name))]);
    }

    private static IReadOnlyList<T> Padded<T>(IReadOnlyList<T> found, IReadOnlyList<T> filler, int count, Func<T, string> id) =>
        [.. found.Concat(filler).DistinctBy(id).Take(Math.Max(count, found.Count))];

    private static IReadOnlyList<MusicItem> Filtered(SearchFilter filter, IReadOnlyList<Song> songs, IReadOnlyList<Song> videos,
        IReadOnlyList<AlbumItem> albums, IReadOnlyList<ArtistItem> artists, IReadOnlyList<PlaylistItem> playlists) => filter switch
    {
        SearchFilter.Songs => Of(songs),
        SearchFilter.Videos => Of(videos),
        SearchFilter.Albums => Of(albums),
        SearchFilter.Artists => Of(artists),
        SearchFilter.CommunityPlaylists => Of(playlists.Skip(4)),
        SearchFilter.FeaturedPlaylists => Of(playlists.Take(8)),
        _ => [],
    };

    public async Task<SearchResults> SearchAsync(string query, SearchFilter? filter, CancellationToken cancel = default)
    {
        await WaitAsync("search", $"{query}|{filter?.RawValue()}", cancel, page: true);
        var words = query.Trim().ToLowerInvariant();
        // Words nothing answers, so that the empty page can be seen.
        if (words.StartsWith("zzz", StringComparison.Ordinal)) return new SearchResults(query, Filter: filter);
        string? corrected = null;
        var found = Match(words);
        if (words.Length > 0 && found.IsEmpty)
        {
            // Pretends to mend a typo: the artist that shares the most leading letters.
            var best = Catalog.AllArtists.MaxBy(it => it.Name.ToLowerInvariant().Zip(words).TakeWhile(both => both.First == both.Second).Count())!;
            if (best.Name.ToLowerInvariant().Zip(words).TakeWhile(both => both.First == both.Second).Count() >= 2)
            {
                corrected = best.Name;
                words = best.Name.ToLowerInvariant();
                found = Match(words);
            }
        }
        var seed = Hash(words) % 10_000;
        var songs = Padded(found.Songs, Catalog.Songs(seed, 30), 30, it => it.VideoId);
        var videos = Padded(found.Videos, Catalog.Videos(seed, 20), 20, it => it.VideoId);
        var albums = Padded(found.Albums, Catalog.Albums(seed, 20), 20, it => it.Id);
        var artists = Padded(found.Artists, Catalog.Artists(seed, 14), 14, it => it.Id);
        var playlists = Catalog.Playlists(seed, 14);

        if (filter is { } only)
        {
            var all = Filtered(only, songs, videos, albums, artists, playlists);
            return new SearchResults(query, corrected, filter,
                [new Shelf("filtered-" + only.RawValue(), only.Title(), ShelfLayout.List, Items: [.. all.Take(20)])],
                all.Count > 0 ? $"s|{only.RawValue()}|{words}|1" : null);
        }

        MusicItem top = found.Artists is [var artist, ..] ? new MusicItem.OfArtist(artist)
            : found.Songs is [var song, ..] ? new MusicItem.OfSong(song)
            : found.Albums is [var album, ..] ? new MusicItem.OfAlbum(album)
            : new MusicItem.OfArtist(artists[0]);
        var quick = top switch
        {
            MusicItem.OfArtist it => Catalog.SongsOf(it.Artist.Id),
            MusicItem.OfAlbum it => Catalog.TracksByAlbum[it.Album.Id],
            _ => songs.Skip(1),
        };
        return new SearchResults(query, corrected, null,
        [
            new Shelf("top", "Top result", ShelfLayout.TopResult, Items: [top, .. Of(quick.Take(3))]),
            new Shelf("songs", "Songs", ShelfLayout.List, Items: Of(songs.Take(4)), MoreFilter: SearchFilter.Songs),
            new Shelf("videos", "Videos", ShelfLayout.List, Items: Of(videos.Take(3)), MoreFilter: SearchFilter.Videos),
            new Shelf("albums", "Albums", ShelfLayout.List, Items: Of(albums.Take(3)), MoreFilter: SearchFilter.Albums),
            new Shelf("artists", "Artists", ShelfLayout.List, Items: Of(artists.Take(3)), MoreFilter: SearchFilter.Artists),
            new Shelf("community", "Community playlists", ShelfLayout.List, Items: Of(playlists.Skip(4).Take(3)), MoreFilter: SearchFilter.CommunityPlaylists),
            new Shelf("featured", "Featured playlists", ShelfLayout.List, Items: Of(playlists.Take(2)), MoreFilter: SearchFilter.FeaturedPlaylists),
        ]);
    }

    public async Task<SongsOrItemsContinuation> SearchContinuationAsync(string token, CancellationToken cancel = default)
    {
        await WaitAsync("searchContinuation", token, cancel, page: true);
        var parts = token.Split('|');
        if (parts.Length != 4 || !int.TryParse(parts[3], out var page)
            || Enum.GetValues<SearchFilter>().Where(it => it.RawValue() == parts[1]).ToList() is not [var filter])
            throw new MusicApiException.Unreadable("Preview: bad search token");
        var seed = Hash(parts[2]) % 10_000 + page * 17;
        var all = Filtered(filter, Catalog.Songs(seed, 20), Catalog.Videos(seed, 20), Catalog.Albums(seed, 20), Catalog.Artists(seed, 14), Catalog.Playlists(seed, 14));
        return new SongsOrItemsContinuation([.. all.Take(20)], page < 3 ? $"s|{parts[1]}|{parts[2]}|{page + 1}" : null);
    }

    // Browse

    public async Task<BrowsePage> HomeAsync(Chip? chip, CancellationToken cancel = default)
    {
        await WaitAsync("home", chip?.Title ?? "", cancel, page: true);
        var seed = chip is null ? 0 : Hash(chip.Title) % 97;
        var similar = Catalog.AllArtists[seed % Catalog.AllArtists.Count];
        IReadOnlyList<Shelf> shelves =
        [
            new("quick", "Quick picks", ShelfLayout.Columns, "START RADIO FROM A SONG", Items: Of(Catalog.Songs(seed + 1, 20))),
            new("again", chip is null ? "Listen again" : $"{chip.Title} favourites", ShelfLayout.Carousel, Items: Mixed(seed + 2, 10)),
            new("similar", similar.Name, ShelfLayout.Carousel, "SIMILAR TO", similar.Artwork, Of(Catalog.Albums(seed + 3, 8)),
                new BrowseEndpoint(similar.Id, PageType: PageType.Artist)),
            new("mixes", "Mixed for you", ShelfLayout.Carousel, Items: Of(Catalog.Playlists(seed, 6)), More: new BrowseEndpoint("FEmusic_mixed_for_you")),
            new("videos", "Recommended music videos", ShelfLayout.Carousel, Items: Of(Catalog.Videos(seed + 4, 8))),
            new("trending", "Trending songs", ShelfLayout.Ranked, Items: Of(Catalog.Songs(seed + 5, 6)), More: new BrowseEndpoint("FEmusic_charts")),
            new("albums", "Albums for you", ShelfLayout.Grid, Items: Of(Catalog.Albums(seed + 6, 4))),
            new("artists", "Artists you might like", ShelfLayout.Carousel, Items: Of(Catalog.Artists(seed + 7, 8))),
        ];
        return new BrowsePage(
            Chips: [.. HomeChips.Select(it => new Chip(it, new BrowseEndpoint("FEmusic_home", "chip:" + it), it == chip?.Title))],
            Shelves: chip is null ? shelves : [.. shelves.SkipLast(2)], Continuation: $"home|{seed}|1");
    }

    public async Task<BrowsePage> ExploreAsync(CancellationToken cancel = default)
    {
        await WaitAsync("explore", "", cancel, page: true);
        return new BrowsePage("Explore", Shelves:
        [
            new Shelf("new", "New albums & singles", ShelfLayout.Carousel, Items: Of(Catalog.Albums(11, 10)), More: new BrowseEndpoint("FEmusic_new_releases_albums")),
            new Shelf("trending", "Trending", ShelfLayout.Ranked, Items: Of(Catalog.Songs(12, 8)), More: new BrowseEndpoint("FEmusic_charts")),
            new Shelf("videos", "New music videos", ShelfLayout.Carousel, Items: Of(Catalog.Videos(13, 8)), More: new BrowseEndpoint("FEmusic_new_releases_videos")),
            new Shelf("popular", "Popular playlists", ShelfLayout.Carousel, Items: Of(Catalog.Playlists(4, 8))),
        ]);
    }

    public async Task<BrowsePage> ChartsAsync(string? country, CancellationToken cancel = default)
    {
        await WaitAsync("charts", country ?? "", cancel, page: true);
        var seed = Hash(country ?? "ZZ") % 50;
        (string Name, string Code)[] countries = [("Global", "ZZ"), ("United States", "US"), ("India", "IN"), ("United Kingdom", "GB")];
        return new BrowsePage("Charts",
            [.. countries.Select(it => new Chip(it.Name, new BrowseEndpoint("FEmusic_charts", it.Code), it.Code == (country ?? "ZZ")))],
            [
                new Shelf("top-songs", "Top songs", ShelfLayout.Ranked, Items: Of(Catalog.Songs(seed + 20, 10)),
                    More: new BrowseEndpoint("PLbb_topsongs", PageType: PageType.Playlist)),
                new Shelf("top-videos", "Top music videos", ShelfLayout.Carousel, Items: Of(Catalog.Videos(seed + 21, 10))),
                new Shelf("trending", "Trending", ShelfLayout.Ranked, Items: Of(Catalog.Songs(seed + 22, 10))),
                new Shelf("top-artists", "Top artists", ShelfLayout.Ranked, Items: Of(Catalog.Artists(seed + 23, 10))),
            ]);
    }

    public async Task<IReadOnlyList<ChipGroup>> MoodsAndGenresAsync(CancellationToken cancel = default)
    {
        await WaitAsync("moods", "", cancel, page: true);
        static ChipGroup Group(string title, (string Title, int Colour)[] chips) =>
            new(title, [.. chips.Select(it => new Chip(it.Title, new BrowseEndpoint("FEmusic_moods_and_genres_category", it.Title), ColorHex: it.Colour))]);
        return
        [
            Group("Moods & moments",
            [
                ("Chill", 0x3E8E7E), ("Commute", 0xD08A3E), ("Energy boosters", 0xE85D4A), ("Feel good", 0xF2C14E), ("Focus", 0x5B7DB1),
                ("Party", 0xC0479A), ("Romance", 0xE0607E), ("Sad", 0x6A6FA8), ("Sleep", 0x2F4B7C), ("Workout", 0xD9534F),
            ]),
            Group("Genres",
            [
                ("Pop", 0xE86FB0), ("Hip-hop", 0xA36BE0), ("Rock", 0xC94B3C), ("Indie & alternative", 0x58A55C), ("Electronic", 0x3FA7D6),
                ("R&B & soul", 0x9B5DE5), ("Jazz", 0xD4A373), ("Folk & acoustic", 0x8AA162), ("Classical", 0xB8A07E),
                ("Country & americana", 0xC77D3A), ("Latin", 0xF06543), ("Metal", 0x707070),
            ]),
        ];
    }

    public async Task<BrowsePage> BrowseAsync(BrowseEndpoint endpoint, CancellationToken cancel = default)
    {
        var id = endpoint.BrowseId;
        await WaitAsync("browse", id + endpoint.Params, cancel, page: true);
        var seed = Hash(id + endpoint.Params) % 101;
        switch (id)
        {
            case "FEmusic_charts":
                return await ChartsAsync(endpoint.Params, cancel);
            case "FEmusic_new_releases":
                return new BrowsePage("New releases", Shelves:
                [
                    new Shelf("albums", "New albums & singles", ShelfLayout.Grid, Items: Of(Catalog.Albums(30, 8)), More: new BrowseEndpoint("FEmusic_new_releases_albums")),
                    new Shelf("videos", "New music videos", ShelfLayout.Carousel, Items: Of(Catalog.Videos(31, 8))),
                    new Shelf("fresh", "Fresh this week", ShelfLayout.List, Items: Of(Catalog.Songs(32, 8))),
                ], Continuation: "page|new|1");
            case "FEmusic_moods_and_genres_category":
                var mood = endpoint.Params ?? "Mood";
                return new BrowsePage(mood, Shelves:
                [
                    new Shelf("featured", "Featured playlists", ShelfLayout.Grid, Items: Of(Catalog.Playlists(seed, 6))),
                    new Shelf("community", "Community playlists", ShelfLayout.Carousel, Items: Of(Catalog.Playlists(seed + 6, 8))),
                    new Shelf("songs", mood + " songs", ShelfLayout.List, Items: Of(Catalog.Songs(seed, 8))),
                ]);
        }
        if (id.StartsWith("MPAD", StringComparison.Ordinal) && Catalog.ArtistsById.TryGetValue(id[4..], out var artist))
            return new BrowsePage(artist.Name + ": Albums", Shelves: [new Shelf("all", "Albums", ShelfLayout.Grid, Items: Of(Catalog.AlbumsOf(artist.Id)))]);
        return new BrowsePage(CultureInfo.InvariantCulture.TextInfo.ToTitleCase(id.Replace("FEmusic_", "").Replace('_', ' ').ToLowerInvariant()), Shelves:
        [
            new Shelf("grid", "For you", ShelfLayout.Grid, Items: [.. Of(Catalog.Playlists(seed, 4)), .. Of(Catalog.Albums(seed, 4))]),
            new Shelf("list", "Songs", ShelfLayout.List, Items: Of(Catalog.Songs(seed, 6))),
        ], Continuation: $"page|{seed}|1");
    }

    public async Task<BrowsePage> BrowseContinuationAsync(string token, CancellationToken cancel = default)
    {
        await WaitAsync("browseContinuation", token, cancel, page: true);
        var parts = token.Split('|');
        if (parts.Length != 3 || !int.TryParse(parts[2], out var page)) throw new MusicApiException.Unreadable("Preview: bad browse token");
        var seed = Hash(parts[1]) % 89 + page * 13;
        if (parts[0] != "home")
            return new BrowsePage(Shelves: [new Shelf($"more-{page}", "More to explore", ShelfLayout.Carousel, Items: Of(Catalog.Albums(seed, 8)))]);
        return new BrowsePage(Shelves: page % 2 == 1
            ?
            [
                new Shelf($"fresh-{page}", "Fresh finds", ShelfLayout.Carousel, Items: Of(Catalog.Albums(seed, 8))),
                new Shelf($"covers-{page}", "Covers & remixes", ShelfLayout.List, Items: Of(Catalog.Songs(seed + 1, 4))),
            ]
            :
            [
                new Shelf($"live-{page}", "Live performances", ShelfLayout.Carousel, Items: Of(Catalog.Videos(seed + 2, 8))),
                new Shelf($"long-{page}", "Long listens", ShelfLayout.Carousel, Items: Of(Catalog.Playlists(seed + 3, 8))),
            ], Continuation: page < 2 ? $"home|{parts[1]}|{page + 1}" : null);
    }

    private IReadOnlyList<MusicItem> Mixed(int seed, int count) => [.. Enumerable.Range(0, count).Select(index => (index % 4) switch
    {
        0 => Of(Catalog.Albums(seed + index, 1))[0],
        1 => Of(Catalog.Artists(seed + index, 1))[0],
        2 => Of(Catalog.Playlists(seed + index, 1))[0],
        _ => Of(Catalog.Songs(seed + index, 1))[0],
    })];

    // Pages

    public async Task<AlbumPage> AlbumAsync(string id, CancellationToken cancel = default)
    {
        await WaitAsync("album", id, cancel, page: true);
        var album = Catalog.AlbumsById.GetValueOrDefault(id) ?? Catalog.AllAlbums[Hash(id) % Catalog.AllAlbums.Count];
        var tracks = Catalog.TracksByAlbum[album.Id];
        var artist = album.Artists[0];
        return new AlbumPage(album,
            $"{album.Title} is the {album.Year} {album.TypeText?.ToLowerInvariant()} by {artist.Name}. "
            + "Recorded over a long winter in a converted boathouse, it trades the polish of earlier records for warm tape hiss, "
            + "close-miked vocals and songs that unfold slowly. Critics called it a quiet triumph; fans called it the soundtrack "
            + "to every late drive home.",
            $"{tracks.Count} songs • {(int)(tracks.Sum(it => it.Duration ?? 0) / 60)} minutes", tracks,
            [
                new Shelf("more", "More from " + artist.Name, ShelfLayout.Carousel,
                    Items: Of(Catalog.AlbumsOf(artist.Id!).Where(it => it.Id != album.Id)), More: new BrowseEndpoint(artist.Id!, PageType: PageType.Artist)),
                new Shelf("releases", "Releases for you", ShelfLayout.Carousel, Items: Of(Catalog.Albums(Hash(id) % 40, 8))),
            ],
            LikeStatus.Indifferent, new LibraryTokens("add-" + album.Id, "remove-" + album.Id, IsInLibrary: false));
    }

    public async Task<ArtistPage> ArtistAsync(string id, CancellationToken cancel = default)
    {
        await WaitAsync("artist", id, cancel, page: true);
        var artist = Catalog.ArtistsById.GetValueOrDefault(id) ?? Catalog.AllArtists[Hash(id) % Catalog.AllArtists.Count];
        var albums = Catalog.AlbumsOf(artist.Id);
        var seed = Hash(artist.Id) % 60;
        IReadOnlyList<Shelf> shelves =
        [
            new("top", "Top songs", ShelfLayout.List, Items: Of(Catalog.SongsOf(artist.Id).Take(10)), More: new BrowseEndpoint("PLbb_top" + artist.Id, PageType: PageType.Playlist)),
            new("albums", "Albums", ShelfLayout.Carousel, Items: Of(albums.Where(it => it.TypeText == "Album")), More: new BrowseEndpoint("MPAD" + artist.Id)),
            new("singles", "Singles & EPs", ShelfLayout.Carousel, Items: Of(albums.Where(it => it.TypeText != "Album").Concat(Catalog.Albums(seed, 3)))),
            new("videos", "Videos", ShelfLayout.Carousel, Items: Of(Catalog.VideosOf(artist.Id))),
            new("featured", "Featured on", ShelfLayout.Carousel, Items: Of(Catalog.Playlists(seed, 5))),
            new("similar", "Fans might also like", ShelfLayout.Carousel, Items: Of(Catalog.Artists(seed + 1, 8).Where(it => it.Id != artist.Id))),
        ];
        return new ArtistPage(artist, PreviewCatalog.Banner("banner" + artist.Id),
            $"{artist.Name} make bright, restless music somewhere between bedroom pop and festival indie. Formed in a shared flat "
            + "above a laundrette, they built a following one late-night upload at a time before their debut found its way onto "
            + "playlists around the world. Their live shows are loud, sweaty and joyful, and their records reward headphones.",
            artist.DetailText, PreviewCatalog.CountText(seed + 9, "monthly audience"), false,
            new WatchEndpoint(PlaylistId: "RDAO" + artist.Id), new WatchEndpoint(PlaylistId: "RDEM" + artist.Id),
            [.. shelves.Where(it => it.Items.Count > 0)]);
    }

    public async Task<PlaylistPage> PlaylistAsync(string id, CancellationToken cancel = default)
    {
        await WaitAsync("playlist", id, cancel, page: true);
        var plain = PlaylistIndex.Plain(id);
        var item = PlaylistItemOf(plain);
        var songs = PlaylistSongs(plain);
        var minutes = (int)(songs.Sum(it => it.Duration ?? 0) / 60);
        var isTop = plain.StartsWith("PLbb_top", StringComparison.Ordinal);
        // The long one comes whole: it is there to be scrolled.
        var first = plain == PreviewCatalog.LongPlaylistId ? songs.Count : 25;
        return new PlaylistPage(item,
            isTop ? null : "Handpicked tracks for exactly this mood, refreshed every week. Press play and let it run.",
            plain == "LM" ? "You" : item.DetailText?.Split('•').ElementAtOrDefault(1)?.Trim() ?? "BoomBoom", PreviewCatalog.Square("author"),
            string.Create(CultureInfo.InvariantCulture, $"{songs.Count:N0} songs • {minutes / 60:N0} hours, {minutes % 60} minutes"),
            [.. songs.Take(first)], songs.Count > first ? $"pl|{plain}|1" : null, IsOwn(plain), LikeStatus.Indifferent,
            isTop ? [] :
            [
                new Shelf("related", "Related playlists", ShelfLayout.Carousel, Items: Of(Catalog.Playlists(Hash(plain) % 20, 6).Where(it => it.Id != plain))),
            ]);
    }

    public async Task<SongsContinuation> PlaylistContinuationAsync(string token, CancellationToken cancel = default)
    {
        await WaitAsync("playlistContinuation", token, cancel, page: true);
        var parts = token.Split('|');
        if (parts.Length != 3 || !int.TryParse(parts[2], out var page)) throw new MusicApiException.Unreadable("Preview: bad playlist token");
        var songs = PlaylistSongs(parts[1]);
        return new SongsContinuation([.. songs.Skip(page * 25).Take(25)], page * 25 + 25 < songs.Count ? $"pl|{parts[1]}|{page + 1}" : null);
    }

    private static bool IsOwn(string id) => id is "LM" or PreviewCatalog.LongPlaylistId;

    private PlaylistItem PlaylistItemOf(string id)
    {
        if (Catalog.PlaylistsById.TryGetValue(id, out var known)) return known;
        if (id == "LM") return new PlaylistItem("LM", "Liked music", "Auto playlist", PreviewCatalog.Square("liked"));
        if (id == PreviewCatalog.LongPlaylistId)
            return new PlaylistItem(id, "Ten thousand songs", "Playlist • Alex Rivera • 10,000 songs", PreviewCatalog.Square("long"));
        if (id == "PLbb_topsongs") return new PlaylistItem(id, "Top 100 songs", "Chart • BoomBoom", PreviewCatalog.Square("top100"));
        if (id.StartsWith("PLbb_top", StringComparison.Ordinal) && Catalog.ArtistsById.TryGetValue(id["PLbb_top".Length..], out var artist))
            return new PlaylistItem(id, artist.Name + ": Top songs", "Playlist • BoomBoom", artist.Artwork);
        return new PlaylistItem(id, "Untitled playlist", "Playlist", PreviewCatalog.Square(id));
    }

    private IReadOnlyList<Song> PlaylistSongs(string id)
    {
        if (id == PreviewCatalog.LongPlaylistId) return Catalog.LongPlaylist;
        if (id.StartsWith("PLbb_top", StringComparison.Ordinal) && Catalog.ArtistsById.TryGetValue(id["PLbb_top".Length..], out var artist))
            return Catalog.SongsOf(artist.Id);
        // One greyed-out entry, as real playlists have.
        return [.. Catalog.Songs(Hash(id) % 300, id == "LM" ? 40 : 70)
            .Select((song, index) => song with { SetVideoId = $"set-{id}-{index}", IsAvailable = index != 11 })];
    }

    // Playing

    public async Task<WatchQueue> WatchQueueAsync(WatchEndpoint endpoint, CancellationToken cancel = default)
    {
        await WaitAsync("watchQueue", $"{endpoint.VideoId}|{endpoint.PlaylistId}", cancel);
        const string albumRadio = "RDAMPLOLAK5uy_";
        var list = endpoint.PlaylistId;
        List<Song> songs;
        if (list is null) songs = [.. Catalog.Songs(Hash(endpoint.VideoId ?? "radio") % 10_000, 25)];
        else if (!list.StartsWith("RD", StringComparison.Ordinal) || list.StartsWith("RDTMAK", StringComparison.Ordinal)) songs = [.. PlaylistSongs(list)];
        else if (list.StartsWith(albumRadio, StringComparison.Ordinal))
        {
            var slug = list[albumRadio.Length..];
            songs = [.. Catalog.TracksByAlbum.GetValueOrDefault("MPREb_" + slug) ?? Catalog.Songs(3, 25), .. Catalog.Songs(slug.Length, 15)];
        }
        else if (list.StartsWith("RDAO", StringComparison.Ordinal)) songs = [.. Catalog.SongsOf(list[4..]).Shuffle()];
        else if (list.StartsWith("RDEM", StringComparison.Ordinal)) songs = [.. Catalog.SongsOf(list[4..]), .. Catalog.Songs(list.Length, 15)];
        else songs = [.. Catalog.Songs(Hash(list) % 10_000, 25)];

        var current = endpoint.Index is { } index && index >= 0 && index < songs.Count ? index : 0;
        if (endpoint.VideoId is { } wanted)
        {
            current = Math.Max(0, songs.FindIndex(it => it.VideoId == wanted));
            if ((songs.Count == 0 || songs[current].VideoId != wanted) && Catalog.SongsById.TryGetValue(wanted, out var song)) songs.Insert(0, song);
        }
        var lead = songs.ElementAtOrDefault(current)?.VideoId ?? "";
        return new WatchQueue(songs, current, list ?? "RDAMVM" + lead, $"wq|{Hash(lead) % 50}|1", "MPLYt_" + lead, "MPTRt_" + lead);
    }

    public async Task<SongsContinuation> WatchQueueContinuationAsync(string token, CancellationToken cancel = default)
    {
        await WaitAsync("watchQueueContinuation", token, cancel);
        var parts = token.Split('|');
        if (parts.Length != 3 || !int.TryParse(parts[1], out var seed) || !int.TryParse(parts[2], out var page))
            throw new MusicApiException.Unreadable("Preview: bad queue token");
        return new SongsContinuation(Catalog.Songs(seed + page * 11, 20), page < 5 ? $"wq|{seed}|{page + 1}" : null);
    }

    public async Task<Lyrics> LyricsAsync(string browseId, CancellationToken cancel = default)
    {
        await WaitAsync("lyrics", browseId, cancel);
        string[] refrain =
        [
            "", "And oh, the night is wide awake", "Every promise that we didn't make",
            "Turn it up until the windows shake", "We were young enough to never break", "",
        ];
        string[] verses =
        [
            "Streetlights hum a song I almost know", "Every window glowing soft and low",
            "I keep your number written on my hand", "Like a map to somewhere I can't stand", .. refrain,
            "Paper boats along the gutter stream", "Half a summer stitched into a dream",
            "You said the stars were only satellites", "But they still looked like a thousand lights", .. refrain,
            "So drive me home the long way round", "Keep the radio and lose the sound",
            "We'll be fine, we'll be fine", "Just hold on till the morning line",
        ];
        var start = 8.0;
        return new Lyrics([.. verses.Select(text =>
        {
            var line = new Lyrics.Line(text, start);
            start += text.Length == 0 ? 2 : 4.2;
            return line;
        })], "Source: Preview lyrics");
    }

    public async Task<IReadOnlyList<Shelf>> RelatedAsync(string browseId, CancellationToken cancel = default)
    {
        await WaitAsync("related", browseId, cancel);
        var seed = Hash(browseId) % 70;
        return
        [
            new Shelf("like", "You might also like", ShelfLayout.List, Items: Of(Catalog.Songs(seed, 6))),
            new Shelf("playlists", "Recommended playlists", ShelfLayout.Carousel, Items: Of(Catalog.Playlists(seed, 6))),
            new Shelf("artists", "Similar artists", ShelfLayout.Carousel, Items: Of(Catalog.Artists(seed + 1, 6))),
            new Shelf("about", "About the artist", ShelfLayout.Text, Text: Catalog.AllArtists[seed % Catalog.AllArtists.Count].Name
                + " write songs for long drives and longer nights. Their latest record was made in a week, live to tape, with the windows open."),
        ];
    }

    // The library

    public async Task<Account?> AccountAsync(CancellationToken cancel = default)
    {
        await WaitAsync("account", "", cancel);
        return signedIn ? Account : null;
    }

    public async Task<BrowsePage> LibraryAsync(LibrarySection section, CancellationToken cancel = default)
    {
        await WaitSignedInAsync("library", section.RawValue(), cancel, page: true);
        var items = isEmpty ? [] : section switch
        {
            LibrarySection.Playlists => Of([PlaylistItemOf("LM"), PlaylistItemOf(PreviewCatalog.LongPlaylistId), .. Catalog.Playlists(2, 8)]),
            LibrarySection.Songs => Of(Catalog.Songs(77, 30)),
            LibrarySection.Albums => Of(Catalog.Albums(5, 12)),
            _ => Of(Catalog.Artists(3, 10)),
        };
        return new BrowsePage(section.Title(), Shelves:
            [new Shelf("library-" + section.RawValue(), section.Title(), section == LibrarySection.Albums ? ShelfLayout.Grid : ShelfLayout.List, Items: items)]);
    }

    public async Task<PlaylistPage> LikedSongsAsync(CancellationToken cancel = default) =>
        signedIn ? await PlaylistAsync("LM", cancel) : throw new MusicApiException.SignedOut();

    public async Task<BrowsePage> HistoryAsync(CancellationToken cancel = default)
    {
        await WaitSignedInAsync("history", "", cancel, page: true);
        if (isEmpty) return new BrowsePage("History");
        return new BrowsePage("History", Shelves:
        [
            new Shelf("today", "Today", ShelfLayout.List, Items: Of(Catalog.Songs(91, 6))),
            new Shelf("yesterday", "Yesterday", ShelfLayout.List, Items: Of(Catalog.Songs(92, 8))),
            new Shelf("week", "This week", ShelfLayout.List, Items: Of(Catalog.Songs(93, 10))),
        ]);
    }

    public Task RateAsync(string videoId, LikeStatus status, CancellationToken cancel = default) => WaitSignedInAsync("rate", $"{videoId}|{status.RawValue()}", cancel);
    public Task RatePlaylistAsync(string id, LikeStatus status, CancellationToken cancel = default) => WaitSignedInAsync("ratePlaylist", $"{id}|{status.RawValue()}", cancel);
    public Task SubscribeAsync(string channelId, bool subscribed, CancellationToken cancel = default) => WaitSignedInAsync("subscribe", $"{channelId}|{subscribed}", cancel);
    public Task SendLibraryFeedbackAsync(string token, CancellationToken cancel = default) => WaitSignedInAsync("libraryFeedback", token, cancel);

    public async Task<string> CreatePlaylistAsync(string title, string description, PlaylistPrivacy privacy, IReadOnlyList<string> videoIds, CancellationToken cancel = default)
    {
        await WaitSignedInAsync("createPlaylist", title, cancel);
        return "PLbb_new" + PreviewCatalog.Slug(title);
    }

    public Task DeletePlaylistAsync(string id, CancellationToken cancel = default) => WaitSignedInAsync("deletePlaylist", id, cancel);
    public Task EditPlaylistAsync(string id, string? title, string? description, PlaylistPrivacy? privacy, CancellationToken cancel = default) => WaitSignedInAsync("editPlaylist", id, cancel);
    public Task AddToPlaylistAsync(string id, IReadOnlyList<string> videoIds, CancellationToken cancel = default) => WaitSignedInAsync("addToPlaylist", $"{id}|{string.Join(',', videoIds)}", cancel);
    public Task RemoveFromPlaylistAsync(string id, IReadOnlyList<Song> songs, CancellationToken cancel = default) => WaitSignedInAsync("removeFromPlaylist", id, cancel);
}
