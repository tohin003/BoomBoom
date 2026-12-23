using System.Collections.ObjectModel;
using Microsoft.UI.Xaml.Input;
using Microsoft.UI.Xaml.Markup;
using Windows.System;

namespace BoomBoom.UI;

/// <param name="Numbered">A number where the cover would be (an album, whose cover the page shows already).</param>
/// <param name="Ranked">A number ahead of the cover (My Top 100).</param>
/// <param name="Fact">A column of the page's own, ahead of the time: how often a song was played.</param>
/// <param name="Source">What the queue then says it comes from. Null: a click plays the song alone, with its radio.</param>
/// <param name="AddToMenu">Entries of the page's own, for the selected songs.</param>
public sealed record SongTableOptions(
    bool Numbered = false, bool Ranked = false, Func<Song, string>? Fact = null, Func<QueueSource?>? Source = null,
    Action<MenuFlyout, IReadOnlyList<Song>>? AddToMenu = null, Func<Song, bool>? Queues = null);

/// The songs of a page, under the page's own header and over its footer, which scroll with them. A ListView: only the
/// rows that can be seen are made, and Ctrl, Shift and Ctrl+A select. Its entries are songs, and titles (days) as strings.
public sealed partial class SongTable : Grid
{
    private const int AskForMoreBefore = 20;
    private const int MostReplaced = 100;
    private const string Slot =
        """<DataTemplate xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"><ContentControl HorizontalContentAlignment="Stretch" IsTabStop="False"/></DataTemplate>""";

    private readonly UiContext context;
    private readonly SongTableOptions options;
    private readonly ListView list;
    private ObservableCollection<object> entries = [];
    private Func<MoreState>? more;
    private Action? loadMore;

    public SongTable(UiContext context, string name, SongTableOptions options)
    {
        this.context = context;
        this.options = options;
        list = new ListView
        {
            SelectionMode = ListViewSelectionMode.Extended,
            ItemTemplate = (DataTemplate)XamlReader.Load(Slot),
            Padding = new Thickness(0, Theme.Margin, 0, BoomPage.BottomRoom),
        }.Id($"{name}.List");
        AutomationProperties.SetName(list, "Songs");
        list.ContainerContentChanging += Fill;
        list.AddHandler(KeyDownEvent, new KeyEventHandler(Keys), handledEventsToo: true);
        list.ContextRequested += OpenMenu;
        Children.Add(list);
    }

    public UIElement Header { set => list.Header = value; }
    public UIElement Footer { set => list.Footer = value; }

    public void WhenNear(Func<MoreState> more, Action loadMore) => (this.more, this.loadMore) = (more, loadMore);

    /// Entries added, taken away or changed here and there keep the place and the selection; anything else starts the list anew.
    public void Show(IReadOnlyList<object> now)
    {
        if (entries.Count > 0 && now.Count >= entries.Count && IsWithin(entries, now))
        {
            for (var i = 0; i < now.Count; i++)
                if (i >= entries.Count || !Equals(entries[i], now[i])) entries.Insert(i, now[i]);
        }
        else if (now.Count > 0 && IsWithin(now, entries))
        {
            for (var i = 0; i < entries.Count; i++)
                while (i < entries.Count && (i >= now.Count || !Equals(entries[i], now[i]))) entries.RemoveAt(i);
        }
        else if (now.Count > 0 && now.Count == entries.Count && now.Where((it, i) => !Equals(it, entries[i])).Take(MostReplaced + 1).Count() <= MostReplaced)
        {
            for (var i = 0; i < now.Count; i++)
                if (!Equals(entries[i], now[i])) entries[i] = now[i];
        }
        else
        {
            list.ItemsSource = entries = new ObservableCollection<object>(now);
            return;
        }
        Refresh();
    }

    /// The rows in sight say their number and their fact anew: a song taken out moves all that follow.
    private void Refresh()
    {
        if (list.ItemsPanelRoot is not { } panel) return;
        foreach (var container in panel.Children.OfType<ListViewItem>())
            if (list.IndexFromContainer(container) is >= 0 and var index && entries[index] is Song song
                && (container.ContentTemplateRoot as ContentControl)?.Content is TrackRow row) row.Show(song, index + 1);
    }

    /// Whether all of the first stand in the second, in their order.
    private static bool IsWithin(IReadOnlyList<object> part, IReadOnlyList<object> whole)
    {
        var found = 0;
        for (var i = 0; found < part.Count && i < whole.Count; i++)
            if (Equals(part[found], whole[i])) found++;
        return found == part.Count;
    }

    private IEnumerable<Song> Songs => entries.OfType<Song>();

