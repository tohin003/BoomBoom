using System.Globalization;
using BoomBoom.Core;

namespace BoomBoom.Logic.Pages;

/// <summary>
/// The invented artists, albums, songs, videos and playlists behind <see cref="PreviewMusicApi"/>, the same catalogue as in
/// the other BoomBoom apps. Everything is derived from fixed word lists, so the same ids give the same items on every start.
/// Nothing here is a real artist, song or playlist.
/// </summary>
public sealed class PreviewCatalog
{
    /// <summary>A playlist of ten thousand songs, all in one part: what a list has to scroll without a hitch.</summary>
    public const string LongPlaylistId = "PLbb_tenthousand";
    public const int LongPlaylistLength = 10_000;

    private static readonly string[] ArtistNames =
    [
        "Juniper Vale", "Neon Harbor", "Mira Solace", "Kaito Rivers", "Velvet Static", "Sable & Pine", "Lumen Drive",
        "Asha Monroe", "Cobalt Youth", "Marlowe Grey", "Sunday Arcade", "Tidewater Choir", "Oro Lune", "Fennel Park",
    ];

    private static readonly string[] AlbumTitles =
    [
        "Afterhours Atlas", "Tin Roof Psalms", "Kodachrome Weather", "Small Hours", "Field Notes for Lovers",
        "The Long Exhale", "Harbor Lights", "Sodium Glow", "Weekend Cartography", "Blue Hour Radio", "Paper Planets",
        "Analog Heart", "Distant Shores", "Coastline Theory", "Night Bus Hymns", "Saltwater Diaries", "Bright Static",
        "Gardens of Concrete", "Heatwave Postcards", "Glow in the Margins", "Second Summer", "Low Orbit", "Porchlight",
        "Wide Awake in Lisbon", "Soft Focus", "Velour", "The Quiet Year", "Holograms & Honey", "Ferris Wheel Season",
        "Lemon Light", "Signal Fires", "Room Tone", "Telephone Weather", "Arcadia Lane", "Midnight Errands",
        "Cloud Atlas Club", "Overgrown", "Seaglass", "Rooftop Static", "Late Bloomer", "Every Shade of Blue", "Northbound",
    ];

    private static readonly string[] FirstWords =
    [
        "Paper", "Neon", "Velvet", "Golden", "Silver", "Midnight", "Hollow", "Static", "Copper", "Glass", "Electric", "Quiet",
        "Wild", "Lucid", "Amber", "Crimson", "Salt", "Cherry", "Lonely", "Summer", "Winter", "Northern", "Broken", "Slow",
    ];

    private static readonly string[] SecondWords =
    [
        "Moons", "Hearts", "Rivers", "Skies", "Lights", "Arcade", "Bloom", "Highway", "Letters", "Fever", "Tide", "Garden",
        "Satellites", "Echoes", "Parade", "Signals", "Dreams", "Waves", "Ghosts", "Avenue", "Weather", "Season", "Machines", "Horizon",
    ];

    private static readonly (string Title, string Detail)[] PlaylistTitles =
    [
        ("Supermix", "Mix • Juniper Vale, Neon Harbor and more"),
        ("Discover Mix", "Mix • Fresh picks for you"),
        ("Chill Mix", "Mix • Mira Solace, Oro Lune and more"),
        ("New Release Mix", "Mix • Updated every Friday"),
        ("Late Night Drive", "Playlist • BoomBoom • 64 songs"),
        ("Sunday Slow-down", "Playlist • BoomBoom • 48 songs"),
        ("Indie Lift", "Playlist • BoomBoom • 70 songs"),
        ("Focus Flow", "Playlist • BoomBoom • 55 songs"),
        ("Workout Fuel", "Playlist • BoomBoom • 60 songs"),
        ("Rainy Window", "Playlist • Nadia K • 41 songs"),
        ("Golden Hour Pop", "Playlist • BoomBoom • 52 songs"),
        ("Throwback Anthems", "Playlist • Theo M • 87 songs"),
        ("Coffeehouse Acoustic", "Playlist • BoomBoom • 45 songs"),
        ("Synthwave Nights", "Playlist • Ravi P • 66 songs"),
    ];

