using Windows.UI;

namespace BoomBoom.UI.Design;

/// Cover: the picture. Rank: a number and the picture (charts). Number: a number in its place (an album's songs).
public enum RowLeading { Cover, Rank, Number }

/// <param name="Number">What stands in front, for Rank and Number.</param>
/// <param name="Context">What a click plays; without it the song alone, with its radio.</param>
/// <param name="ShowsKind">"Song", "Album" … ahead of the second line, for lists of several kinds.</param>
/// <param name="ShowsAlbum">The album in a column of its own, where the row is wide enough.</param>
public sealed record RowOptions(
    RowLeading Leading = RowLeading.Cover, int Number = 0, PlayContext? Context = null, bool ShowsKind = false, bool ShowsAlbum = false);

/// One row of any list: a song, an album, an artist or a playlist. Made once and given another item as the list scrolls.
public sealed partial class ItemRow : Button
{
    private const double AlbumFrom = 640;

    private readonly UiContext context;
    private readonly Grid columns = new() { ColumnSpacing = Theme.RowSpacing, Padding = new Thickness(8, 0, 4, 0) };
    private readonly TextBlock number;
    private readonly Grid picture = new();
    private readonly Cover cover = new();
    private readonly CoverVeil veil;
    private PlayingBars? numberBars;
    private readonly TextBlock title = new TextBlock { Style = Theme.Style("BoomRowTitle") }.Trimmed();
    private readonly ExplicitBadge badge = new();
    private readonly TextBlock second = Ui.Secondary("").Trimmed();
    private readonly ItemMarks marks;
    private readonly TextBlock album = Ui.Secondary("").Trimmed();
    private readonly TextBlock length = Ui.Secondary("");
    private MusicItem? item;
    private RowOptions options = new();
    private bool isUnderPointer;

    public ItemRow(UiContext context)
    {
        this.context = context;
        Style = Theme.Style("BoomPlainButton");
        HorizontalAlignment = HorizontalAlignment.Stretch;
        veil = new CoverVeil(context, 14);
        marks = new ItemMarks(context);

        foreach (var width in new[] { GridLength.Auto, GridLength.Auto, new GridLength(3, GridUnitType.Star), GridLength.Auto, GridLength.Auto, GridLength.Auto })
            columns.ColumnDefinitions.Add(new ColumnDefinition { Width = width });
        number = new TextBlock
        {
            Width = 28, TextAlignment = TextAlignment.Center, VerticalAlignment = VerticalAlignment.Center, IsTextScaleFactorEnabled = false,
        };
        picture.VerticalAlignment = VerticalAlignment.Center;
        picture.Children.Add(cover);
        picture.Children.Add(veil);
        var texts = new StackPanel
        {
            VerticalAlignment = VerticalAlignment.Center,
            Children = { Line(title, badge), Line(second, marks) },
        };
        album.VerticalAlignment = VerticalAlignment.Center;
        length.VerticalAlignment = VerticalAlignment.Center;
        var more = Ui.Icon(Glyphs.More, "More", () => { });
        more.IsTabStop = false;
        more.VerticalAlignment = VerticalAlignment.Center;
        more.Click += (_, _) => Menu()?.ShowAt(more);
        Put(number, 0);
        Put(picture, 1);
        Put(texts, 2);
        Put(album, 3);
        Put(length, 4);
        Put(more, 5);
        Content = columns;

        Click += (_, _) => { if (item is not null) context.Actions.Tap(item, options.Context); };
        this.OpensMenu(Menu);
        SizeChanged += (_, _) => PlaceAlbum();
        this.Follow(context.Services.Player.State, _ => TellPlaying());
    }

    public void Show(Song song, RowOptions options) => Show(new MusicItem.OfSong(song), options);

    public void Show(MusicItem item, RowOptions options)
    {
        (this.item, this.options) = (item, options);
        this.Id(item switch
        {
            MusicItem.OfSong => "row.song",
            MusicItem.OfAlbum => "row.album",
            MusicItem.OfArtist => "row.artist",
            _ => "row.playlist",
        });
        Height = Ui.RowHeight;
        Opacity = item.IsAvailable ? 1 : 0.4;
        title.Text = item.Title;
        badge.Visibility = item.IsExplicit ? Visibility.Visible : Visibility.Collapsed;
        var song = item.AsSong;
        var isTrack = options.Leading == RowLeading.Number || options.ShowsAlbum;
        var extra = song?.PlaysText ?? (isTrack || song?.Duration is not { } seconds ? "" : ItemTexts.Time(seconds));
        var line = isTrack && song is not null ? song.ArtistLine : item.SecondLine(options.ShowsKind);
        second.Text = string.Join(" • ", new[] { line, extra }.Where(it => it.Length > 0));
        length.Text = isTrack && song?.Duration is { } whole ? ItemTexts.Time(whole) : "";
        length.Visibility = length.Text.Length > 0 ? Visibility.Visible : Visibility.Collapsed;
        album.Text = song?.Album?.Name ?? "";
        PlaceAlbum();

        number.Text = options.Number.ToString();
        number.Style = Theme.Style(options.Leading == RowLeading.Rank ? "BodyStrongTextBlockStyle" : "BoomSecondary");
        var hasPicture = options.Leading != RowLeading.Number;
        picture.Visibility = hasPicture ? Visibility.Visible : Visibility.Collapsed;
        if (hasPicture)
        {
            double? wide = item.IsVideo ? Math.Round(Theme.RowCover * 16 / 9) : null;
            cover.Show(item.Artwork, Theme.RowCover, Theme.CoverRadius, item.AsArtist is not null, wide);
            veil.CornerRadius = cover.CornerRadius;
        }
        marks.Show(item);
        AutomationProperties.SetName(this, string.Join(", ", new[] { item.Title, second.Text, marks.Words }.Where(it => it.Length > 0)));
        AutomationProperties.SetHelpText(this, song is null ? "Opens" : "Plays");
        TellPlaying();
    }

