using System.Collections.ObjectModel;
using Microsoft.UI.Dispatching;
using Microsoft.UI.Input;
using Microsoft.UI.Xaml.Input;
using Microsoft.UI.Xaml.Markup;
using Windows.UI.Core;
using VirtualKey = Windows.System.VirtualKey;

namespace BoomBoom.UI;

/// The whole queue with the playing entry marked: drag to reorder, Delete removes, Alt+Up and Alt+Down move. It opens on
/// what is playing, and at its end stands the Autoplay switch.
internal sealed partial class UpNextView : UserControl
{
    private readonly UiContext context;
    private readonly PlayerStore player;
    private readonly TextBlock from = Ui.Secondary("").Trimmed();
    private readonly Button clear = new Button { Content = "Clear" }.Id("upnext.clear");
    private readonly ListView list;
    private readonly ToggleSwitch autoplay = new ToggleSwitch { OnContent = "", OffContent = "", MinWidth = 0 }.Id("upnext.autoplay");
    private readonly PageState state = new("upnext");
    private readonly Grid page;
    private ObservableCollection<QueueEntry> entries = [];
    private IReadOnlyList<QueueEntry>? shown;
    private bool isDragging;
    private bool hasOpened;

    public UpNextView(UiContext context)
    {
        this.context = context;
        player = context.Services.Player;
        IsTabStop = false;

        AutomationProperties.SetName(clear, "Clear up next");
        ToolTipService.SetToolTip(clear, "Clear Up next");
        clear.Click += (_, _) => player.ClearUpNext();
        var header = new Grid { ColumnSpacing = 12, Padding = new Thickness(16, 4, 12, 4), MinHeight = 40 };
        header.ColumnDefinitions.Add(new ColumnDefinition());
        header.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        from.VerticalAlignment = VerticalAlignment.Center;
        Grid.SetColumn(clear, 1);
        header.Children.Add(from);
        header.Children.Add(clear);

        list = new ListView
        {
            SelectionMode = ListViewSelectionMode.Single, IsItemClickEnabled = true,
            CanReorderItems = true, CanDragItems = true, AllowDrop = true,
            ItemTemplate = (DataTemplate)XamlReader.Load(
                """<DataTemplate xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"><Grid/></DataTemplate>"""),
            Footer = AutoplayRow(),
            Padding = new Thickness(0, 0, 0, 16),
        }.Id("upnext.List");
        AutomationProperties.SetName(list, "Up next");
        list.ContainerContentChanging += Fill;
        list.ItemClick += (_, click) =>
        {
            if (click.ClickedItem is QueueEntry entry && entry.Id != player.CurrentEntryId) player.Jump(entry.Id);
        };
        list.DragItemsStarting += (_, _) => isDragging = true;
        list.DragItemsCompleted += (_, drag) =>
        {
            isDragging = false;
            if (drag.Items is [QueueEntry dragged] && PlayerQueueMoves.Dragged(IndexOf(player.Queue, dragged.Id),
                IndexOf(entries, dragged.Id)) is { } move) player.MoveQueue([move.From], move.ToOffset);
            // What the player did not take is put back.
            shown = null;
            Show(player.State.Value);
        };
        list.PreviewKeyDown += Keys;
        list.ContextRequested += OpenMenu;

        page = new Grid();
        page.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
        page.RowDefinitions.Add(new RowDefinition());
        Grid.SetRow(list, 1);
        page.Children.Add(header);
        page.Children.Add(list);
        Content = state;

        this.Follow(player.State, Show);
        Loaded += (_, _) => DispatcherQueue.TryEnqueue(DispatcherQueuePriority.Low, OpenOnCurrent);
    }

