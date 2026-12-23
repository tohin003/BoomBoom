using System.Globalization;
using BoomBoom.Core;

namespace BoomBoom.Logic.Pages;

/// <summary>The words and marks a row or a card shows for an item.</summary>
public static class ItemTexts
{
    extension(MusicItem item)
    {
        /// <summary>Music videos have wide pictures.</summary>
        public bool IsVideo => item.AsSong?.Kind == SongKind.Video;
        public bool IsExplicit => item.AsSong?.IsExplicit ?? item.AsAlbum?.IsExplicit ?? false;
        public bool IsAvailable => item.AsSong?.IsAvailable ?? true;

        /// <summary>"song", "album", "artist" or "playlist": the end of a row's or card's AutomationId.</summary>
        public string KindName => item switch
        {
            MusicItem.OfSong => "song",
            MusicItem.OfAlbum => "album",
            MusicItem.OfArtist => "artist",
            _ => "playlist",
        };

        /// <summary>The second line. Among items of one kind the kind is left out, where something else is known.</summary>
        public string SecondLine(bool showsKind)
        {
            if (item.AsArtist is { } artist && !showsKind) return artist.DetailText ?? "";
            var word = KindWord(item) + " • ";
            return showsKind || !item.Subtitle.StartsWith(word, StringComparison.Ordinal) ? item.Subtitle : item.Subtitle[word.Length..];
        }

        /// <summary>The item's page on the web.</summary>
        public string WebAddress => item switch
        {
            MusicItem.OfSong it => "https://music.youtube.com/watch?v=" + it.Song.VideoId,
            MusicItem.OfAlbum it => "https://music.youtube.com/browse/" + it.Album.Id,
            MusicItem.OfPlaylist it => "https://music.youtube.com/playlist?list=" + PlaylistIndex.Plain(it.Playlist.Id),
            _ => "https://music.youtube.com/channel/" + item.AsArtist!.Id,
        };
    }

    /// <summary>Whether no item needs to say what it is. Albums, singles and EPs are one kind.</summary>
    public static bool AreOneKind(IReadOnlyList<MusicItem> items) =>
        items.Select(it => it is MusicItem.OfAlbum ? "Album" : KindWord(it)).Distinct().Count() <= 1;

    /// <summary>Whether this is what plays: the song itself, or the album or playlist it plays from.</summary>
    public static bool IsPlayingFrom(this PlayerState player, MusicItem item) => player.Current is { } current && item switch
    {
        MusicItem.OfSong it => current.VideoId == it.Song.VideoId,
        MusicItem.OfAlbum it => player.Source?.Endpoint?.BrowseId == it.Album.Id,
        MusicItem.OfPlaylist it => player.Source?.Endpoint is { } source
            && DownloadCollector.Key(source.BrowseId) == DownloadCollector.Key(it.Playlist.Id),
        _ => false,
    };

    /// <summary>Seconds as "3:45" or "1:02:03".</summary>
    public static string Time(double seconds)
    {
        if (!double.IsFinite(seconds) || seconds < 0) return "0:00";
        var time = TimeSpan.FromSeconds(Math.Floor(Math.Min(seconds, 86400 * 365)));
        return time.TotalHours >= 1
            ? string.Create(CultureInfo.InvariantCulture, $"{(int)time.TotalHours}:{time.Minutes:00}:{time.Seconds:00}")
            : string.Create(CultureInfo.InvariantCulture, $"{time.Minutes}:{time.Seconds:00}");
    }

    /// <summary>The service sends most of a shelf's upper lines in capitals ("START RADIO FROM A SONG").</summary>
    public static string SentenceCased(string text) =>
        text.Length == 0 || text != text.ToUpperInvariant() ? text : text[..1] + text[1..].ToLowerInvariant();

    private static string KindWord(MusicItem item) => item switch
    {
        MusicItem.OfSong it => it.Song.Kind switch { SongKind.Video => "Video", SongKind.Episode => "Episode", _ => "Song" },
        MusicItem.OfAlbum it => it.Album.TypeText ?? "Album",
        MusicItem.OfArtist => "Artist",
        _ => "Playlist",
    };
}
