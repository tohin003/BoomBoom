namespace BoomBoom.UI.Design;

/// <param name="IsTracklist">A click plays the shelf's songs from that one on ("Top songs" of an artist), not the song's radio.</param>
/// <param name="Source">Where the queue then says it comes from.</param>
/// <param name="RowLimit">At most this many rows; the heading opens the rest.</param>
/// <param name="ShowAll">Search: the heading sets this filter. Without it only shelves with a page of their own open.</param>
public sealed record ShelfOptions(
    bool IsTracklist = false, QueueSource? Source = null, int? RowLimit = null, Action<SearchFilter>? ShowAll = null);

/// A shelf in any of its layouts, under its heading. As wide as the page; it keeps the page's margins itself.
public sealed partial class ShelfView : StackPanel
{
    private const int RowsInColumn = 4;

    private readonly UiContext context;
    private Shelf? shown;
    private ShelfOptions options = new();
    private Carousel? carousel;

    public ShelfView(UiContext context)
    {
        this.context = context;
        Spacing = 12;
    }

    public void Show(Shelf shelf, ShelfOptions? options = null)
    {
        options ??= new();
        if (shelf == shown && options == this.options) return;
        // The same shelf with other cards keeps its place ("Recently played" grows with each song).
        if (shown is not null && options == this.options && carousel is not null && shelf.Layout == ShelfLayout.Carousel
            && shelf == shown with { Items = shelf.Items } && AreWide(shelf) == AreWide(shown))
        {
            shown = shelf;
            carousel.Show(shelf.Items);
            return;
        }
        (shown, this.options, carousel) = (shelf, options, null);
        var body = Body(shelf);
        Children.Clear();
        if (shelf.Title.Length > 0) Children.Add(Heading(shelf));
        if (body is not null) Children.Add(body);
    }

    private static bool AreWide(Shelf shelf) => shelf.Items.Count > 0 && shelf.Items.All(it => it.IsVideo);

    private PlayContext Plays => options.IsTracklist
        ? new PlayContext.List(() => [.. (shown?.Items ?? []).Select(it => it.AsSong).OfType<Song>()], options.Source)
        : new PlayContext.Single();

    private FrameworkElement Heading(Shelf shelf)
    {
        var line = new Grid { Padding = new Thickness(Theme.Margin, 0, Theme.Margin, 0) };
        line.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        line.ColumnDefinitions.Add(new ColumnDefinition());
        line.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        if (shelf.HeaderArtwork is { IsEmpty: false } artwork)
        {
            var cover = new Cover { Margin = new Thickness(0, 0, 12, 0) };
            cover.Show(artwork, 40, 20, isRound: true);
            line.Children.Add(cover);
        }
        var texts = new StackPanel { VerticalAlignment = VerticalAlignment.Center };
        if (shelf.Strapline is { Length: > 0 } strapline) texts.Children.Add(Ui.Secondary(ItemTexts.SentenceCased(strapline)).Trimmed());
        var title = Ui.Header(shelf.Title);
        if (Opens(shelf) is { } open)
        {
            var words = new Grid { ColumnSpacing = 6 };
            words.ColumnDefinitions.Add(new ColumnDefinition());
            words.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
            words.Children.Add(title);
            var sign = Ui.Glyph(Glyphs.Right, 12);
            Grid.SetColumn(sign, 1);
            words.Children.Add(sign);
            var button = new Button
            {
                Style = Theme.Style("BoomPlainButton"), Content = words, Padding = new Thickness(6, 2, 6, 2), Margin = new Thickness(-6, -2, 0, -2),
                HorizontalAlignment = HorizontalAlignment.Left,
            }.Id($"Shelf.{shelf.Id}");
            AutomationProperties.SetName(button, $"{shelf.Title}, show all");
            button.Click += (_, _) => open();
            texts.Children.Add(button);
        }
        else texts.Children.Add(title.Id($"Shelf.{shelf.Id}"));
        Grid.SetColumn(texts, 1);
        line.Children.Add(texts);
        if (carousel is not null)
        {
            Grid.SetColumn(carousel.Arrows, 2);
            line.Children.Add(carousel.Arrows);
        }
        return line;
    }

    private Action? Opens(Shelf shelf) =>
        shelf.MoreFilter is { } filter && options.ShowAll is { } showAll ? () => showAll(filter)
        : shelf.More is { } more ? () => context.Navigator.OpenEndpoint(more, shelf.Title)
        : null;

