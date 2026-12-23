namespace BoomBoom.UI;

/// Home: the mood chips, Top picks, Recently played, then the feed's shelves.
public sealed partial class HomePage : BoomPage
{
    private readonly HomeModel model;
    private readonly ScrollViewer list;
    private readonly ChipBar chips;
    private readonly TopPicksView picks;
    private readonly ShelfView recent;
    private readonly StackPanel shelves = new() { Spacing = Theme.ShelfSpacing };
    private readonly PageState feed = new("home");
    private readonly ContentControl more = new()
    {
        IsTabStop = false, HorizontalContentAlignment = HorizontalAlignment.Center, Margin = new Thickness(0, Theme.ShelfSpacing, 0, 0),
        HorizontalAlignment = HorizontalAlignment.Stretch, MinHeight = 32,
    };
    private IReadOnlyList<Shelf> made = [];
    private MoreState? moreShown;

    public HomePage(UiContext context) : base(context, new Route.Home())
    {
        model = new HomeModel(context.Services.Api);
        chips = new ChipBar(index =>
        {
            model.Select(model.State.Value.Chips[index]);
            list!.ChangeView(null, 0, null, !Ui.HasAnimations);
        }).Id("home.Chips");
        picks = new TopPicksView(context);
        recent = new ShelfView(context) { Visibility = Visibility.Collapsed };

        var title = Ui.Title("Home").Id("home.Title");
        title.Margin = new Thickness(Theme.Margin, 0, Theme.Margin, 0);
        var head = new StackPanel { Spacing = Theme.ShelfSpacing, Children = { new StackPanel { Spacing = 14, Children = { title, chips } }, picks, recent, feed } };
        var content = new StackPanel
        {
            Padding = new Thickness(0, Theme.Margin, 0, BottomRoom),
            Children = { head, more },
        };
        list = new ScrollViewer { Content = content, VerticalScrollBarVisibility = ScrollBarVisibility.Auto }.Id("home.List");
        list.ViewChanged += (_, _) => LoadWhenNear();
        // Also when the shelves do not fill the window, and there is nothing to scroll.
        content.SizeChanged += (_, _) => LoadWhenNear();
        Content = list;

        this.Follow(model.State, Show);
        this.Follow(context.Services.Session.State, state => model.Sync(state.Revision));
        this.Follow(context.Services.Listening.State, _ => ShowListening());
    }

    /// Asks again after a failure; a feed that is there stays.
    public override void Shown() => model.Sync(Context.Services.Session.Revision);

    public override void Reload()
    {
        if (model.State.Value.Feed.IsLoaded) _ = model.RefreshAsync();
        else model.Retry();
    }

    private void Show(HomeState state)
    {
        var selected = state.SelectedChip is { } chosen ? state.Chips.Select(it => it.Title).ToList().IndexOf(chosen.Title) : -1;
        chips.Show([.. state.Chips.Select(it => it.Title)], selected < 0 ? null : selected);
        switch (state.Feed)
        {
            case LoadState<Paged<IReadOnlyList<Shelf>>>.Loading:
                feed.Loading();
                break;
            case LoadState<Paged<IReadOnlyList<Shelf>>>.Failed failed:
                feed.Failed(failed.Message, model.Retry);
                break;
            case LoadState<Paged<IReadOnlyList<Shelf>>>.Loaded when state.Shelves.Count == 0 && state.More is MoreState.End:
                feed.Empty("There is nothing here at the moment.", Glyphs.Song);
                break;
            default:
                ShowShelves(state.Shelves);
                feed.Show(shelves);
                break;
        }
        ShowMore(state.More);
        ShowListening();
    }

    /// More of the same feed adds only what is new; another feed starts from nothing.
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

    private void ShowMore(MoreState state)
    {
        if (state == moreShown) return;
        moreShown = state;
        switch (state)
        {
            case MoreState.Failed:
                more.Content = Ui.Pill("Couldn't load more. Try again", Glyphs.Refresh, model.LoadMore).Id("home.MoreRetry");
                break;
            case MoreState.Loading:
                more.Content = new ProgressRing { Width = 24, Height = 24 };
                break;
            default:
                // No ring that turns below the window's edge, where nobody sees it.
                more.Content = null;
                break;
        }
    }

    /// From this computer's own counts: there while the feed loads or fails, too.
    private void ShowListening()
    {
        var state = model.State.Value;
        var chosen = TopPicks.Choose(state.Shelves, Context.Services.Listening.Top);
        // While the feed is on its way the cards would come one by one: they wait for it.
        if (state.Feed is not LoadState<Paged<IReadOnlyList<Shelf>>>.Loading) picks.Show(chosen);
        if (TopPicks.WantsMore(chosen.Count, state)) model.LoadMore();
        var played = ListeningShelves.RecentlyPlayed(Context.Services.Listening.Listens);
        recent.Visibility = played is null ? Visibility.Collapsed : Visibility.Visible;
        if (played is not null) recent.Show(played);
    }

    private void LoadWhenNear()
    {
        if (model.State.Value.More is MoreState.Ready && list.ViewportHeight > 0
            && list.ExtentHeight - list.VerticalOffset - list.ViewportHeight < 1.5 * list.ViewportHeight) model.LoadMore();
    }
}
