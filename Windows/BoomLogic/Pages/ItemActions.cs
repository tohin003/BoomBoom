using BoomBoom.Core;

namespace BoomBoom.Logic.Pages;

/// <summary>How a clicked song plays, so that clicks behave the same on every page.</summary>
public abstract record PlayContext
{
    private PlayContext() { }

    /// <summary>A lone song (search, Home): it plays with a radio of similar songs.</summary>
    public sealed record Single : PlayContext;

    /// <summary>A song of a list (an album, a playlist, "Top songs"): the list plays from that song.</summary>
    /// <param name="Songs">Asked when a song is clicked, so a list may have grown since its rows were made.</param>
    public sealed record List(Func<IReadOnlyList<Song>> Songs, QueueSource? Source) : PlayContext;
}

/// <summary>What a click, a Play button or a menu entry does with an item. What cannot be fetched is told in a note.</summary>
public sealed class ItemActions(AppServices services, INavigator navigator)
{
    private PlayerStore Player => services.Player;
    private IMusicApi Api => services.Api;

    /// <summary>A click on a row or a card: songs play (from the list, or with their radio); everything else opens.</summary>
    public void Tap(MusicItem item, PlayContext? context = null)
    {
        if (item.AsSong is not { } song)
        {
            navigator.Open(Route.Of(item)!);
            return;
        }
        if (!song.IsAvailable) return;
        if (context is PlayContext.List list)
        {
            var songs = list.Songs();
            var index = IndexOf(songs, it => it.VideoId == song.VideoId && it.SetVideoId == song.SetVideoId)
                ?? IndexOf(songs, it => it.VideoId == song.VideoId);
            if (index is { } at)
            {
                Player.Play(songs, at, list.Source);
                return;
            }
        }
        Player.Play(song);
    }

    /// <summary>The Play button of a card or a menu: the song, the album, the playlist, or the artist's radio.</summary>
    public void Play(MusicItem item, bool shuffled = false)
    {
        if (item.AsSong is { } song) Player.Play(song);
        else Run(() => PlayAsync(item, shuffled));
    }

    /// <summary>Plays a list from the start, or shuffled.</summary>
    public void PlayList(IReadOnlyList<Song> songs, bool shuffled, QueueSource? source)
    {
        IReadOnlyList<Song> playable = [.. songs.Where(it => it.IsAvailable)];
        if (playable.Count == 0) return;
        Player.Play(playable, shuffled ? Random.Shared.Next(playable.Count) : 0, source, shuffled);
    }

    /// <summary>Songs like this one, or like this album, playlist or artist.</summary>
    public void StartRadio(MusicItem item)
    {
        var source = new QueueSource(QueueSourceKind.Radio, "Radio", item.Title);
        switch (item)
        {
            case MusicItem.OfSong it:
                Player.StartRadio(it.Song);
                break;
            case MusicItem.OfAlbum { Album.PlaylistId: { } id }:
                Player.Play(new WatchEndpoint(PlaylistId: "RDAMPL" + id), source);
                break;
            case MusicItem.OfAlbum it:
                Run(async () =>
                {
                    if ((await Api.AlbumAsync(it.Album.Id)).Tracks is [var first, ..]) Player.StartRadio(first);
                });
                break;
            case MusicItem.OfPlaylist it:
                Player.Play(new WatchEndpoint(PlaylistId: "RDAMPL" + PlaylistIndex.Plain(it.Playlist.Id)), source);
                break;
            case MusicItem.OfArtist it:
                Run(async () =>
                {
                    var page = await Api.ArtistAsync(it.Artist.Id);
                    if ((page.Radio ?? page.Shuffle) is { } radio) Player.Play(radio, source);
                });
                break;
        }
    }

    /// <summary>"Play next" and "Add to queue": a song at once, an album's or playlist's songs once loaded.</summary>
    public void Enqueue(IReadOnlyList<MusicItem> items, bool next) => Run(async () =>
    {
        var songs = await SongsOfAsync(items);
        if (songs.Count == 0) return;
        if (next) Player.PlayNext(songs);
        else Player.AddToQueue(songs);
    });

    public void SaveToPlaylist(IReadOnlyList<MusicItem> items) => Run(async () =>
    {
        var songs = await SongsOfAsync(items);
        if (songs.Count > 0) navigator.SaveToPlaylist(songs);
    });

    /// <summary>The songs the items stand for: themselves, or those of their album, playlist or artist's "Top songs".</summary>
    private async Task<IReadOnlyList<Song>> SongsOfAsync(IReadOnlyList<MusicItem> items)
    {
        var songs = new List<Song>();
        foreach (var item in items)
        {
            songs.AddRange(item switch
            {
                MusicItem.OfSong it => [it.Song],
                MusicItem.OfAlbum it => (await Api.AlbumAsync(it.Album.Id)).Tracks,
                MusicItem.OfPlaylist it => (await Api.PlaylistAsync(it.Playlist.Id)).Tracks,
                _ => TopSongs(await Api.ArtistAsync(item.AsArtist!.Id)),
            });
        }
        return songs;
    }

    public static QueueSource SourceOf(AlbumItem album) =>
        new(QueueSourceKind.Album, "Album", album.Title, new BrowseEndpoint(album.Id, PageType: PageType.Album));

    public static QueueSource SourceOf(PlaylistItem playlist) =>
        new(QueueSourceKind.Playlist, "Playlist", playlist.Title, new BrowseEndpoint(playlist.Id, PageType: PageType.Playlist));

    public static QueueSource SourceOf(ArtistItem artist) =>
        new(QueueSourceKind.Artist, "Artist", artist.Name, new BrowseEndpoint(artist.Id, PageType: PageType.Artist));

    private async Task PlayAsync(MusicItem item, bool shuffled)
    {
        switch (item)
        {
            case MusicItem.OfAlbum it:
                var album = await Api.AlbumAsync(it.Album.Id);
                PlayList(album.Tracks, shuffled, SourceOf(album.Album));
                break;
            case MusicItem.OfPlaylist it:
                var playlist = await Api.PlaylistAsync(it.Playlist.Id);
                PlayList(playlist.Tracks, shuffled, SourceOf(playlist.Playlist));
                break;
            case MusicItem.OfArtist it:
                var artist = await Api.ArtistAsync(it.Artist.Id);
                var source = SourceOf(it.Artist);
                if ((shuffled ? artist.Shuffle ?? artist.Radio : artist.Radio ?? artist.Shuffle) is { } endpoint)
                    Player.Play(endpoint, source, shuffled ? true : null);
                else
                    PlayList(TopSongs(artist), shuffled, source);
                break;
        }
    }

    private static IReadOnlyList<Song> TopSongs(ArtistPage page) =>
        [.. page.Shelves.FirstOrDefault(it => it.Layout == ShelfLayout.List)?.Items.Select(it => it.AsSong).OfType<Song>() ?? []];

    private static int? IndexOf(IReadOnlyList<Song> songs, Func<Song, bool> isIt)
    {
        for (var i = 0; i < songs.Count; i++) if (isIt(songs[i])) return i;
        return null;
    }

    private async void Run(Func<Task> work)
    {
        try
        {
            await work();
        }
        catch (Exception error)
        {
            if (error is not OperationCanceledException) navigator.Notify(Loading.UserMessage(error));
        }
    }
}