    private readonly List<ArtistItem> artists = [];
    private readonly List<AlbumItem> albums = [];
    private readonly Dictionary<string, IReadOnlyList<Song>> tracksByAlbum = [];
    private readonly List<Song> songs = [];
    private readonly List<Song> videos = [];
    private IReadOnlyList<Song>? longPlaylist;

    public PreviewCatalog()
    {
        foreach (var (artistIndex, name) in ArtistNames.Index())
        {
            var artistId = "UCbb" + Slug(name);
            var millions = (3 + artistIndex * 37 % 90) / 10.0;
            artists.Add(new ArtistItem(artistId, name, Square(artistId),
                string.Create(CultureInfo.InvariantCulture, $"{millions:0.0}M subscribers")));
            var credit = new ArtistRef(name, artistId);
            for (var albumIndex = 0; albumIndex < 3; albumIndex++) AddAlbum(artistIndex, albumIndex, credit);
            for (var videoIndex = 0; videoIndex < 3; videoIndex++)
            {
                var source = songs[songs.Count - 1 - videoIndex * 3];
                var id = $"bv{artistIndex * 3 + videoIndex:00000}";
                string[] endings = ["(Official Video)", "(Live Session)", "(Visualizer)"];
                videos.Add(new Song(id, $"{source.Title} {endings[videoIndex]}", [credit], Duration: (source.Duration ?? 200) + 12,
                    Artwork: Wide(id), IsExplicit: source.IsExplicit, Kind: SongKind.Video,
                    PlaysText: CountText(artistIndex * 3 + videoIndex + 5, "views")));
            }
        }
        AllPlaylists = [.. PlaylistTitles.Select((it, index) => new PlaylistItem(
            (index < 4 ? "RDTMAK5uy_bb" : "PLbb_") + Slug(it.Title), it.Title, it.Detail, Square("pl" + Slug(it.Title))))];
        SongsById = songs.Concat(videos).ToDictionary(it => it.VideoId);
        ArtistsById = artists.ToDictionary(it => it.Id);
        AlbumsById = albums.ToDictionary(it => it.Id);
        PlaylistsById = AllPlaylists.ToDictionary(it => it.Id);
    }

    public IReadOnlyList<ArtistItem> AllArtists => artists;
    public IReadOnlyList<AlbumItem> AllAlbums => albums;
    /// <summary>Every album track, in catalogue order.</summary>
    public IReadOnlyList<Song> AllSongs => songs;
    public IReadOnlyList<Song> AllVideos => videos;
    public IReadOnlyList<PlaylistItem> AllPlaylists { get; }
    public IReadOnlyDictionary<string, IReadOnlyList<Song>> TracksByAlbum => tracksByAlbum;
    public IReadOnlyDictionary<string, Song> SongsById { get; }
    public IReadOnlyDictionary<string, ArtistItem> ArtistsById { get; }
    public IReadOnlyDictionary<string, AlbumItem> AlbumsById { get; }
    public IReadOnlyDictionary<string, PlaylistItem> PlaylistsById { get; }

    public IReadOnlyList<Song> LongPlaylist => longPlaylist ??=
        [.. Enumerable.Range(0, LongPlaylistLength).Select(index => songs[index % songs.Count] with
        {
            VideoId = $"bt{index:00000}", SetVideoId = $"set-{index}", Title = $"{SongTitle(index)} {index + 1}", IsAvailable = true,
        })];

    /// <summary>Songs from a place that depends on the seed, wrapping around, without the greyed-out ones.</summary>
    public IReadOnlyList<Song> Songs(int seed, int count)
    {
        List<Song> pool = [.. songs.Where(it => it.IsAvailable)];
        var start = Math.Abs(seed * 31) % pool.Count;
        return [.. Enumerable.Range(0, count).Select(it => pool[(start + it * 7) % pool.Count])];
    }

