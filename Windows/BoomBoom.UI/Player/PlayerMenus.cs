using Windows.ApplicationModel.DataTransfer;

namespace BoomBoom.UI;

/// The "…" of the bar and of Now Playing.
internal static class PlayerMenus
{
    /// A thumb pressed: set, or taken back when it was set already. Signed out, it asks to sign in.
    public static void Rate(UiContext context, LikeStatus rating)
    {
        if (context.Services.Player.Current is not { } song) return;
        if (!context.Services.Session.IsSignedIn) context.Navigator.SignIn();
        else context.Changes.SetLike(song, context.Changes.LikeOf(song) == rating ? LikeStatus.Indifferent : rating);
    }

    /// <param name="fit">What the bar has no room for comes first; null in Now Playing.</param>
    public static MenuFlyout More(UiContext context, PlayerBarFit? fit)
    {
        var menu = new MenuFlyout();
        var player = context.Services.Player;
        if (fit is { } room)
        {
            if (!room.ShuffleAndRepeat)
            {
                menu.Add(player.IsShuffled ? "Turn shuffle off" : "Shuffle", Glyphs.Shuffle, player.ToggleShuffle);
                menu.Add(PlayerWords.Repeat(player.RepeatMode), Glyphs.Repeat, player.CycleRepeatMode);
            }
            if (!room.Lyrics) menu.Add("Lyrics", PlayerGlyphs.Lyrics, () => context.Navigator.ShowPanel(SidePanel.Lyrics));
            if (!room.Like && player.Current is not null)
                menu.Add(player.LikeStatus == LikeStatus.Like ? "Remove like" : "Like", Glyphs.Like,
                    () => Rate(context, LikeStatus.Like));
        }
        if (player.Current is { } song) Song(menu, context, song);

        var sleep = new MenuFlyoutSubItem { Text = "Sleep timer", Icon = Ui.Glyph(PlayerGlyphs.Sleep) };
        Sleep(sleep.Items, player);
        menu.Items.Add(sleep);
        menu.Add("Equaliser", Glyphs.Equalizer, context.Navigator.OpenEqualizer);
        return menu;
    }

    private static void Song(MenuFlyout menu, UiContext context, Song song)
    {
        var player = context.Services.Player;
        var store = context.Downloads;
        menu.Add(context.Changes.LikeOf(song) == LikeStatus.Dislike ? "Remove dislike" : "Dislike", Glyphs.Dislike,
            () => Rate(context, LikeStatus.Dislike));
        menu.Add("Start radio", Glyphs.Radio, () => player.StartRadio(song));
        menu.Add("Save to playlist", Glyphs.Playlist, () => context.Navigator.SaveToPlaylist([song]));
        var state = store.StateOf(song.VideoId);
        if (state is null or DownloadItem.Status.Failed) menu.Add("Download", Glyphs.Download, () => store.Download(song));
        else menu.Add("Remove download", Glyphs.Delete, () => context.Services.Listening.RemoveDownloads([song.VideoId]));
        if (song.Album is { Id: { } albumId } album)
            menu.Add("Go to album", Glyphs.Album,
                () => context.Navigator.OpenEndpoint(new BrowseEndpoint(albumId, PageType: PageType.Album), album.Name));
        if (song.Artists?.FirstOrDefault(it => it.Id is not null) is { } artist)
            menu.Add("Go to artist", Glyphs.Artist,
                () => context.Navigator.OpenEndpoint(new BrowseEndpoint(artist.Id!, PageType: PageType.Artist), artist.Name));
        menu.Add("Copy link", Glyphs.Link, () =>
        {
            var link = new DataPackage();
            link.SetText(new MusicItem.OfSong(song).WebAddress);
            Clipboard.SetContent(link);
            context.Navigator.Notify("Link copied");
        });
        menu.Items.Add(new MenuFlyoutSeparator());
    }

    /// The sleep timer's choices, for the menu and for Now Playing's moon.
    public static void Sleep(IList<MenuFlyoutItemBase> items, PlayerStore player)
    {
        void Add(string text, Func<SleepTimer?> timer)
        {
            var entry = new MenuFlyoutItem { Text = text };
            entry.Click += (_, _) => player.SetSleepTimer(timer());
            items.Add(entry);
        }
        foreach (var minutes in PlayerWords.SleepMinutes)
            Add($"{minutes} minutes", () => new SleepTimer.At(DateTimeOffset.UtcNow.AddMinutes(minutes).ToUnixTimeMilliseconds()));
        Add("End of song", () => new SleepTimer.EndOfSong());
        if (player.SleepTimer is not null) Add("Turn off timer", () => null);
    }
}
