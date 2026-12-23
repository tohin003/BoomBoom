using Microsoft.UI.Xaml.Input;

namespace BoomBoom.UI;

/// A Library section's playlists, albums or artists, as a grid of covers or as rows. Only those in sight are made.
internal sealed partial class LibraryItems : Grid
{
    private readonly UniformGridLayout grid = new() { ItemsJustification = UniformGridLayoutItemsJustification.Start };
    private readonly ItemsRepeater repeater = new() { XYFocusKeyboardNavigation = XYFocusKeyboardNavigationMode.Enabled };
    private readonly UiContext context;
    private readonly Func<MusicItem, Action<MenuFlyout>?> menu;
    private IReadOnlyList<MusicItem> items = [];
    private bool isGrid;
    private bool showsKind;
    private double cover = Theme.CardCover;

    public LibraryItems(UiContext context, Func<MusicItem, Action<MenuFlyout>?> menu)
    {
        (this.context, this.menu) = (context, menu);
        repeater.Margin = new Thickness(Theme.Margin, 0, Theme.Margin, 0);
        Children.Add(repeater);
        SizeChanged += (_, change) => { if (change.NewSize.Width != change.PreviousSize.Width) Lay(); };
    }

    public void Show(IReadOnlyList<MusicItem> now, bool asGrid, bool showsKind)
    {
        var isNew = asGrid != isGrid || showsKind != this.showsKind || repeater.ItemTemplate is null;
        // The same items again (a song was played) leave the covers alone.
        if (!isNew && now.SequenceEqual(items)) return;
        if (isNew)
        {
            (isGrid, this.showsKind) = (asGrid, showsKind);
            repeater.ItemsSource = null;
            repeater.Layout = asGrid ? grid : new StackLayout();
            repeater.ItemTemplate = asGrid
                ? new Recycler(() => new ItemCard(context), (view, item) =>
                {
                    view.Tag = menu((MusicItem)item);
                    ((ItemCard)view).Show((MusicItem)item, cover, this.showsKind, null);
                })
                : new Recycler(() => new ItemRow(context), (view, item) =>
                {
                    view.Tag = menu((MusicItem)item);
                    ((ItemRow)view).Show((MusicItem)item, new RowOptions(ShowsKind: this.showsKind));
                });
        }
        items = now;
        Lay();
    }

    private void Lay()
    {
        var room = ActualWidth - 2 * Theme.Margin;
        if (!isGrid)
        {
            // Said, not left to the list: one that is out of sight has made no row yet, and would be flat.
            Height = items.Count * Ui.RowHeight;
        }
        else
        {
            if (room <= 0) return;
            var (card, columns) = ShelfSizes.Grid(room, Theme.Margin, Theme.CardCover);
            cover = card;
            var line = ItemCard.HeightFor(card);
            (grid.MinItemWidth, grid.MinItemHeight) = (card, line);
            grid.MinColumnSpacing = grid.MinRowSpacing = Theme.Margin;
            grid.MaximumRowsOrColumns = columns;
            Height = Math.Max(0, (items.Count + columns - 1) / columns * (line + Theme.Margin) - Theme.Margin);
        }
        repeater.ItemsSource = null;
        repeater.ItemsSource = items.ToList();
    }
}
