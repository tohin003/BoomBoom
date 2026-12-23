namespace BoomBoom.UI;

/// What the two Downloads pages ask before anything goes.
internal static class DownloadRemovals
{
    /// Puts the removal of the chosen songs, which asks first, in place of the menu's own, which does not.
    public static void AddTo(MenuFlyout menu, UiContext context, FrameworkElement from, IReadOnlyList<Song> chosen)
    {
        if (menu.Items.LastOrDefault() is MenuFlyoutItem { Text: "Remove download" } plain) menu.Items.Remove(plain);
        else menu.Items.Add(new MenuFlyoutSeparator());
        menu.Add(chosen.Count == 1 ? "Remove download" : $"Remove {chosen.Count} downloads", Glyphs.Delete,
            () => _ = SongsAsync(context, from, chosen), "menu.removeDownload");
    }

    private static async Task SongsAsync(UiContext context, FrameworkElement from, IReadOnlyList<Song> songs)
    {
        var ids = songs.Select(it => it.VideoId).ToHashSet();
        var freed = TopProgress.Size(DownloadsLogic.FreedBytes(ids, context.Downloads.State.Value));
        if (await PlaylistDialogs.ConfirmAsync(from,
            songs.Count == 1 ? $"Remove “{songs[0].Title}” from downloads?" : $"Remove {songs.Count} songs from downloads?",
            $"This frees {freed}. They can be downloaded again later.", "Remove"))
            context.Services.Listening.RemoveDownloads(ids);
    }

    /// True when it was removed.
    public static async Task<bool> CollectionAsync(UiContext context, FrameworkElement from, DownloadCollection collection)
    {
        var freed = TopProgress.Size(DownloadsLogic.FreedByCollection(collection.Id, context.Downloads.State.Value));
        if (!await PlaylistDialogs.ConfirmAsync(from, $"Remove “{collection.Title}” from downloads?",
            $"This frees {freed}. Songs you also downloaded on their own, or that another download holds, stay.", "Remove download"))
            return false;
        context.Services.RemoveDownloadedCollection(collection.Id);
        return true;
    }

    /// Asked twice, as on the Mac: nothing brings them back but downloading them again.
    public static async Task AllAsync(UiContext context, FrameworkElement from)
    {
        if (!await PlaylistDialogs.ConfirmAsync(from, "Remove all downloads?",
            "Every downloaded song, album and playlist leaves this PC.", "Remove all")) return;
        var state = context.Downloads.State.Value;
        if (await PlaylistDialogs.ConfirmAsync(from, "Remove every download?",
            $"All {DownloadsLogic.Songs(state.Items.Count)} leave this PC, freeing {TopProgress.Size(state.TotalBytes)}. "
            + "Getting them back means downloading them again.", "Remove all"))
            context.Services.RemoveAllDownloads();
    }
}
