namespace BoomBoom.UI;

public sealed partial class PlaylistPageView : BoomPage
{
    private readonly string id;
    private readonly PlaylistModel model;
    private readonly PlaylistEditing editing;
    private readonly PageState state = new("playlist");
    private readonly CollectionHeader header = new("playlist");
    private readonly SongTable table;
    private readonly StackPanel footer = new() { Spacing = Theme.ShelfSpacing };
    private readonly StackPanel shelves = new() { Spacing = Theme.ShelfSpacing };
    private readonly TextBlock empty = Ui.Secondary("This playlist is empty");
    private readonly MoreRow more;
    private readonly Button save;
    private readonly Button edit;
    private readonly Button delete;
    private PlaylistPage? shown;
    private PlaylistPage? filled;
    private int saved;
    private bool isShown;

    public PlaylistPageView(UiContext context, Route.Playlist route) : base(context, route)
    {
        id = route.Id;
        model = new PlaylistModel(route.Id, context.Services.Api, context.Navigator.Notify);
        editing = PlaylistEditing.Of(context.Services);
        saved = editing.SavedIn(id);
        table = new SongTable(context, "playlist", new SongTableOptions(
            Source: () => shown is null ? null : ItemActions.SourceOf(shown.Playlist), AddToMenu: AddToMenu));
        table.Header = header;
        more = new MoreRow("playlist", model.LoadMore);
        empty.HorizontalAlignment = HorizontalAlignment.Center;
        empty.Id("playlist.Empty");
        footer.Children.Add(empty);
        footer.Children.Add(more);
        footer.Children.Add(shelves);
        table.Footer = footer;
        table.WhenNear(() => (model.State.Value as LoadState<Paged<PlaylistPage>>.Loaded)?.Value.More ?? new MoreState.End(), model.LoadMore);

        var play = Ui.Pill("Play", Glyphs.Play, () => Play(false), isAccent: true).Id("playlist.Play");
        var shuffle = Ui.Pill("Shuffle", Glyphs.Shuffle, () => Play(true)).Id("playlist.Shuffle");
        save = Ui.Icon(Glyphs.Add, "Save to library", model.ToggleSaved).Id("playlist.Save");
        edit = Ui.Icon("\uE70F", "Edit playlist", () => { }).Id("playlist.Edit");
        edit.Click += (_, _) => { if (shown is not null) _ = PlaylistDialogs.EditAsync(context, this, shown.Playlist, shown.Description); };
        delete = Ui.Icon(Glyphs.Delete, "Delete playlist", () => { }).Id("playlist.Delete");
        delete.Click += (_, _) => { if (shown is not null) _ = PlaylistDialogs.DeleteAsync(context, this, shown.Playlist); };
        var options = Ui.Icon(Glyphs.More, "More actions", () => { });
        options.Click += (_, _) =>
        {
            if (shown is not null) ItemMenus.For(new MusicItem.OfPlaylist(shown.Playlist), context).ShowAt(options);
        };
        var download = new CollectionDownloadButton(context, "playlist", CollectionKind.Playlist, route.Id,
            () => shown is null ? null : new(DownloadCollector.EntryOf(shown), shown.Tracks, shown.Continuation), header.Say);
        foreach (var button in new UIElement[] { play, shuffle, download, save, edit, delete, options }) header.Buttons.Children.Add(button);

        Content = state;
        this.Follow(model.State, _ => Show());
        this.Follow(model.Saved, toggle =>
        {
            save.Content = Ui.Glyph(toggle.IsOn ? Glyphs.Downloaded : Glyphs.Add);
            save.Named(toggle.IsOn ? "Remove from library" : "Save to library");
        });
        this.Follow(editing.State, _ => OnEdits());
    }

    public override void Shown()
    {
        isShown = true;
        if (editing.IsDeleted(id)) Context.Navigator.Back();
        else model.LoadIfNeeded();
    }

    public override void Hidden() => isShown = false;
    public override void Reload() => _ = model.LoadAsync();

    private void OnEdits()
    {
        // Only for a change in this very playlist: reading a long one again loses the listener's place.
        if (editing.SavedIn(id) != saved)
        {
            saved = editing.SavedIn(id);
            if (model.State.Value.IsLoaded) _ = model.LoadAsync();
        }
        if (isShown && editing.IsDeleted(id))
        {
            isShown = false;
            Context.Navigator.Back();
            return;
        }
        filled = null;
        Show();
    }

    private void Play(bool shuffled)
    {
        if (shown is not null) Context.Actions.PlayList(Tracks(shown), shuffled, ItemActions.SourceOf(shown.Playlist));
    }

    private IReadOnlyList<Song> Tracks(PlaylistPage page)
    {
        var removed = editing.State.Value.Removed;
        return removed.Count == 0 ? page.Tracks
            : [.. page.Tracks.Where(it => !removed.Contains(PlaylistEditing.KeyOf(page.Playlist.Id, it)))];
    }

    private static bool IsOwn(PlaylistPage page) => page.IsEditable && PlaylistIndex.Plain(page.Playlist.Id) != "LM";

    private void AddToMenu(MenuFlyout menu, IReadOnlyList<Song> songs)
    {
        if (shown is not { } page || !IsOwn(page) || !songs.Any(it => it.SetVideoId is not null)) return;
        menu.Items.Add(new MenuFlyoutSeparator());
        menu.Add("Remove from playlist", Glyphs.Delete,
            () => _ = editing.RemoveAsync(page.Playlist.Id, songs, Context.Navigator.Notify), "menu.remove");
    }

    private void Show()
    {
        switch (model.State.Value)
        {
            case LoadState<Paged<PlaylistPage>>.Failed failed:
                state.Failed(failed.Message, model.Retry);
                break;
            case LoadState<Paged<PlaylistPage>>.Loaded loaded:
                Fill(loaded.Value.Content);
                more.Show(loaded.Value.More);
                empty.Visibility = Tracks(loaded.Value.Content).Count == 0 && loaded.Value.More is MoreState.End
                    ? Visibility.Visible : Visibility.Collapsed;
                state.Show(table);
                break;
            default:
                state.Loading();
                break;
        }
    }

    private void Fill(PlaylistPage page)
    {
        if (ReferenceEquals(filled, page)) return;
        // Only more songs: the header and the shelves stay as they are.
        var isSame = filled is not null && shown is not null && shown.Playlist == page.Playlist
            && ReferenceEquals(shown.Shelves, page.Shelves);
        (shown, filled) = (page, page);
        table.Show([.. Tracks(page)]);
        if (isSame) return;
        header.Show(page.Playlist.Artwork, editing.Title(page.Playlist),
            page.AuthorName is { Length: > 0 } author ? [(author, (Action?)null)] : [], page.StatsText, page.Description);
        var own = IsOwn(page);
        edit.Visibility = delete.Visibility = own ? Visibility.Visible : Visibility.Collapsed;
        save.Visibility = own || PlaylistIndex.Plain(page.Playlist.Id) == "LM" ? Visibility.Collapsed : Visibility.Visible;
        shelves.Children.Clear();
        foreach (var shelf in page.Shelves)
        {
            var view = new ShelfView(Context);
            view.Show(shelf);
            shelves.Children.Add(view);
        }
    }
}