    private void Fill(ListViewBase sender, ContainerContentChangingEventArgs args)
    {
        if (args.InRecycleQueue || args.ItemContainer.ContentTemplateRoot is not ContentControl slot) return;
        args.Handled = true;
        var container = args.ItemContainer;
        container.HorizontalContentAlignment = HorizontalAlignment.Stretch;
        container.Padding = new Thickness(Theme.Margin, 0, Theme.Margin - 8, 0);
        var isTitle = args.Item is string;
        container.IsHitTestVisible = container.IsTabStop = !isTitle;
        // On the container: a plain panel is not in UI Automation's tree.
        AutomationProperties.SetAutomationId(container, isTitle ? "" : "row.song");
        if (args.Item is string title)
        {
            slot.Content = Ui.Header(title);
            AutomationProperties.SetName(container, title);
        }
        else
        {
            var song = (Song)args.Item;
            var row = slot.Content as TrackRow ?? new TrackRow(context, options, Play, row => Menu(row)?.ShowAt(row));
            slot.Content = row;
            row.Show(song, args.ItemIndex + 1);
            AutomationProperties.SetName(container, $"{song.Title}, {song.ArtistLine}");
        }
        // Not while the list is laying itself out: more songs would change it under its feet.
        if (args.ItemIndex >= entries.Count - AskForMoreBefore && more?.Invoke() is MoreState.Ready)
            DispatcherQueue.TryEnqueue(() => loadMore?.Invoke());
    }

    private void Play(Song song) => context.Actions.Tap(new MusicItem.OfSong(song),
        options.Source?.Invoke() is { } source ? new PlayContext.List(() => [.. Songs.Where(it => it == song || options.Queues?.Invoke(it) != false)], source) : null);

    private void Keys(object sender, KeyRoutedEventArgs key)
    {
        if (key.Key != VirtualKey.Enter || key.OriginalSource is not ListViewItem container) return;
        var index = list.IndexFromContainer(container);
        if (index < 0 || entries[index] is not Song song) return;
        key.Handled = true;
        Play(song);
    }

    private void OpenMenu(UIElement sender, ContextRequestedEventArgs request)
    {
        if (ContainerOf(request.OriginalSource as DependencyObject) is not { } container
            || (container.ContentTemplateRoot as ContentControl)?.Content is not TrackRow row) return;
        if (Menu(row) is not { } menu) return;
        request.Handled = true;
        if (request.TryGetPosition(container, out var point)) menu.ShowAt(container, point);
        else menu.ShowAt(container);
    }

    private static ListViewItem? ContainerOf(DependencyObject? from)
    {
        while (from is not null and not ListViewItem) from = VisualTreeHelper.GetParent(from);
        return from as ListViewItem;
    }

    /// For the selection, or for the row alone when it is not part of it.
    private MenuFlyout? Menu(TrackRow row)
    {
        if (row.Song is not { } song || ContainerOf(row) is not { } container) return null;
        var index = list.IndexFromContainer(container);
        if (index < 0 || index >= entries.Count) return null;
        if (!list.SelectedRanges.Any(it => index >= it.FirstIndex && index <= it.LastIndex)) list.SelectedIndex = index;
        IReadOnlyList<Song> chosen = [.. list.SelectedRanges.OrderBy(it => it.FirstIndex)
            .SelectMany(it => Enumerable.Range(it.FirstIndex, (int)it.Length))
            .Where(it => it < entries.Count).Select(it => entries[it]).OfType<Song>()];
        var menu = ItemMenus.For(new MusicItem.OfSong(song), context, chosen);
        options.AddToMenu?.Invoke(menu, chosen);
        return menu;
    }

    /// One row, made once and given another song as the list scrolls. Columns give way as the window narrows.
    private sealed partial class TrackRow : Grid
    {
        private const double AlbumFrom = 640;
        private const double FactFrom = 760;

        private readonly UiContext context;
        private readonly SongTableOptions options;
        private readonly TextBlock number = new() { Width = 32, TextAlignment = TextAlignment.Center, VerticalAlignment = VerticalAlignment.Center };
        private readonly Grid numbered = new() { VerticalAlignment = VerticalAlignment.Center };
        private readonly Button playButton;
        private readonly Grid picture = new() { VerticalAlignment = VerticalAlignment.Center };
        private readonly Cover cover = new();
        private readonly CoverVeil veil;
        private readonly TextBlock title = new TextBlock { Style = Theme.Style("BoomRowTitle") }.Trimmed();
        private readonly ExplicitBadge badge = new();
        private readonly TextBlock artists = Ui.Secondary("").Trimmed();
        private readonly ItemMarks marks;
        private readonly TextBlock album = Ui.Secondary("").Trimmed();
        private readonly TextBlock fact = Ui.Secondary("").Trimmed();
        private readonly TextBlock length = Ui.Secondary("");
        private bool isUnderPointer;

