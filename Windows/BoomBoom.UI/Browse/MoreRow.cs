namespace BoomBoom.UI;

/// The foot of a list that grows: a ring while the next part comes, a button after it could not, else nothing.
public sealed partial class MoreRow : ContentControl
{
    private readonly string name;
    private readonly Action loadMore;
    private MoreState? shown;

    public MoreRow(string name, Action loadMore)
    {
        (this.name, this.loadMore) = (name, loadMore);
        IsTabStop = false;
        HorizontalAlignment = HorizontalAlignment.Stretch;
        HorizontalContentAlignment = HorizontalAlignment.Center;
        Margin = new Thickness(0, Theme.ShelfSpacing, 0, 0);
        MinHeight = 32;
    }

    public void Show(MoreState state)
    {
        if (state == shown) return;
        shown = state;
        Content = state switch
        {
            MoreState.Failed => Ui.Pill("Couldn't load more. Try again", Glyphs.Refresh, loadMore).Id($"{name}.MoreRetry"),
            MoreState.Loading => new ProgressRing { Width = 24, Height = 24 },
            // No ring that turns below the window's edge, where nobody sees it.
            _ => null,
        };
    }

    /// Asks for the next part when the end of the list is near, also when it does not fill the window.
    public static void WhenNear(ScrollViewer list, FrameworkElement content, Func<MoreState> more, Action loadMore)
    {
        void Look()
        {
            if (more() is MoreState.Ready && list.ViewportHeight > 0
                && list.ExtentHeight - list.VerticalOffset - list.ViewportHeight < 1.5 * list.ViewportHeight) loadMore();
        }
        list.ViewChanged += (_, _) => Look();
        content.SizeChanged += (_, _) => Look();
    }
}
