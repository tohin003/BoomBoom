namespace BoomBoom.UI;

/// A titled page of shelves: Explore (with its three entries), Charts (the countries as chips) and any endpoint.
public sealed partial class ShelvesPage : BoomPage
{
    private readonly BrowsePageModel model;
    private readonly ScrollViewer list;
    private readonly TextBlock title;
    private readonly ChipBar chips;
    private readonly StackPanel shelves = new() { Spacing = Theme.ShelfSpacing };
    private readonly PageState state;
    private readonly MoreRow more;
    private IReadOnlyList<Chip> shownChips = [];
    private IReadOnlyList<Shelf> made = [];
    private int revision;

    public ShelvesPage(UiContext context, Route route, BrowseSource source, UIElement? entries = null) : base(context, route)
    {
        model = new BrowsePageModel(source, context.Services.Api);
        state = new PageState(route.Name);
        more = new MoreRow(route.Name, model.LoadMore);
        title = Ui.Title(Pages.Title(route)).Id($"{route.Name}.Title");
        title.Margin = new Thickness(Theme.Margin, 0, Theme.Margin, 0);
        chips = new ChipBar(index => model.Select(shownChips[index])).Id($"{route.Name}.Chips");
        chips.Visibility = Visibility.Collapsed;

        var content = new StackPanel
        {
            Padding = new Thickness(0, Theme.Margin, 0, BottomRoom),
            Spacing = Theme.ShelfSpacing,
            Children = { title, chips },
        };
        if (entries is not null) content.Children.Add(entries);
        content.Children.Add(state);
        content.Children.Add(more);
        list = new ScrollViewer { Content = content, VerticalScrollBarVisibility = ScrollBarVisibility.Auto }.Id($"{route.Name}.List");
        MoreRow.WhenNear(list, content, () => (model.State.Value.Content?.Shelves as BrowseShelves.Shown)?.List.More ?? new MoreState.End(), model.LoadMore);
        Content = list;

        revision = context.Services.Session.Revision;
        this.Follow(model.State, Show);
        // The page of another account (or of none) is not this one's.
        this.Follow(context.Services.Session.State, session =>
        {
            if (session.Revision == revision) return;
            revision = session.Revision;
            model.Retry();
        });
    }

    public override void Shown() => model.LoadIfNeeded();

    public override void Reload()
    {
        if (model.State.Value.Page.IsLoaded) _ = model.RefreshAsync();
        else model.Retry();
    }

    private void Show(BrowseState now)
    {
        var page = now.Content;
        if (page?.Title is { Length: > 0 } name) title.Text = name;
        shownChips = page?.Chips ?? [];
        var selected = now.Selected(shownChips) is { } chosen ? shownChips.ToList().IndexOf(chosen) : -1;
        chips.Show([.. shownChips.Select(it => it.Title)], selected < 0 ? null : selected);
        more.Show((page?.Shelves as BrowseShelves.Shown)?.List.More ?? new MoreState.End());
        switch (now.Page)
        {
            case LoadState<BrowseContent>.Failed failed:
                state.Failed(failed.Message, model.Retry);
                break;
            case LoadState<BrowseContent>.Loaded { Value.Shelves: BrowseShelves.Shown { List: var found } }
                when found.Content.Count == 0 && found.More is MoreState.End:
                state.Empty("Nothing here yet", Glyphs.Song);
                break;
            case LoadState<BrowseContent>.Loaded { Value.Shelves: BrowseShelves.Shown { List: var found } }:
                ShowShelves(found.Content);
                state.Show(shelves);
                break;
            default:
                state.Loading();
                break;
        }
    }

    /// More of the same page adds only what is new; another one starts from nothing.
    private void ShowShelves(IReadOnlyList<Shelf> now)
    {
        if (ReferenceEquals(now, made)) return;
        var isLonger = now.Count >= made.Count && made.Count > 0 && now.Take(made.Count).SequenceEqual(made);
        if (!isLonger) shelves.Children.Clear();
        foreach (var shelf in now.Skip(isLonger ? made.Count : 0))
        {
            var view = new ShelfView(Context);
            view.Show(shelf);
            shelves.Children.Add(view);
        }
        made = now;
    }
}
