namespace BoomBoom.UI;

public sealed partial class ArtistPageView : BoomPage
{
    private readonly ArtistModel model;
    private readonly PageState state = new("artist");
    private readonly ScrollViewer list;
    private readonly Cover banner = new();
    private readonly TextBlock title = Ui.Title("").Id("artist.Title");
    private readonly TextBlock audience = Ui.Secondary("").Trimmed(lines: 2);
    private readonly Button subscribe;
    private readonly Button radio;
    private readonly Button shuffle;
    private readonly StackPanel shelves = new() { Spacing = Theme.ShelfSpacing };
    private ArtistPage? shown;
    private double width;

    public ArtistPageView(UiContext context, Route.Artist route) : base(context, route)
    {
        model = new ArtistModel(route.Id, context.Services.Api, context.Navigator.Notify);
        radio = Ui.Pill("Radio", Glyphs.Radio, () => Start(shown?.Radio, false), isAccent: true).Id("artist.Radio");
        shuffle = Ui.Pill("Shuffle", Glyphs.Shuffle, () => Start(shown?.Shuffle, true)).Id("artist.Shuffle");
        subscribe = new Button { CornerRadius = new CornerRadius(16) }.Id("artist.Subscribe");
        subscribe.Click += (_, _) => model.ToggleSubscription();
        var more = Ui.Icon(Glyphs.More, "More actions", () => { });
        more.Click += (_, _) =>
        {
            if (shown is not null) ItemMenus.For(new MusicItem.OfArtist(shown.Artist), context).ShowAt(more);
        };
        var head = new StackPanel
        {
            Spacing = 8, Margin = new Thickness(Theme.Margin, 0, Theme.Margin, 0),
            Children = { banner, title, audience, new StackPanel { Orientation = Orientation.Horizontal, Spacing = 8, Children = { radio, shuffle, subscribe, more } } },
        };
        banner.HorizontalAlignment = HorizontalAlignment.Left;
        var content = new StackPanel { Spacing = Theme.ShelfSpacing, Padding = new Thickness(0, Theme.Margin, 0, BottomRoom), Children = { head, shelves } };
        list = new ScrollViewer { Content = content, VerticalScrollBarVisibility = ScrollBarVisibility.Auto }.Id("artist.List");
        SizeChanged += (_, _) => Draw();
        Content = state;
        this.Follow(model.State, Show);
        this.Follow(model.Subscription, toggle =>
        {
            var text = toggle.IsOn ? "Subscribed" : "Subscribe";
            subscribe.Content = text;
            AutomationProperties.SetName(subscribe, text);
        });
    }

    public override void Shown() => model.LoadIfNeeded();
    public override void Reload() => _ = model.LoadAsync();

    private void Start(WatchEndpoint? endpoint, bool shuffled)
    {
        if (shown is not null && endpoint is not null)
            Context.Services.Player.Play(endpoint, ItemActions.SourceOf(shown.Artist), shuffled ? true : null);
    }

    private void Show(LoadState<ArtistPage> now)
    {
        switch (now)
        {
            case LoadState<ArtistPage>.Failed failed:
                state.Failed(failed.Message, model.Retry);
                break;
            case LoadState<ArtistPage>.Loaded loaded:
                if (!ReferenceEquals(shown, loaded.Value)) Fill(loaded.Value);
                state.Show(list);
                break;
            default:
                state.Loading();
                break;
        }
    }

    private void Fill(ArtistPage page)
    {
        shown = page;
        title.Text = page.Artist.Name;
        audience.Text = string.Join(" • ", new[] { page.SubscribersText, page.MonthlyListenersText }.OfType<string>());
        radio.IsEnabled = page.Radio is not null;
        shuffle.IsEnabled = page.Shuffle is not null;
        width = 0;
        Draw();
        shelves.Children.Clear();
        var source = ItemActions.SourceOf(page.Artist);
        foreach (var shelf in page.Shelves)
        {
            var view = new ShelfView(Context);
            view.Show(shelf, new ShelfOptions(IsTracklist: shelf.Layout == ShelfLayout.List, Source: source, RowLimit: shelf.Layout == ShelfLayout.List ? 5 : null));
            shelves.Children.Add(view);
        }
        if (page.Description is { Length: > 0 } description)
        {
            var about = new ShelfView(Context);
            about.Show(new Shelf("about", "About", ShelfLayout.Text, Text: description));
            shelves.Children.Add(about);
        }
    }

    private void Draw()
    {
        if (shown is null) return;
        var room = Math.Floor(Math.Min(ActualWidth - 2 * Theme.Margin, 960));
        if (room <= 0 || Math.Abs(room - width) < 1) return;
        width = room;
        var art = shown.Banner.IsEmpty ? shown.Artist.Artwork : shown.Banner;
        banner.Show(art, 220, Theme.CardRadius, width: room);
    }
}