    public IReadOnlyList<Song> Videos(int seed, int count) => Pick(videos, Math.Abs(seed), 5, count);
    public IReadOnlyList<AlbumItem> Albums(int seed, int count) => Pick(albums, Math.Abs(seed) * 3, 4, count);
    public IReadOnlyList<ArtistItem> Artists(int seed, int count) => Pick(artists, Math.Abs(seed), 3, Math.Min(count, artists.Count));
    public IReadOnlyList<PlaylistItem> Playlists(int seed, int count) => Pick(AllPlaylists, Math.Abs(seed), 1, Math.Min(count, AllPlaylists.Count));

    public IReadOnlyList<AlbumItem> AlbumsOf(string artistId) => [.. albums.Where(it => it.Artists[0].Id == artistId)];
    public IReadOnlyList<Song> SongsOf(string artistId) => [.. songs.Where(it => it.IsAvailable && it.Artists.Any(a => a.Id == artistId))];
    public IReadOnlyList<Song> VideosOf(string artistId) => [.. videos.Where(it => it.Artists[0].Id == artistId)];

    public static string Slug(string text) => string.Concat(text.ToLowerInvariant().Where(char.IsLetterOrDigit));

    public static string CountText(int seed, string unit)
    {
        var value = 1 + seed * 53 % 480;
        return value >= 100 ? $"{value / 10}M {unit}" : $"{value * 10}K {unit}";
    }

    public static Artwork Square(string seed) => PreviewArt.Artwork(seed, 24, 24, 400, 400);
    public static Artwork Wide(string seed) => PreviewArt.Artwork(seed, 32, 18, 640, 360);
    public static Artwork Banner(string seed) => PreviewArt.Artwork(seed, 36, 24, 1080, 720);

    private static IReadOnlyList<T> Pick<T>(IReadOnlyList<T> from, int start, int step, int count) =>
        [.. Enumerable.Range(0, count).Select(it => from[(start + it * step) % from.Count])];

    private void AddAlbum(int artistIndex, int albumIndex, ArtistRef credit)
    {
        var title = AlbumTitles[(artistIndex * 3 + albumIndex) % AlbumTitles.Length];
        var id = "MPREb_" + Slug(title);
        string[] types = ["Album", "Album", "EP", "Single"];
        var type = albumIndex == 2 ? types[(artistIndex + 2) % 4] : "Album";
        var album = new AlbumItem(id, title, "OLAK5uy_" + Slug(title), [credit], $"{2026 - (artistIndex + albumIndex * 3) % 9}", type,
            Square(id), (artistIndex + albumIndex) % 5 == 1);
        albums.Add(album);
        var count = type switch { "Single" => 2, "EP" => 5, _ => 9 + (artistIndex + albumIndex) % 5 };
        IReadOnlyList<Song> tracks = [.. Enumerable.Range(songs.Count, count).Select(index =>
        {
            var guest = ArtistNames[(artistIndex + 5) % ArtistNames.Length];
            IReadOnlyList<ArtistRef> credited = index % 6 == 4 ? [credit, new ArtistRef(guest, "UCbb" + Slug(guest))] : [credit];
            return new Song($"bb{index:00000}", SongTitle(index), credited, new AlbumRef(title, id), 148 + index * 37 % 150,
                album.Artwork, index % 7 == 3, SongKind.Song, CountText(index, "plays"),
                index % 9 == 0 ? LikeStatus.Like : LikeStatus.Indifferent, IsAvailable: index % 41 != 40);
        })];
        tracksByAlbum[id] = tracks;
        songs.AddRange(tracks);
    }

    private static string SongTitle(int index)
    {
        var first = index % FirstWords.Length;
        return $"{FirstWords[first]} {SecondWords[(index / FirstWords.Length + first * 5) % SecondWords.Length]}";
    }
}

/// <summary>Invented covers that need no network: a tiny two-coloured picture with a soft disc, named by its address.</summary>
public static class PreviewArt
{
    private const string Scheme = "boom-preview:art/";

    public static Artwork Artwork(string seed, int width, int height, int shownWidth, int shownHeight) =>
        new([new Thumbnail($"{Scheme}{width}x{height}/{seed}", shownWidth, shownHeight)]);

