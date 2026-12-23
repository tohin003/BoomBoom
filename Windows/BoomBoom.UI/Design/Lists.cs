using Microsoft.UI.Xaml.Input;

namespace BoomBoom.UI.Design;

/// Rows and cards that are used again: a list makes as many as show, and fills them with other items as it scrolls.
/// Each list needs one of its own.
public sealed partial class Recycler(Func<FrameworkElement> make, Action<FrameworkElement, object> fill) : IElementFactory
{
    private readonly Stack<FrameworkElement> spare = new();

    public UIElement GetElement(ElementFactoryGetArgs args)
    {
        var view = spare.TryPop(out var used) ? used : make();
        fill(view, args.Data);
        return view;
    }

    public void RecycleElement(ElementFactoryRecycleArgs args) => spare.Push((FrameworkElement)args.Element);
}

/// Cards or columns side by side, as wide as the page: whole ones only, with two arrows for a mouse that has no way to
/// the side. The owner puts `Arrows` where its heading is.
public sealed partial class Carousel : Grid
{
    /// Room above and below for what a card shows around itself under the pointer; the row takes it from the page.
    private const double Edge = 6;

    private readonly Func<double, (double Card, double Gap)> sizes;
    private readonly Func<double, double> height;
    private readonly StackLayout layout = new() { Orientation = Orientation.Horizontal };
    private readonly ItemsRepeater repeater;
    private readonly ScrollViewer scroller;
    private readonly Button previous;
    private readonly Button next;
    private List<object> items = [];
    private (double Card, double Gap) size;

    /// <param name="sizes">The width of a card and the gap after it, for the page's width without its margins.</param>
    /// <param name="height">The height of the row for such a card.</param>
    public Carousel(Func<double, (double Card, double Gap)> sizes, Func<double, double> height,
        Func<FrameworkElement> make, Action<FrameworkElement, object, double> fill)
    {
        this.sizes = sizes;
        this.height = height;
        Margin = new Thickness(0, -Edge, 0, -Edge);
        repeater = new ItemsRepeater
        {
            Layout = layout,
            Margin = new Thickness(Theme.Margin, Edge, Theme.Margin, Edge),
            ItemTemplate = new Recycler(make, (view, item) => fill(view, item, size.Card)),
            TabFocusNavigation = KeyboardNavigationMode.Once,
            XYFocusKeyboardNavigation = XYFocusKeyboardNavigationMode.Enabled,
        };
        var ground = new Grid { Background = new SolidColorBrush(Microsoft.UI.Colors.Transparent), Children = { repeater } };
        ground.PassesWheelOn();
        scroller = new ScrollViewer
        {
            Content = ground,
            HorizontalScrollMode = ScrollMode.Enabled,
            HorizontalScrollBarVisibility = ScrollBarVisibility.Hidden,
            VerticalScrollMode = ScrollMode.Disabled,
            VerticalScrollBarVisibility = ScrollBarVisibility.Disabled,
            ZoomMode = ZoomMode.Disabled,
            IsTabStop = false,
        };
        scroller.ViewChanged += (_, _) => TellArrows();
        ground.SizeChanged += (_, _) => TellArrows();
        Children.Add(scroller);

        previous = Ui.Icon(Glyphs.Left, "Previous", () => Turn(-1), 28);
        next = Ui.Icon(Glyphs.Right, "Next", () => Turn(1), 28);
        previous.IsTabStop = next.IsTabStop = false;
        Arrows.Children.Add(previous);
        Arrows.Children.Add(next);
        SizeChanged += (_, change) => { if (change.NewSize.Width != change.PreviousSize.Width) Measure(); };
    }

    public StackPanel Arrows { get; } = new() { Orientation = Orientation.Horizontal, Spacing = 4, VerticalAlignment = VerticalAlignment.Bottom };

    public void Show(IEnumerable<object> items)
    {
        this.items = [.. items];
        if (size.Card > 0) Fill();
        else Measure();
    }

    private void Measure()
    {
        if (ActualWidth <= 2 * Theme.Margin) return;
        var now = sizes(ActualWidth - 2 * Theme.Margin);
        if (now == size) return;
        size = now;
        layout.Spacing = now.Gap;
        // Said, not left to the list: one that is out of sight has made no card yet, and would be flat.
        Height = height(now.Card) + 2 * Edge;
        Fill();
    }

    private void Fill()
    {
        // The same list again would change nothing: the cards have to be filled at their new size.
        repeater.ItemsSource = null;
        repeater.ItemsSource = items;
        TellArrows();
    }

    private void Turn(int direction)
    {
        var step = size.Card + size.Gap;
        var cards = Math.Max(1, Math.Floor((ActualWidth - 2 * Theme.Margin + size.Gap + 1) / step));
        var card = Math.Round(scroller.HorizontalOffset / step) + direction * cards;
        scroller.ChangeView(Math.Clamp(card * step, 0, scroller.ScrollableWidth), null, null, !Ui.HasAnimations);
    }

    private void TellArrows()
    {
        Arrows.Visibility = scroller.ScrollableWidth > 1 ? Visibility.Visible : Visibility.Collapsed;
        previous.IsEnabled = scroller.HorizontalOffset > 1;
        next.IsEnabled = scroller.HorizontalOffset < scroller.ScrollableWidth - 1;
    }
}

public static class Scrolling
{
    /// The wheel over a list that scrolls to the side moves the page, as it does beside the list; with Shift, or a wheel
    /// that tilts, it moves the list. Windows alone would turn every wheel into a movement to the side.
    public static void PassesWheelOn(this FrameworkElement content)
    {
        ScrollViewer? page = null;
        double target = 0;
        long last = 0;
        content.PointerWheelChanged += (_, turn) =>
        {
            var wheel = turn.GetCurrentPoint(content).Properties;
            if (wheel.IsHorizontalMouseWheel || turn.KeyModifiers.HasFlag(Windows.System.VirtualKeyModifiers.Shift)) return;
            page ??= PageOf(content);
            if (page is null) return;
            turn.Handled = true;
            // A quick wheel turns again before the page has arrived: count from where it is going.
            var from = Environment.TickCount64 - last < 250 ? target : page.VerticalOffset;
            last = Environment.TickCount64;
            target = Math.Clamp(from - wheel.MouseWheelDelta, 0, page.ScrollableHeight);
            page.ChangeView(null, target, null, !Ui.HasAnimations);
        };
    }

    /// The nearest list around this one that scrolls up and down.
    private static ScrollViewer? PageOf(DependencyObject view)
    {
        for (var up = VisualTreeHelper.GetParent(view); up is not null; up = VisualTreeHelper.GetParent(up))
            if (up is ScrollViewer { VerticalScrollMode: not ScrollMode.Disabled } page) return page;
        return null;
    }
}