    private Grid AutoplayRow()
    {
        var words = new StackPanel
        {
            VerticalAlignment = VerticalAlignment.Center,
            Children = { Ui.Body("Autoplay"), Ui.Secondary("Similar songs play when the queue ends").Trimmed(2) },
        };
        AutomationProperties.SetName(autoplay, "Autoplay");
        autoplay.Toggled += (_, _) =>
        {
            if (player.IsAutoplayEnabled != autoplay.IsOn) player.IsAutoplayEnabled = autoplay.IsOn;
        };
        var row = new Grid { ColumnSpacing = 12, Padding = new Thickness(16, 8, 12, 8) };
        row.ColumnDefinitions.Add(new ColumnDefinition());
        row.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        Grid.SetColumn(autoplay, 1);
        row.Children.Add(words);
        row.Children.Add(autoplay);
        return row;
    }

    private void Show(PlayerState now)
    {
        if (now.Queue.Count == 0)
        {
            (shown, entries, hasOpened) = (null, [], false);
            list.ItemsSource = null;
            state.Empty("Songs you play will show up here.", Glyphs.Song);
            return;
        }
        state.Show(page);
        from.Text = PlayerWords.PlayingFrom(now);
        clear.Visibility = now.CurrentIndex < now.Queue.Count - 1 ? Visibility.Visible : Visibility.Collapsed;
        autoplay.IsOn = now.IsAutoplayEnabled;
        if (isDragging) return;
        if (!ReferenceEquals(shown, now.Queue))
        {
            if (shown is null || !PlayerQueueMoves.TryPatch(entries, now.Queue))
                list.ItemsSource = entries = new ObservableCollection<QueueEntry>(now.Queue);
            shown = now.Queue;
        }
        var current = now.CurrentIndex ?? -1;
        if (list.ItemsPanelRoot is { } panel)
            foreach (var container in panel.Children.OfType<ListViewItem>()) Mark(container, current);
    }

    private void Fill(ListViewBase sender, ContainerContentChangingEventArgs args)
    {
        if (args.InRecycleQueue || args.Item is not QueueEntry entry || args.ItemContainer.ContentTemplateRoot is not Grid root) return;
        if (root.Children.Count == 0) root.Children.Add(new QueueRow(context));
        ((QueueRow)root.Children[0]).Show(entry.Song);
        args.ItemContainer.Id("queue.row");
        AutomationProperties.SetName(args.ItemContainer, $"{entry.Song.Title}, {entry.Song.ArtistLine}");
        args.ItemContainer.HorizontalContentAlignment = HorizontalAlignment.Stretch;
        Mark((ListViewItem)args.ItemContainer, player.CurrentIndex ?? -1, args.ItemIndex);
        args.Handled = true;
    }

    private void Mark(ListViewItem container, int current, int? at = null)
    {
        if (container.ContentTemplateRoot is not Grid { Children: [QueueRow row] }) return;
        var index = at ?? list.IndexFromContainer(container);
        row.Mark(index == current, index >= 0 && index < current);
        AutomationProperties.SetHelpText(container, index == current ? "Playing now" : "Plays this song");
    }

    /// Once, when the list is first on screen: the playing entry at the top, what played before scrolled away.
    private void OpenOnCurrent()
    {
        if (hasOpened || player.CurrentIndex is not { } index || index >= entries.Count) return;
        hasOpened = true;
        list.ScrollIntoView(entries[index], ScrollIntoViewAlignment.Leading);
    }

    private static int IndexOf(IReadOnlyList<QueueEntry> queue, Guid id)
    {
        for (var i = 0; i < queue.Count; i++)
            if (queue[i].Id == id) return i;
        return -1;
    }

    private void Keys(object sender, KeyRoutedEventArgs key)
    {
        var alt = InputKeyboardSource.GetKeyStateForCurrentThread(VirtualKey.Menu).HasFlag(CoreVirtualKeyStates.Down);
        var focused = XamlRoot is null ? null : FocusManager.GetFocusedElement(XamlRoot) as ListViewItem;
        if ((focused is null ? list.SelectedItem : list.ItemFromContainer(focused)) is not QueueEntry entry) return;
        if (key.Key == VirtualKey.Delete && entry.Id != player.CurrentEntryId)
        {
            player.RemoveFromQueue(new HashSet<Guid> { entry.Id });
            key.Handled = true;
        }
        else if (alt && key.Key is VirtualKey.Up or VirtualKey.Down)
        {
            key.Handled = true;
            if (PlayerQueueMoves.Keyed(IndexOf(player.Queue, entry.Id), key.Key == VirtualKey.Up ? -1 : 1, player.Queue.Count)
                is not { } move) return;
            player.MoveQueue([move.From], move.ToOffset);
            DispatcherQueue.TryEnqueue(DispatcherQueuePriority.Low, () => Select(entry.Id));
        }
    }

