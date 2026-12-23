using Windows.ApplicationModel.DataTransfer;

namespace BoomBoom.UI.Design;

/// What can be done with a song, an album, an artist or a playlist, in the Mac's words and order.
public static class ItemMenus
{
    /// <param name="selection">Several selected songs: the menu is then about all of them.</param>
    public static MenuFlyout For(MusicItem item, UiContext context, IReadOnlyList<Song>? selection = null)
    {
        var menu = new MenuFlyout();
        if (selection is { Count: > 1 }) ForSelection(menu, context, selection);
        else ForOne(menu, item, context);
        return menu;
    }

    /// The menu under the pointer, by the right button, a long press or the menu key.
    public static void OpensMenu(this FrameworkElement view, Func<MenuFlyout?> make) => view.ContextRequested += (_, request) =>
    {
        if (make() is not { } menu) return;
        request.Handled = true;
        if (request.TryGetPosition(view, out var point)) menu.ShowAt(view, point);
        else menu.ShowAt(view);
    };

    public static void Add(this MenuFlyout menu, string text, string glyph, Action action, string? id = null) =>
        menu.Items.Add(Entry(text, glyph, action, id));

    private static MenuFlyoutItem Entry(string text, string? glyph, Action action, string? id = null)
    {
        var entry = new MenuFlyoutItem { Text = text };
        if (glyph is not null) entry.Icon = Ui.Glyph(glyph);
        if (id is not null) entry.Id(id);
        entry.Click += (_, _) => action();
        return entry;
    }

    private static void ForSelection(MenuFlyout menu, UiContext context, IReadOnlyList<Song> songs)
    {
        IReadOnlyList<MusicItem> items = [.. songs.Select(it => new MusicItem.OfSong(it))];
        menu.Add("Play next", Glyphs.Next, () => context.Actions.Enqueue(items, next: true));
        menu.Add("Add to queue", Glyphs.AddTo, () => context.Actions.Enqueue(items, next: false));
        menu.Add("Download", Glyphs.Download, () =>
        {
            foreach (var song in songs.Where(it => it.IsAvailable)) context.Downloads.Download(song);
        });
        menu.Items.Add(new MenuFlyoutSeparator());
        menu.Add("Save to playlist", Glyphs.Playlist, () => context.Navigator.SaveToPlaylist(songs));
    }

    private static void ForOne(MenuFlyout menu, MusicItem item, UiContext context)
    {
        var (actions, song) = (context.Actions, item.AsSong);
        if (item.IsAvailable)
        {
            menu.Add("Play", Glyphs.Play, () => actions.Play(item), "menu.play");
            if (song is null) menu.Add("Shuffle", Glyphs.Shuffle, () => actions.Play(item, shuffled: true));
            menu.Add("Play next", Glyphs.Next, () => actions.Enqueue([item], next: true), "menu.next");
            menu.Add("Add to queue", Glyphs.AddTo, () => actions.Enqueue([item], next: false), "menu.queue");
        }
        var removal = Downloads(menu, item, context);

        menu.Items.Add(new MenuFlyoutSeparator());
        menu.Add("Start radio", Glyphs.Radio, () => actions.StartRadio(item));
        if (item.AsArtist is null) menu.Add("Save to playlist", Glyphs.Playlist, () => actions.SaveToPlaylist([item]));
        if (song is not null)
        {
            var changes = context.Changes;
            if (changes.IsInLibrary(song) is { } isIn)
                menu.Add(isIn ? "Remove from library" : "Add to library", isIn ? Glyphs.Remove : Glyphs.Add, () => changes.SwitchLibrary(song));
            var isLiked = changes.LikeOf(song) == LikeStatus.Like;
            menu.Add(isLiked ? "Remove like" : "Like", Glyphs.Like, () =>
            {
                if (context.Services.Session.IsSignedIn) changes.SetLike(song, isLiked ? LikeStatus.Indifferent : LikeStatus.Like);
                else context.Navigator.SignIn();
            });
        }

        menu.Items.Add(new MenuFlyoutSeparator());
        if (song?.Album is { Id: { } albumId } album)
            menu.Add("Go to album", Glyphs.Album, () => context.Navigator.OpenEndpoint(new BrowseEndpoint(albumId, PageType: PageType.Album), album.Name));
        void GoTo(ArtistRef artist) =>
            context.Navigator.OpenEndpoint(new BrowseEndpoint(artist.Id!, PageType: PageType.Artist), artist.Name);
        IReadOnlyList<ArtistRef> artists = [.. (song?.Artists ?? item.AsAlbum?.Artists ?? []).Where(it => it.Id is not null)];
        if (artists.Count == 1) menu.Add("Go to artist", Glyphs.Artist, () => GoTo(artists[0]));
        else if (artists.Count > 1)
        {
            var several = new MenuFlyoutSubItem { Text = "Go to artist", Icon = Ui.Glyph(Glyphs.Artist) };
            foreach (var artist in artists) several.Items.Add(Entry(artist.Name, null, () => GoTo(artist)));
            menu.Items.Add(several);
        }
        menu.Add("Copy link", Glyphs.Link, () =>
        {
            var link = new DataPackage();
            link.SetText(item.WebAddress);
            Clipboard.SetContent(link);
            context.Navigator.Notify("Link copied");
        });

        if (removal is null) return;
        menu.Items.Add(new MenuFlyoutSeparator());
        menu.Add("Remove download", Glyphs.Delete, removal);
    }

    /// Adds what can be done to get it; gives back what takes it away, when there is something to take away.
    private static Action? Downloads(MenuFlyout menu, MusicItem item, UiContext context)
    {
        var store = context.Downloads;
        if (item.AsSong is { } song)
        {
            var state = store.StateOf(song.VideoId);
            if (song.IsAvailable && state is null) menu.Add("Download", Glyphs.Download, () => store.Download(song), "menu.download");
            if (state is DownloadItem.Status.Failed) menu.Add("Try the download again", Glyphs.Refresh, () => store.Download(song));
            return state is null ? null : () => context.Services.Listening.RemoveDownloads([song.VideoId]);
        }
        var (kind, id) = item switch
        {
            MusicItem.OfAlbum it => (CollectionKind.Album, it.Album.Id),
            MusicItem.OfPlaylist it => (CollectionKind.Playlist, it.Playlist.Id),
            _ => default((CollectionKind, string?)),
        };
        if (id is null) return null;
        var collector = context.Collector;
        if (collector.IsCollecting(id))
        {
            menu.Add("Stop downloading", Glyphs.Close, () => collector.Cancel(id));
            return null;
        }
        var key = DownloadCollector.Key(id);
        if (store.Collections.Any(it => it.Id == key)) return () => store.RemoveCollection(key);
        menu.Add("Download", Glyphs.Download, () => collector.Download(kind, id), "menu.download");
        return null;
    }
}