    protected override void OnPointerEntered(Microsoft.UI.Xaml.Input.PointerRoutedEventArgs e)
    {
        base.OnPointerEntered(e);
        isUnderPointer = true;
        TellPlaying();
    }

    protected override void OnPointerExited(Microsoft.UI.Xaml.Input.PointerRoutedEventArgs e)
    {
        base.OnPointerExited(e);
        isUnderPointer = false;
        TellPlaying();
    }

    /// A list with more to offer for its own items sets that on the row's Tag.
    private MenuFlyout? Menu()
    {
        if (item is null) return null;
        var menu = ItemMenus.For(item, context);
        (Tag as Action<MenuFlyout>)?.Invoke(menu);
        return menu;
    }

    private void TellPlaying()
    {
        if (item is null) return;
        var isCurrent = context.Services.Player.State.Value.IsPlayingFrom(item);
        title.Style = Theme.Style(isCurrent ? "BoomRowTitlePlaying" : "BoomRowTitle");
        var isNumbered = options.Leading == RowLeading.Number;
        if (isCurrent && isNumbered && numberBars is null) Put(numberBars = new PlayingBars(context), 0);
        numberBars?.Show(isCurrent && isNumbered);
        number.Visibility = options.Leading == RowLeading.Cover ? Visibility.Collapsed : Visibility.Visible;
        // Without a number its column is empty, and the space after it is still there.
        columns.Margin = new Thickness(number.Visibility == Visibility.Visible ? 0 : -Theme.RowSpacing, 0, 0, 0);
        // Kept in its place, so that nothing moves when the bars take over.
        number.Opacity = isCurrent && isNumbered ? 0 : 1;
        veil.Show(isCurrent ? CoverVeil.Sign.Bars
            : isUnderPointer && item.AsSong is { IsAvailable: true } ? CoverVeil.Sign.Play : CoverVeil.Sign.None);
    }

    private void PlaceAlbum()
    {
        var shows = options.ShowsAlbum && ActualWidth >= AlbumFrom;
        album.Visibility = shows ? Visibility.Visible : Visibility.Collapsed;
        columns.ColumnDefinitions[3].Width = shows ? new GridLength(2, GridUnitType.Star) : GridLength.Auto;
    }

    private void Put(FrameworkElement view, int column)
    {
        Grid.SetColumn(view, column);
        columns.Children.Add(view);
    }

    /// A text that gives way, and a sign right behind it that does not.
    internal static Grid Line(TextBlock text, FrameworkElement sign)
    {
        var line = new Grid { ColumnSpacing = 6, HorizontalAlignment = HorizontalAlignment.Left };
        line.ColumnDefinitions.Add(new ColumnDefinition());
        line.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        line.Children.Add(text);
        Grid.SetColumn(sign, 1);
        line.Children.Add(sign);
        return line;
    }
}

/// Darkens a cover, with the playing bars or a Play sign on it. Always dark, whatever the theme.
public sealed partial class CoverVeil : Grid
{
    public enum Sign { None, Shade, Play, Bars }

    private readonly UiContext context;
    private readonly double size;
    private PlayingBars? bars;
    private FontIcon? play;

    public CoverVeil(UiContext context, double size)
    {
        this.context = context;
        this.size = size;
        Background = new SolidColorBrush(Color.FromArgb(0x80, 0, 0, 0));
        IsHitTestVisible = false;
        Visibility = Visibility.Collapsed;
    }

    public void Show(Sign sign)
    {
        Visibility = sign == Sign.None ? Visibility.Collapsed : Visibility.Visible;
        if (sign == Sign.Bars && bars is null) Children.Add(bars = new PlayingBars(context, size, isOverCover: true));
        if (sign == Sign.Play && play is null)
        {
            play = Ui.Glyph(Glyphs.Play, size);
            play.Foreground = new SolidColorBrush(Microsoft.UI.Colors.White);
            Children.Add(play);
        }
        bars?.Show(sign == Sign.Bars);
        if (play is not null) play.Visibility = sign == Sign.Play ? Visibility.Visible : Visibility.Collapsed;
    }
}