    /// The moved song keeps the keyboard.
    private void Select(Guid id)
    {
        var index = IndexOf(entries, id);
        if (index < 0) return;
        list.SelectedIndex = index;
        list.ScrollIntoView(entries[index]);
        list.UpdateLayout();
        (list.ContainerFromIndex(index) as ListViewItem)?.Focus(FocusState.Keyboard);
    }

    private void OpenMenu(UIElement sender, ContextRequestedEventArgs request)
    {
        var view = request.OriginalSource as DependencyObject;
        while (view is not null and not ListViewItem) view = VisualTreeHelper.GetParent(view);
        if (view is not ListViewItem container || list.ItemFromContainer(container) is not QueueEntry entry
            || entry.Id == player.CurrentEntryId) return;
        var menu = new MenuFlyout();
        menu.Add("Play now", Glyphs.Play, () => player.Jump(entry.Id));
        menu.Add("Play next", Glyphs.Next, () =>
        {
            if (PlayerQueueMoves.Next(IndexOf(player.Queue, entry.Id), player.CurrentIndex ?? -1) is { } move)
                player.MoveQueue([move.From], move.ToOffset);
        });
        menu.Add("Remove from queue", Glyphs.Remove, () => player.RemoveFromQueue(new HashSet<Guid> { entry.Id }));
        request.Handled = true;
        if (request.TryGetPosition(container, out var point)) menu.ShowAt(container, point);
        else menu.ShowAt(container);
    }

    /// A row of the queue. Made once and given another song as the list scrolls.
    private sealed partial class QueueRow : Grid
    {
        private readonly Cover cover = new();
        private readonly CoverVeil veil;
        private readonly TextBlock title = new TextBlock { Style = Theme.Style("BoomRowTitle") }.Trimmed();
        private readonly TextBlock artist = Ui.Secondary("").Trimmed();
        private readonly ItemMarks marks;
        private readonly TextBlock length = Ui.Secondary("");

        public QueueRow(UiContext context)
        {
            veil = new CoverVeil(context, 14);
            marks = new ItemMarks(context);
            ColumnSpacing = Theme.RowSpacing;
            Height = Ui.RowHeight;
            ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
            ColumnDefinitions.Add(new ColumnDefinition());
            ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
            var picture = new Grid { VerticalAlignment = VerticalAlignment.Center, Children = { cover, veil } };
            var words = new StackPanel { VerticalAlignment = VerticalAlignment.Center, Children = { title, ItemRow.Line(artist, marks) } };
            length.VerticalAlignment = VerticalAlignment.Center;
            SetColumn(words, 1);
            SetColumn(length, 2);
            Children.Add(picture);
            Children.Add(words);
            Children.Add(length);
        }

        public void Show(Song song)
        {
            cover.Show(song.Artwork, Theme.RowCover, Theme.CoverRadius);
            veil.CornerRadius = cover.CornerRadius;
            title.Text = song.Title;
            artist.Text = song.ArtistLine;
            marks.Show(new MusicItem.OfSong(song));
            length.Text = song.Duration is { } seconds ? ItemTexts.Time(seconds) : "";
        }

        public void Mark(bool isCurrent, bool isPast)
        {
            title.Style = Theme.Style(isCurrent ? "BoomRowTitlePlaying" : "BoomRowTitle");
            veil.Show(isCurrent ? CoverVeil.Sign.Bars : CoverVeil.Sign.None);
            Opacity = isPast ? 0.6 : 1;
        }
    }
}
