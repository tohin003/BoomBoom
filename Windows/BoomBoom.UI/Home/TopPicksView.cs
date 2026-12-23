namespace BoomBoom.UI;

/// The large cards at the top of Home: the listener's own most played, then the lead of each shelf.
public sealed partial class TopPicksView : StackPanel
{
    private readonly UiContext context;
    private readonly Carousel cards;
    private IReadOnlyList<TopPick> shown = [];

    public TopPicksView(UiContext context)
    {
        this.context = context;
        Spacing = 12;
        cards = new Carousel(room => ShelfSizes.Tall(room, Theme.Margin), TallCard.HeightFor, () => new TallCard(context),
            (view, pick, width) => ((TallCard)view).Show((TopPick)pick, width));
        var heading = new Grid { Padding = new Thickness(Theme.Margin, 0, Theme.Margin, 0) };
        heading.ColumnDefinitions.Add(new ColumnDefinition());
        heading.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        heading.Children.Add(Ui.Header("Top picks").Id("home.TopPicks"));
        Grid.SetColumn(cards.Arrows, 1);
        heading.Children.Add(cards.Arrows);
        Children.Add(heading);
        Children.Add(cards);
        Visibility = Visibility.Collapsed;
    }

    public void Show(IReadOnlyList<TopPick> picks)
    {
        if (picks.SequenceEqual(shown)) return;
        shown = picks;
        Visibility = picks.Count > 0 ? Visibility.Visible : Visibility.Collapsed;
        cards.Show(picks);
    }
}

/// Why it is there, a large cover, and a panel with the title and a line about it.
public sealed partial class TallCard : Button
{
    private const double Radius = 12;

    private readonly UiContext context;
    private readonly TextBlock caption = Ui.Secondary("").Trimmed();
    private readonly TextBlock title = new TextBlock { Style = Theme.Style("BodyStrongTextBlockStyle") }.Trimmed();
    private readonly TextBlock second = Ui.Secondary("").Trimmed();
    private readonly Cover[] covers = [new(), new(), new(), new()];
    private readonly Grid mosaic = new();
    private readonly PlayableCover picture;
    private readonly Border frame;
    private TopPick? pick;

    public TallCard(UiContext context)
    {
        this.context = context;
        Style = Theme.Style("BoomPlainButton");
        // The card has a ground of its own: the button adds none.
        CornerRadius = new CornerRadius(Radius);
        VerticalAlignment = VerticalAlignment.Top;
        VerticalContentAlignment = VerticalAlignment.Top;
        for (var i = 0; i < 2; i++)
        {
            mosaic.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
            mosaic.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        }
        for (var i = 0; i < covers.Length; i++)
        {
            Grid.SetRow(covers[i], i / 2);
            Grid.SetColumn(covers[i], i % 2);
            mosaic.Children.Add(covers[i]);
        }
        picture = new PlayableCover(context, mosaic, Start);
        var panel = new StackPanel { Padding = new Thickness(14, 10, 14, 12), Spacing = 2, Children = { title, second } };
        frame = new Border
        {
            CornerRadius = new CornerRadius(Radius), BorderThickness = new Thickness(1),
            Child = new StackPanel { Children = { picture, panel } },
        };
        frame.Themed(Border.BackgroundProperty, "CardBackgroundFillColorDefaultBrush");
        frame.Themed(Border.BorderBrushProperty, "CardStrokeColorDefaultBrush");
        Content = new StackPanel { Spacing = 8, Children = { caption, frame } };
        Click += (_, _) =>
        {
            if (pick is TopPick.Item { Music: var item }) context.Actions.Tap(item);
            else if (pick is not null) context.Navigator.Open(new Route.TopSongs());
        };
        this.OpensMenu(() => pick is TopPick.Item { Music: var item } ? ItemMenus.For(item, context) : null);
        this.Follow(context.Services.Player.State, _ => TellPlaying());
    }

    public static double HeightFor(double width) => Math.Ceiling(width + 8 + 24 + 2 + 52 * Ui.TextScale + 2);

    public void Show(TopPick pick, double width)
    {
        this.pick = pick;
        this.Id(pick is TopPick.MostPlayed ? "pick.mostPlayed" : "pick.item");
        Width = width;
        Height = HeightFor(width);
        var inside = width - 2;
        var (name, line) = pick switch
        {
            TopPick.MostPlayed own => (ListeningStore.TopTitle, own.ArtistLine),
            TopPick.Item it => (it.Music.Title, it.Music.SecondLine(showsKind: true)),
            _ => ("", ""),
        };
        IReadOnlyList<Artwork> art = pick switch
        {
            // Four covers, or one large when there are not four yet.
            TopPick.MostPlayed { Songs: { Count: >= 4 } songs } => [.. songs.Take(4).Select(it => it.Artwork)],
            TopPick.MostPlayed { Songs: { Count: > 0 } songs } => [songs[0].Artwork],
            TopPick.Item it => [it.Music.Artwork],
            _ => [Artwork.Empty],
        };
        for (var i = 0; i < covers.Length; i++)
        {
            covers[i].Visibility = i < art.Count ? Visibility.Visible : Visibility.Collapsed;
            if (i < art.Count) covers[i].Show(art[i], art.Count == 4 ? inside / 2 : inside, 0);
        }
        picture.Show(name, new CornerRadius(0));
        caption.Text = pick.Caption;
        title.Text = name;
        second.Text = line;
        AutomationProperties.SetName(this, string.Join(", ", new[] { pick.Caption, name, line }.Where(it => it.Length > 0)));
        AutomationProperties.SetHelpText(this, pick is TopPick.Item { Music.AsSong: not null } ? "Plays" : "Opens");
        TellPlaying();
    }

    protected override void OnPointerEntered(Microsoft.UI.Xaml.Input.PointerRoutedEventArgs e)
    {
        base.OnPointerEntered(e);
        picture.Tell(isUnderPointer: true);
    }

    protected override void OnPointerExited(Microsoft.UI.Xaml.Input.PointerRoutedEventArgs e)
    {
        base.OnPointerExited(e);
        picture.Tell(isUnderPointer: false);
    }

    private void Start()
    {
        if (pick is TopPick.Item { Music: var item })
        {
            if (item.AsSong is not null) context.Actions.Tap(item);
            else context.Actions.Play(item);
        }
        else if (pick is not null)
            context.Actions.PlayList([.. context.Services.Listening.Top.Select(it => it.Song)], false, ListeningShelves.TopSource);
    }

    private void TellPlaying() => picture.Tell(isCurrent:
        pick is TopPick.Item { Music: var item } && context.Services.Player.State.Value.IsPlayingFrom(item));
}
