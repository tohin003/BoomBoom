namespace BoomBoom.UI;

/// One section of the Library: the playlists, albums, artists and subscriptions as covers or rows, the songs as a table.
public sealed partial class LibraryPageView : BoomPage
{
    private const string GridKey = "library.showsGrid";

    private readonly LibrarySection section;
    private readonly string name;
    private readonly LibraryModel model;
    private readonly PlaylistEditing editing;
    private readonly Grid root = new();
    private readonly PageState state;
    private readonly StackPanel header = new() { Spacing = 12, Margin = new Thickness(Theme.Margin, 0, Theme.Margin, 0) };
    private readonly Button? layout;
    private readonly MoreRow more;
    private readonly LibraryItems items;
    private readonly ItemRow? liked;
    private readonly TextBlock empty;
    private readonly SongTable? table;
    private readonly ScrollViewer? list;
    private readonly UIElement signedOut;
    private int saved;
    private bool isShown;

    public LibraryPageView(UiContext context, Route.Library route) : base(context, route)
    {
        section = route.Section;
        name = route.Name;
        model = new LibraryModel(section, context.Services.Api);
        editing = PlaylistEditing.Of(context.Services);
        saved = editing.State.Value.Saved;
        state = new PageState(name);
        more = new MoreRow(name, model.LoadMore);
        items = new LibraryItems(context, MenuFor);
        empty = Ui.Secondary(EmptyMessage()).Id($"{name}.Empty");
        empty.TextWrapping = TextWrapping.Wrap;
        empty.Margin = new Thickness(Theme.Margin, 40, Theme.Margin, 40);
        empty.HorizontalAlignment = HorizontalAlignment.Center;
        signedOut = SignedOutView.Make(context, name, "Sign in to see your library",
            "Your playlists, liked songs, albums and artists come from your own account. Sign in to see them here.");

        var bar = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 8 };
        header.Children.Add(Ui.Title(Pages.Title(route)).Id($"{name}.Title"));
        header.Children.Add(bar);
        if (section == LibrarySection.Playlists)
        {
            bar.Children.Add(Ui.Pill("New playlist", Glyphs.Add, () => _ = PlaylistDialogs.NewAsync(context, this, [])).Id($"{name}.New"));
        }
        if (section != LibrarySection.Songs)
        {
            layout = Ui.Icon(Glyphs.Playlist, "Show as list", () =>
            {
                context.Services.Storage.Set(GridKey, !ShowsGrid);
                Show();
            }).Id($"{name}.Layout");
            bar.Children.Add(layout);
        }

        if (section == LibrarySection.Songs)
        {
            table = new SongTable(context, name, new SongTableOptions(Source: () => new QueueSource(QueueSourceKind.Library, "Library", "Songs")))
            {
                Header = header, Footer = more,
            };
            table.WhenNear(Next, model.LoadMore);
        }
        else
        {
            var page = new StackPanel { Padding = new Thickness(0, Theme.Margin, 0, BottomRoom), Spacing = 12, Children = { header } };
            if (section == LibrarySection.Playlists)
            {
                liked = new ItemRow(context) { Margin = new Thickness(Theme.Margin - 8, 0, Theme.Margin - 8, 0) };
                liked.Show(new MusicItem.OfPlaylist(new PlaylistItem("LM", "Liked music", "Auto playlist")), new RowOptions());
                liked.Id($"{name}.Liked");
                page.Children.Add(liked);
            }
            page.Children.Add(items);
            page.Children.Add(empty);
            page.Children.Add(more);
            list = new ScrollViewer { Content = page, VerticalScrollBarVisibility = ScrollBarVisibility.Auto }.Id($"{name}.List");
            MoreRow.WhenNear(list, page, Next, model.LoadMore);
        }