    private UIElement? Body(Shelf shelf)
    {
        switch (shelf.Layout)
        {
            case ShelfLayout.Carousel:
                return carousel = Cards(shelf);
            case ShelfLayout.Columns:
                return carousel = Columns(shelf);
            case ShelfLayout.List:
                var showsKind = !ItemTexts.AreOneKind(shelf.Items);
                return Rows(shelf.Items, _ => new RowOptions(Context: Plays, ShowsKind: showsKind));
            case ShelfLayout.Ranked:
                return Rows(shelf.Items, index => new RowOptions(RowLeading.Rank, index + 1, Plays));
            case ShelfLayout.Grid:
                return new CardGrid(context, shelf.Items, Plays);
            case ShelfLayout.TopResult when shelf.Items.Count > 0:
                var rest = Rows([.. shelf.Items.Skip(1)], _ => new RowOptions(Context: Plays, ShowsKind: true));
                return new StackPanel { Spacing = 8, Children = { new TopResultCard(context, shelf.Items[0]), rest } };
            case ShelfLayout.Text when shelf.Text is { Length: > 0 } text:
                return new LongText(text);
            default:
                return null;
        }
    }

    private Carousel Cards(Shelf shelf)
    {
        // Stills of videos are wider: a row of them alone counts in their width.
        var isWide = AreWide(shelf);
        double Cover(double card) => isWide ? Math.Floor(card * 9 / 16) : card;
        var showsKind = !ItemTexts.AreOneKind(shelf.Items);
        var plays = Plays;
        var cards = new Carousel(
            room => ShelfSizes.Cards(room, Theme.Margin, isWide ? 240 : 150),
            card => ItemCard.HeightFor(Cover(card)),
            () => new ItemCard(context),
            (view, item, card) => ((ItemCard)view).Show((MusicItem)item, Cover(card), showsKind, plays));
        cards.Show(shelf.Items);
        return cards;
    }

    private Carousel Columns(Shelf shelf)
    {
        var plays = Plays;
        var most = Math.Min(RowsInColumn, shelf.Items.Count);
        var columns = new Carousel(
            room => (ShelfSizes.Column(room, Theme.Margin), Theme.Margin),
            _ => most * Ui.RowHeight,
            () =>
            {
                var column = new StackPanel();
                for (var i = 0; i < most; i++) column.Children.Add(new ItemRow(context));
                return column;
            },
            (view, part, width) =>
            {
                var (column, songs) = ((StackPanel)view, (MusicItem[])part);
                column.Width = width;
                for (var i = 0; i < column.Children.Count; i++)
                {
                    var row = (ItemRow)column.Children[i];
                    row.Visibility = i < songs.Length ? Visibility.Visible : Visibility.Collapsed;
                    if (i < songs.Length) row.Show(songs[i], new RowOptions(Context: plays));
                }
            });
        columns.Show(shelf.Items.Chunk(RowsInColumn));
        return columns;
    }

    private sealed record Row(int Index, MusicItem Item);

    private ItemsRepeater Rows(IReadOnlyList<MusicItem> items, Func<int, RowOptions> optionsOf)
    {
        List<object> rows = [.. items.Take(options.RowLimit ?? items.Count).Select((it, index) => new Row(index, it))];
        return new ItemsRepeater
        {
            Layout = new StackLayout(),
            // The rows' content starts at the margin, what shows under the pointer before it.
            Margin = new Thickness(Theme.Margin - 8, 0, Theme.Margin - 8, 0),
            Height = rows.Count * Ui.RowHeight,
            ItemTemplate = new Recycler(() => new ItemRow(context), (view, row) =>
                ((ItemRow)view).Show(((Row)row).Item, optionsOf(((Row)row).Index))),
            ItemsSource = rows,
        };
    }
}

/// Cards in lines that fill the page's width. Only those near the window are made, however many there are.
public sealed partial class CardGrid : Grid
{
    private readonly UniformGridLayout layout = new() { ItemsJustification = UniformGridLayoutItemsJustification.Start };
    private readonly ItemsRepeater repeater;
    private readonly List<object> items;
    private double cover;

