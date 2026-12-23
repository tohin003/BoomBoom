using Microsoft.UI.Xaml.Input;

namespace BoomBoom.UI.Design;

/// The cover with a Play button under the pointer, shared by the small cards and the tall ones.
public sealed partial class PlayableCover : Grid
{
    private readonly CoverVeil veil;
    private readonly Button play;
    private bool isCurrent;
    private bool isUnderPointer;

    public PlayableCover(UiContext context, FrameworkElement cover, Action start)
    {
        veil = new CoverVeil(context, 24);
        play = Ui.PlayButton("Play", start);
        play.IsTabStop = false;
        play.Margin = new Thickness(8);
        play.HorizontalAlignment = HorizontalAlignment.Right;
        play.VerticalAlignment = VerticalAlignment.Bottom;
        play.Visibility = Visibility.Collapsed;
        HorizontalAlignment = HorizontalAlignment.Center;
        Children.Add(cover);
        Children.Add(veil);
        Children.Add(play);
    }

    public void Show(string title, CornerRadius corners)
    {
        veil.CornerRadius = corners;
        AutomationProperties.SetName(play, $"Play {title}");
    }

    public void Tell(bool? isCurrent = null, bool? isUnderPointer = null)
    {
        this.isCurrent = isCurrent ?? this.isCurrent;
        this.isUnderPointer = isUnderPointer ?? this.isUnderPointer;
        veil.Show(this.isCurrent ? CoverVeil.Sign.Bars : CoverVeil.Sign.None);
        play.Visibility = this.isUnderPointer && !this.isCurrent ? Visibility.Visible : Visibility.Collapsed;
    }
}

/// A cover with two lines of title and one about it.
public sealed partial class ItemCard : Button
{
    private const double Inset = 6;

    private readonly UiContext context;
    private readonly Cover cover = new();
    private readonly PlayableCover picture;
    private readonly TextBlock title = new TextBlock { Style = Theme.Style("BoomRowTitle") }.Trimmed(lines: 2);
    private readonly ExplicitBadge badge = new();
    private readonly TextBlock second = Ui.Secondary("").Trimmed();
    private readonly ItemMarks marks;
    private readonly Grid titleLine;
    private readonly Grid secondLine;
    private MusicItem? item;
    private PlayContext? plays;

    public ItemCard(UiContext context)
    {
        this.context = context;
        Style = Theme.Style("BoomPlainButton");
        CornerRadius = new CornerRadius(Theme.CardRadius);
        Padding = new Thickness(Inset);
        // The cover stands where the text of the page does; what shows under the pointer goes beyond it.
        Margin = new Thickness(-Inset);
        VerticalAlignment = VerticalAlignment.Top;
        VerticalContentAlignment = VerticalAlignment.Top;
        marks = new ItemMarks(context);
        picture = new PlayableCover(context, cover, Start);
        badge.VerticalAlignment = VerticalAlignment.Top;
        badge.Margin = new Thickness(0, 3, 0, 0);
        titleLine = ItemRow.Line(title, badge);
        secondLine = ItemRow.Line(second, marks);
        Content = new StackPanel
        {
            Children = { picture, new StackPanel { Margin = new Thickness(0, 8, 0, 0), Spacing = 2, Children = { titleLine, secondLine } } },
        };
        Click += (_, _) => { if (item is not null) context.Actions.Tap(item, plays); };
        this.OpensMenu(() =>
        {
            if (item is null) return null;
            var menu = ItemMenus.For(item, context);
            (Tag as Action<MenuFlyout>)?.Invoke(menu);
            return menu;
        });
        this.Follow(context.Services.Player.State, _ => TellPlaying());
    }

    /// The height of a card whose cover is this high. Lists need it before a card is made.
    public static double HeightFor(double cover) => Math.Ceiling(cover + 8 + 2 + 56 * Ui.TextScale + 1);
    public static double WidthFor(MusicItem item, double cover) => item.IsVideo ? Math.Round(cover * 16 / 9) : cover;

    public void Show(MusicItem item, double cover = Theme.CardCover, bool showsKind = true, PlayContext? plays = null)
    {
        (this.item, this.plays) = (item, plays);
        var isArtist = item.AsArtist is not null;
        this.Id(item switch
        {
            MusicItem.OfSong => "card.song",
            MusicItem.OfAlbum => "card.album",
            MusicItem.OfArtist => "card.artist",
            _ => "card.playlist",
        });
        var width = WidthFor(item, cover);
        Width = width + 2 * Inset;
        Height = HeightFor(cover) + 2 * Inset;
        Opacity = item.IsAvailable ? 1 : 0.4;
        this.cover.Show(item.Artwork, cover, Theme.CardRadius, isArtist, width);
        picture.Show(item.Title, this.cover.CornerRadius);
        title.Text = item.Title;
        title.TextAlignment = isArtist ? TextAlignment.Center : TextAlignment.Left;
        titleLine.HorizontalAlignment = secondLine.HorizontalAlignment = isArtist ? HorizontalAlignment.Center : HorizontalAlignment.Left;
        badge.Visibility = item.IsExplicit ? Visibility.Visible : Visibility.Collapsed;
        second.Text = item.SecondLine(showsKind && !isArtist);
        marks.Show(item);
        AutomationProperties.SetName(this, string.Join(", ", new[] { item.Title, second.Text, marks.Words }.Where(it => it.Length > 0)));
        AutomationProperties.SetHelpText(this, item.AsSong is null ? "Opens" : "Plays");
        TellPlaying();
    }

    protected override void OnPointerEntered(PointerRoutedEventArgs e)
    {
        base.OnPointerEntered(e);
        picture.Tell(isUnderPointer: item is { AsArtist: null, IsAvailable: true });
    }

    protected override void OnPointerExited(PointerRoutedEventArgs e)
    {
        base.OnPointerExited(e);
        picture.Tell(isUnderPointer: false);
    }

    private void Start()
    {
        if (item?.AsSong is not null) context.Actions.Tap(item, plays);
        else if (item is not null) context.Actions.Play(item);
    }

    private void TellPlaying()
    {
        if (item is null) return;
        var isCurrent = context.Services.Player.State.Value.IsPlayingFrom(item);
        title.Style = Theme.Style(isCurrent ? "BoomRowTitlePlaying" : "BoomRowTitle");
        picture.Tell(isCurrent: isCurrent);
    }
}