        root.Children.Add(state);
        Content = root;
        this.Follow(model.State, _ => Show());
        this.Follow(context.Services.Session.State, _ => Sync());
        this.Follow(context.Services.Listening.State, _ => Show());
        this.Follow(editing.State, edits =>
        {
            if (edits.Saved != saved)
            {
                saved = edits.Saved;
                if (model.State.Value.IsLoaded) _ = model.RefreshAsync();
            }
            Show();
        });
    }

    public override void Shown()
    {
        isShown = true;
        Sync();
    }

    public override void Hidden() => isShown = false;

    public override void Reload()
    {
        if (!Context.Services.Session.IsSignedIn) return;
        if (model.State.Value.IsLoaded) _ = model.RefreshAsync();
        else model.Retry();
    }

    private bool ShowsGrid => Context.Services.Storage.GetBoolean(GridKey) ?? true;
    private MoreState Next() => (model.State.Value as LoadState<LibraryContent>.Loaded)?.Value.More ?? new MoreState.End();

    private void Sync()
    {
        var session = Context.Services.Session;
        model.Sync(session.Revision);
        if (session.IsSignedIn && isShown) model.LoadIfNeeded();
        Show();
    }

    private void Show()
    {
        if (!Context.Services.Session.IsSignedIn)
        {
            state.Show(signedOut);
            return;
        }
        switch (model.State.Value)
        {
            case LoadState<LibraryContent>.Failed failed:
                state.Failed(failed.Message, model.Retry);
                break;
            case LoadState<LibraryContent>.Loaded loaded:
                Fill(loaded.Value.Hiding([.. Context.Services.Listening.State.Value.SharedPlaylists, .. editing.State.Value.Deleted]));
                break;
            default:
                state.Loading();
                break;
        }
    }

    private void Fill(LibraryContent now)
    {
        more.Show(now.More);
        // A new name shows at once.
        IReadOnlyList<MusicItem> shown = [.. now.Items.Select(it => it.AsPlaylist is { } playlist && editing.Title(playlist) != playlist.Title
            ? new MusicItem.OfPlaylist(playlist with { Title = editing.Title(playlist) }) : it)];
        if (table is not null)
        {
            table.Show([.. now.Songs]);
            // The songs are the page's own list; its empty words stand under the header.
            table.Footer = now.Items.Count == 0 && now.More is MoreState.End ? empty : more;
            state.Show(table);
            return;
        }
        var grid = ShowsGrid;
        layout!.Content = Ui.Glyph(grid ? "\uE8FD" : "\uF0E2");
        layout.Named(grid ? "Show as list" : "Show as grid");
        items.Show(shown, grid, section == LibrarySection.Albums);
        empty.Visibility = shown.Count == 0 && now.More is MoreState.End ? Visibility.Visible : Visibility.Collapsed;
        state.Show(list!);
    }

    /// The listener's own playlists can be edited and deleted from here.
    private Action<MenuFlyout>? MenuFor(MusicItem item)
    {
        if (section != LibrarySection.Playlists || item.AsPlaylist is not { } playlist
            || !PlaylistIndex.Plain(playlist.Id).StartsWith("PL", StringComparison.Ordinal)) return null;
        return menu =>
        {
            menu.Items.Add(new MenuFlyoutSeparator());
            menu.Add("Edit playlist", "\uE70F", () => _ = PlaylistDialogs.EditAsync(Context, this, playlist, null), "menu.edit");
            menu.Add("Delete playlist", Glyphs.Delete, () => _ = PlaylistDialogs.DeleteAsync(Context, this, playlist), "menu.delete");
        };
    }

    private string EmptyMessage() => section switch
    {
        LibrarySection.Playlists => "No playlists yet. Playlists you make or save show up here.",
        LibrarySection.Songs => "No songs yet. Songs you add to your library show up here.",
        LibrarySection.Albums => "No albums yet. Albums you add to your library show up here.",
        LibrarySection.Artists => "No artists yet. Artists you follow show up here.",
        _ => "No subscriptions yet. Channels you subscribe to show up here.",
    };
}