    public CardGrid(UiContext context, IReadOnlyList<MusicItem> items, PlayContext? plays = null)
    {
        this.items = [.. items];
        var showsKind = !ItemTexts.AreOneKind(items);
        var isWide = items.Count > 0 && items.All(it => it.IsVideo);
        repeater = new ItemsRepeater
        {
            Layout = layout,
            Margin = new Thickness(Theme.Margin, 0, Theme.Margin, 0),
            ItemTemplate = new Recycler(() => new ItemCard(context), (view, item) => ((ItemCard)view).Show((MusicItem)item, cover, showsKind, plays)),
            XYFocusKeyboardNavigation = Microsoft.UI.Xaml.Input.XYFocusKeyboardNavigationMode.Enabled,
        };
        Children.Add(repeater);
        SizeChanged += (_, change) =>
        {
            if (change.NewSize.Width == change.PreviousSize.Width || change.NewSize.Width <= 2 * Theme.Margin) return;
            var (card, columns) = ShelfSizes.Grid(change.NewSize.Width - 2 * Theme.Margin, Theme.Margin, isWide ? 240 : Theme.CardCover);
            var high = isWide ? Math.Floor(card * 9 / 16) : card;
            if (high == cover) return;
            cover = high;
            var line = ItemCard.HeightFor(high);
            layout.MinItemWidth = card;
            layout.MinItemHeight = line;
            layout.MinColumnSpacing = Theme.Margin;
            layout.MinRowSpacing = Theme.Margin;
            layout.MaximumRowsOrColumns = columns;
            var lines = (this.items.Count + columns - 1) / columns;
            Height = Math.Max(0, lines * (line + Theme.Margin) - Theme.Margin);
            repeater.ItemsSource = null;
            repeater.ItemsSource = this.items;
        };
    }
}

/// The search's best match, large.
public sealed partial class TopResultCard : Grid
{
    public TopResultCard(UiContext context, MusicItem item)
    {
        Margin = new Thickness(Theme.Margin, 0, Theme.Margin, 0);
        Padding = new Thickness(12);
        ColumnSpacing = 14;
        CornerRadius = new CornerRadius(Theme.CardRadius);
        BorderThickness = new Thickness(1);
        this.Themed(BackgroundProperty, "CardBackgroundFillColorDefaultBrush");
        this.Themed(BorderBrushProperty, "CardStrokeColorDefaultBrush");
        ColumnDefinitions.Add(new ColumnDefinition());
        ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });

        var cover = new Cover();
        cover.Show(item.Artwork, 80, Theme.CardRadius, item.AsArtist is not null, item.IsVideo ? 142 : null);
        var texts = new StackPanel { VerticalAlignment = VerticalAlignment.Center, Spacing = 3 };
        texts.Children.Add(Ui.Header(item.Title).Trimmed(lines: 2));
        texts.Children.Add(Ui.Secondary(item.SecondLine(showsKind: true)).Trimmed(lines: 2));
        var inside = new Grid { ColumnSpacing = 14 };
        inside.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        inside.ColumnDefinitions.Add(new ColumnDefinition());
        inside.Children.Add(cover);
        Grid.SetColumn(texts, 1);
        inside.Children.Add(texts);
        var open = new Button { Style = Theme.Style("BoomPlainButton"), Content = inside }.Id("topResult");
        open.HorizontalAlignment = HorizontalAlignment.Stretch;
        AutomationProperties.SetName(open, $"{item.Title}, {item.SecondLine(showsKind: true)}");
        open.Click += (_, _) => context.Actions.Tap(item);
        Children.Add(open);

        var more = Ui.Icon(Glyphs.More, $"More actions for {item.Title}", () => { });
        more.Click += (_, _) => ItemMenus.For(item, context).ShowAt(more);
        var buttons = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 8, VerticalAlignment = VerticalAlignment.Center };
        if (item.IsAvailable) buttons.Children.Add(Ui.PlayButton($"Play {item.Title}", () => context.Actions.Play(item)));
        buttons.Children.Add(more);
        SetColumn(buttons, 1);
        Children.Add(buttons);
        this.OpensMenu(() => ItemMenus.For(item, context));
    }
}

/// Four lines of a long text, and "More" for the rest.
public sealed partial class LongText : StackPanel
{
    public LongText(string text)
    {
        Margin = new Thickness(Theme.Margin, 0, Theme.Margin, 0);
        var block = Ui.Body(text);
        block.MaxLines = 4;
        block.TextWrapping = TextWrapping.Wrap;
        block.TextTrimming = TextTrimming.CharacterEllipsis;
        block.IsTextSelectionEnabled = true;
        var more = new HyperlinkButton { Content = "More", Padding = new Thickness(0, 4, 0, 4), Visibility = Visibility.Collapsed };
        block.IsTextTrimmedChanged += (_, _) => { if (block.IsTextTrimmed) more.Visibility = Visibility.Visible; };
        more.Click += (_, _) =>
        {
            block.MaxLines = block.MaxLines == 0 ? 4 : 0;
            more.Content = block.MaxLines == 0 ? "Less" : "More";
        };
        Children.Add(block);
        Children.Add(more);
    }
}