        public TrackRow(UiContext context, SongTableOptions options, Action<Song> play, Action<TrackRow> menu)
        {
            (this.context, this.options) = (context, options);
            Height = Ui.RowHeight;
            ColumnSpacing = Theme.RowSpacing;
            Background = new SolidColorBrush(Microsoft.UI.Colors.Transparent);
            veil = new CoverVeil(context, 14);
            marks = new ItemMarks(context);
            picture.Children.Add(cover);
            picture.Children.Add(veil);
            var texts = new StackPanel { VerticalAlignment = VerticalAlignment.Center, Children = { ItemRow.Line(title, badge), ItemRow.Line(artists, marks) } };
            var playButton = Ui.Icon(Glyphs.Play, "Play", () => { if (Song is { } song) play(song); });
            var more = Ui.Icon(Glyphs.More, "More", () => menu(this));
            playButton.IsTabStop = more.IsTabStop = false;
            // Play takes the place of the number, or stands on the cover, so that a row begins at the page's margin.
            numbered.Children.Add(number);
            (options.Numbered ? numbered : picture).Children.Add(playButton);
            playButton.HorizontalAlignment = HorizontalAlignment.Center;
            if (!options.Numbered) playButton.Foreground = new SolidColorBrush(Microsoft.UI.Colors.White);
            var lead = new StackPanel { Orientation = Orientation.Horizontal, Spacing = Theme.RowSpacing, Children = { numbered, picture } };
            var widths = new[] { GridLength.Auto, new GridLength(3, GridUnitType.Star), GridLength.Auto, GridLength.Auto, GridLength.Auto, GridLength.Auto };
            foreach (var width in widths) ColumnDefinitions.Add(new ColumnDefinition { Width = width });
            var column = 0;
            foreach (var view in new FrameworkElement[] { lead, texts, album, fact, length, more })
            {
                view.VerticalAlignment = VerticalAlignment.Center;
                SetColumn(view, column++);
                Children.Add(view);
            }
            fact.MinWidth = 80;
            length.MinWidth = 44;
            DoubleTapped += (_, tap) =>
            {
                if (Song is not { } song) return;
                tap.Handled = true;
                play(song);
            };
            // The Play sign only under the pointer: the keyboard has Enter.
            this.playButton = playButton;
            playButton.Opacity = 0;
            PointerEntered += (_, _) => { isUnderPointer = true; TellPlaying(); };
            PointerExited += (_, _) => { isUnderPointer = false; TellPlaying(); };
            SizeChanged += (_, _) => Place();
            this.Follow(context.Services.Player.State, _ => TellPlaying());
        }

        public Song? Song { get; private set; }
        public void Show(Song song, int place)
        {
            Song = song;
            Opacity = song.IsAvailable ? 1 : 0.4;
            title.Text = song.Title;
            badge.Visibility = song.IsExplicit ? Visibility.Visible : Visibility.Collapsed;
            artists.Text = song.ArtistLine;
            album.Text = song.Album?.Name ?? "";
            fact.Text = options.Fact?.Invoke(song) ?? song.PlaysText ?? "";
            length.Text = song.Duration is { } seconds ? ItemTexts.Time(seconds) : "";
            number.Text = place.ToString();
            numbered.Visibility = options.Numbered || options.Ranked ? Visibility.Visible : Visibility.Collapsed;
            picture.Visibility = options.Numbered ? Visibility.Collapsed : Visibility.Visible;
            if (!options.Numbered)
            {
                cover.Show(song.Artwork, Theme.RowCover, Theme.CoverRadius, false, song.Kind == SongKind.Video ? Math.Round(Theme.RowCover * 16 / 9) : null);
                veil.CornerRadius = cover.CornerRadius;
            }
            marks.Show(new MusicItem.OfSong(song));
            Place();
            TellPlaying();
        }

        private void Place()
        {
            album.Visibility = !options.Numbered && ActualWidth >= AlbumFrom ? Visibility.Visible : Visibility.Collapsed;
            ColumnDefinitions[2].Width = album.Visibility == Visibility.Visible ? new GridLength(2, GridUnitType.Star) : GridLength.Auto;
            fact.Visibility = fact.Text.Length > 0 && ActualWidth >= (options.Fact is null ? FactFrom : 0) ? Visibility.Visible : Visibility.Collapsed;
        }

        private void TellPlaying()
        {
            if (Song is not { } song) return;
            var isCurrent = context.Services.Player.State.Value.Current?.VideoId == song.VideoId;
            title.Style = Theme.Style(isCurrent ? "BoomRowTitlePlaying" : "BoomRowTitle");
            number.Style = Theme.Style(isCurrent ? "BodyStrongTextBlockStyle" : "BoomSecondary");
            var offersPlay = isUnderPointer && song.IsAvailable && (options.Numbered || !isCurrent);
            playButton.Opacity = offersPlay ? 1 : 0;
            number.Opacity = offersPlay && options.Numbered ? 0 : 1;
            veil.Show(isCurrent ? CoverVeil.Sign.Bars : isUnderPointer && song.IsAvailable ? CoverVeil.Sign.Shade : CoverVeil.Sign.None);
        }
    }
}
