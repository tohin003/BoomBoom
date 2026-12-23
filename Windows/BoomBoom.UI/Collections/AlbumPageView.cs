namespace BoomBoom.UI;

public sealed partial class AlbumPageView : BoomPage
{
    private readonly AlbumModel model;
    private readonly PageState state = new("album");
    private readonly CollectionHeader header = new("album");
    private readonly SongTable table;
    private readonly StackPanel shelves = new() { Spacing = Theme.ShelfSpacing, Margin = new Thickness(0, Theme.ShelfSpacing, 0, 0) };
    private readonly Button save;
    private AlbumPage? shown;

    public AlbumPageView(UiContext context, Route.Album route) : base(context, route)
    {
        model = new AlbumModel(route.Id, context.Services.Api, context.Navigator.Notify);
        table = new SongTable(context, "album", new SongTableOptions(Numbered: true,
            Source: () => shown is null ? null : ItemActions.SourceOf(shown.Album))) { Header = header, Footer = shelves };
        var play = Ui.Pill("Play", Glyphs.Play, () => Play(false), isAccent: true).Id("album.Play");
        var shuffle = Ui.Pill("Shuffle", Glyphs.Shuffle, () => Play(true)).Id("album.Shuffle");
        save = Ui.Icon(Glyphs.Add, "Save to library", model.ToggleLibrary).Id("album.Save");
        var more = Ui.Icon(Glyphs.More, "More actions", () => { });
        more.Click += (_, _) =>
        {
            if (shown is not null) ItemMenus.For(new MusicItem.OfAlbum(shown.Album), context).ShowAt(more);
        };
        var download = new CollectionDownloadButton(context, "album", CollectionKind.Album, route.Id,
            () => shown is null ? null : new(DownloadCollector.EntryOf(shown), shown.Tracks, null), header.Say);
        foreach (var button in new UIElement[] { play, shuffle, download, save, more }) header.Buttons.Children.Add(button);
        Content = state;
        this.Follow(model.State, Show);
        this.Follow(model.Library, saved =>
        {
            save.Content = Ui.Glyph(saved.IsOn ? Glyphs.Downloaded : Glyphs.Add);
            save.Named(saved.IsOn ? "Remove from library" : "Save to library");
            save.Visibility = model.CanToggle ? Visibility.Visible : Visibility.Collapsed;
        });
    }

    public override void Shown() => model.LoadIfNeeded();
    public override void Reload() => _ = model.LoadAsync();

    private void Play(bool shuffled)
    {
        if (shown is not null) Context.Actions.PlayList(shown.Tracks, shuffled, ItemActions.SourceOf(shown.Album));
    }

    private void Show(LoadState<AlbumPage> now)
    {
        switch (now)
        {
            case LoadState<AlbumPage>.Failed failed:
                state.Failed(failed.Message, model.Retry);
                break;
            case LoadState<AlbumPage>.Loaded loaded:
                if (!ReferenceEquals(shown, loaded.Value)) Fill(loaded.Value);
                state.Show(table);
                break;
            default:
                state.Loading();
                break;
        }
    }

    private void Fill(AlbumPage page)
    {
        shown = page;
        var album = page.Album;
        header.Show(album.Artwork, album.Title,
            [.. album.Artists.Select(it => (it.Name, it.Id is null ? (Action?)null : () =>
                Context.Navigator.OpenEndpoint(new BrowseEndpoint(it.Id, PageType: PageType.Artist), it.Name)))],
            string.Join(" • ", new[] { album.TypeText ?? "Album", album.Year, page.StatsText }.Where(it => !string.IsNullOrEmpty(it))),
            page.Description);
        save.Visibility = model.CanToggle ? Visibility.Visible : Visibility.Collapsed;
        table.Show([.. page.Tracks]);
        shelves.Children.Clear();
        foreach (var shelf in page.Shelves)
        {
            var view = new ShelfView(Context);
            view.Show(shelf);
            shelves.Children.Add(view);
        }
        if (page.Tracks.Count == 0) shelves.Children.Insert(0, Ui.Secondary("This album has no songs").Id("album.Empty"));
    }
}
