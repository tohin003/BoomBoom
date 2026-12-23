using System.Collections.ObjectModel;

namespace BoomBoom.UI;

/// Search. Without words: the earlier searches. With them: the filters, then the shelves or one filtered list that grows.
public sealed partial class SearchPage : BoomPage
{
    private static readonly SearchFilter[] Filters =
    [
        SearchFilter.Songs, SearchFilter.Videos, SearchFilter.Albums, SearchFilter.Artists, SearchFilter.CommunityPlaylists,
        SearchFilter.FeaturedPlaylists, SearchFilter.Podcasts, SearchFilter.Episodes, SearchFilter.Profiles,
    ];

    private readonly RecentSearches recents;
    private readonly ResultsLoader results;
    private readonly PageState state = new("search");
    private readonly ScrollViewer list;
    private readonly string? query;

    public SearchPage(UiContext context, Route.Search route) : base(context, route)
    {
        query = route.Query?.Trim() is { Length: > 0 } words ? words : null;
        recents = new RecentSearches(context.Services.Storage);
        results = new ResultsLoader(context.Services.Api);

        var title = Ui.Title(query is null ? "Search" : $"Results for “{query}”").Id("search.Title");
        title.Margin = new Thickness(Theme.Margin, 0, Theme.Margin, 0);
        var content = new StackPanel
        {
            Padding = new Thickness(0, Theme.Margin, 0, BottomRoom), Spacing = Theme.RowSpacing,
            Children = { title },
        };
        list = new ScrollViewer { Content = content, VerticalScrollBarVisibility = ScrollBarVisibility.Auto }.Id("search.List");
        Content = list;

        if (query is null)
        {
            content.Children.Add(state);
            this.Follow(recents.All, ShowRecents);
        }
        else ShowResultsFor(query, content);
    }

    public override void Reload()
    {
        if (query is not null) results.Retry();
    }

    private void ShowRecents(IReadOnlyList<string> all)
    {
        if (all.Count == 0)
        {
            state.Empty("Find your music", Glyphs.Search);
            return;
        }
        var header = new Grid { Padding = new Thickness(Theme.Margin, 0, Theme.Margin, 0) };
        header.ColumnDefinitions.Add(new ColumnDefinition());
        header.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        header.Children.Add(Ui.Header("Recent searches"));
        var clear = new HyperlinkButton { Content = "Clear" }.Id("search.Clear");
        AutomationProperties.SetName(clear, "Clear recent searches");
        clear.Click += (_, _) => recents.Clear();
        Grid.SetColumn(clear, 1);
        header.Children.Add(clear);

        var rows = new StackPanel { Children = { header } };
        foreach (var words in all)
        {
            var line = new Grid { Margin = new Thickness(Theme.Margin - 8, 0, Theme.Margin - 8, 0) };
            line.ColumnDefinitions.Add(new ColumnDefinition());
            line.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
            var text = Ui.Body(words).Trimmed();
            text.VerticalAlignment = VerticalAlignment.Center;
            var inside = new StackPanel
            {
                Orientation = Orientation.Horizontal, Spacing = 14,
                Children = { Ui.Glyph(Glyphs.History), text },
            };
            var again = new Button
            {
                Style = Theme.Style("BoomPlainButton"), Content = inside, MinHeight = 44, Padding = new Thickness(8, 0, 8, 0),
                HorizontalAlignment = HorizontalAlignment.Stretch, HorizontalContentAlignment = HorizontalAlignment.Left,
            }.Id("search.Recent");
            AutomationProperties.SetName(again, words);
            again.Click += (_, _) => Context.Navigator.Open(new Route.Search(words));
            var remove = Ui.Icon(Glyphs.Close, $"Remove {words} from recent searches", () => recents.Remove(words));
            Grid.SetColumn(remove, 1);
            line.Children.Add(again);
            line.Children.Add(remove);
            rows.Children.Add(line);
        }
        state.Show(rows);
    }

    private void ShowResultsFor(string words, StackPanel content)
    {
        recents.Add(words);
        var filters = new ChipBar(index =>
        {
            results.Select(Filters[index]);
            list.ChangeView(null, 0, null, !Ui.HasAnimations);
        }).Id("search.Filters");
        var corrected = Ui.Secondary("").Id("search.Corrected");
        corrected.Margin = new Thickness(Theme.Margin, 0, Theme.Margin, 0);
        corrected.Visibility = Visibility.Collapsed;
        var shelves = new StackPanel { Spacing = Theme.ShelfSpacing };
        var rows = new ObservableCollection<object>();
        var rowsView = new ItemsRepeater
        {
            Layout = new StackLayout(),
            Margin = new Thickness(Theme.Margin - 8, 0, Theme.Margin - 8, 0),
            ItemTemplate = new Recycler(() => new ItemRow(Context), (view, item) => ((ItemRow)view).Show((MusicItem)item,
                // "Album" may also be "Single" or "EP"; the other filters give one kind.
                new RowOptions(ShowsKind: results.State.Value.Filter == SearchFilter.Albums))),
            ItemsSource = rows,
        };
        var more = new MoreRow("search", results.LoadMore);
        content.Children.Add(filters);
        content.Children.Add(corrected);
        content.Children.Add(state);
        content.Children.Add(more);
        MoreRow.WhenNear(list, content, () => results.State.Value.More, results.LoadMore);

        SearchResults? made = null;
        this.Follow(results.State, now =>
        {
            filters.Show([.. Filters.Select(it => it.Title())], now.Filter is { } chosen ? Array.IndexOf(Filters, chosen) : null);
            more.Show(now.More);
            var page = now.Phase switch { ResultsPhase.Loaded loaded => loaded.Page, ResultsPhase.InList found => found.Page, _ => null };
            corrected.Text = page?.CorrectedQuery is { } better ? $"Showing results for {better}" : "";
            corrected.Visibility = corrected.Text.Length > 0 ? Visibility.Visible : Visibility.Collapsed;
            var nothing = $"No results for “{now.Query}”";
            switch (now.Phase)
            {
                case ResultsPhase.Failed failed:
                    state.Failed(failed.Message, results.Retry);
                    break;
                case ResultsPhase.Loaded loaded:
                    var filled = loaded.Page.Shelves.Where(it => it.Items.Count > 0 || it.Text is { Length: > 0 }).ToList();
                    if (filled.Count == 0)
                    {
                        state.Empty(nothing, Glyphs.Search);
                        break;
                    }
                    if (!ReferenceEquals(made, loaded.Page))
                    {
                        made = loaded.Page;
                        shelves.Children.Clear();
                        foreach (var shelf in filled)
                        {
                            var view = new ShelfView(Context);
                            view.Show(shelf, new ShelfOptions(ShowAll: results.Select));
                            shelves.Children.Add(view);
                        }
                    }
                    state.Show(shelves);
                    break;
                case ResultsPhase.InList found when found.List.Content.Count == 0:
                    state.Empty(nothing, Glyphs.Search);
                    break;
                case ResultsPhase.InList found:
                    var items = found.List.Content;
                    // The next part is added to the rows that are there; another list starts from nothing.
                    if (rows.Count > items.Count || rows.Where((row, i) => !ReferenceEquals(row, items[i])).Any()) rows.Clear();
                    for (var i = rows.Count; i < items.Count; i++) rows.Add(items[i]);
                    rowsView.Height = items.Count * Ui.RowHeight;
                    state.Show(rowsView);
                    break;
                default:
                    state.Loading();
                    break;
            }
        });
        results.Search(words, null);
    }
}