    /// <summary>The picture's pixels (blue, green, red, alpha), or null for any other address.</summary>
    public static (int Width, int Height, byte[] Pixels)? Draw(string url)
    {
        if (!url.StartsWith(Scheme, StringComparison.Ordinal)) return null;
        var rest = url[Scheme.Length..].Split('/', 2);
        var size = rest[0].Split('x');
        if (rest.Length != 2 || size.Length != 2 || !int.TryParse(size[0], out var width) || !int.TryParse(size[1], out var height)) return null;

        var hash = StableHash(rest[1]);
        var hue = hash % 360 / 360.0;
        var first = Colour(hue, 0.62, 0.92);
        var second = Colour((hue + 0.12 + hash % 7 / 30.0) % 1, 0.75, 0.5);
        var disc = Colour((hue + 0.5) % 1, 0.4, 1);
        var side = Math.Min(width, height) * (0.35 + hash % 5 / 20.0);
        var (centreX, centreY) = (hash % 97 / 97.0 * (width - side) + side / 2, hash / 97 % 89 / 89.0 * (height - side) + side / 2);
        var pixels = new byte[width * height * 4];
        for (var y = 0; y < height; y++)
        {
            for (var x = 0; x < width; x++)
            {
                var along = (x * (double)width + y * (double)height) / (width * width + height * height);
                var cover = 0.75 * Math.Clamp(side / 2 - Math.Sqrt(Math.Pow(x + 0.5 - centreX, 2) + Math.Pow(y + 0.5 - centreY, 2)) + 0.5, 0, 1);
                var at = (y * width + x) * 4;
                for (var part = 0; part < 3; part++)
                {
                    var ground = first[part] + (second[part] - first[part]) * along;
                    pixels[at + 2 - part] = (byte)Math.Round(255 * (ground + (disc[part] - ground) * cover));
                }
                pixels[at + 3] = 255;
            }
        }
        return (width, height, pixels);
    }

    /// <summary>The other apps' preview data has the same, so all draw alike.</summary>
    public static int StableHash(string text)
    {
        var value = 5381L;
        foreach (var rune in text.EnumerateRunes()) value = (value * 33 + rune.Value) & 0x7FFF_FFFF;
        return (int)value;
    }

    private static double[] Colour(double hue, double saturation, double brightness)
    {
        var sector = hue * 6;
        var part = sector - Math.Floor(sector);
        var low = brightness * (1 - saturation);
        var falling = brightness * (1 - saturation * part);
        var rising = brightness * (1 - saturation * (1 - part));
        return ((int)sector % 6) switch
        {
            0 => [brightness, rising, low],
            1 => [falling, brightness, low],
            2 => [low, brightness, rising],
            3 => [low, falling, brightness],
            4 => [rising, low, brightness],
            _ => [brightness, low, falling],
        };
    }
}

/// <summary>Gives a preview something listened to, so that "Recently played" and "My Top 100" have something to show.</summary>
public static class PreviewListening
{
    private static readonly string[] AlbumIds =
        ["MPREb_afterhoursatlas", "MPREb_kodachromeweather", "MPREb_smallhours", "MPREb_tinroofpsalms", "MPREb_fieldnotesforlovers"];

    /// <summary>A fixed moment the plays are counted from, so that their order is the same on every start.</summary>
    private const long Start = 1_800_000_000_000;

    /// <summary>About four dozen songs heard once, the first fourteen of them again 14, 13, … 1 times.</summary>
    public static void Seed(AppServices services, PreviewCatalog catalog)
    {
        IReadOnlyList<Song> songs = [.. AlbumIds.SelectMany(it => catalog.TracksByAlbum[it])];
        services.Listening.Seed(songs, Start - 3_600_000);
        var tick = 0;
        for (var round = 1; round <= 14; round++)
            foreach (var song in songs.Take(15 - round)) services.Listening.Record(song, Start + ++tick * 1000L);
        var recents = new RecentSearches(services.Storage);
        foreach (var words in (string[])["lofi beats to study", "low orbit", "juniper vale"]) recents.Add(words);
    }
}
