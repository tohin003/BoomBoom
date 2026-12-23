using Microsoft.UI.Xaml.Automation.Peers;
using Microsoft.UI.Xaml.Controls.Primitives;

namespace BoomBoom.UI.Design;

/// A line of choices, at most one of them on. The page says which: a click only asks.
public sealed partial class ChipBar : UserControl
{
    private readonly StackPanel line = new() { Orientation = Orientation.Horizontal, Spacing = 8, Padding = new Thickness(Theme.Margin, 0, Theme.Margin, 0) };
    private readonly Action<int> choose;
    private IReadOnlyList<string> titles = [];

    public ChipBar(Action<int> choose)
    {
        this.choose = choose;
        line.Background = new SolidColorBrush(Microsoft.UI.Colors.Transparent);
        line.PassesWheelOn();
        Content = new ScrollViewer
        {
            Content = line,
            HorizontalScrollMode = ScrollMode.Enabled,
            HorizontalScrollBarVisibility = ScrollBarVisibility.Hidden,
            VerticalScrollMode = ScrollMode.Disabled,
            VerticalScrollBarVisibility = ScrollBarVisibility.Disabled,
            IsTabStop = false,
        };
    }

    // A plain UserControl is not in UI Automation's tree: a screen reader hears the chips as one group.
    protected override AutomationPeer OnCreateAutomationPeer() => new Peer(this);

    private sealed partial class Peer(ChipBar bar) : FrameworkElementAutomationPeer(bar)
    {
        protected override AutomationControlType GetAutomationControlTypeCore() => AutomationControlType.Group;
        protected override bool IsControlElementCore() => true;
        protected override bool IsContentElementCore() => true;
    }

    public void Show(IReadOnlyList<string> titles, int? selected)
    {
        if (!titles.SequenceEqual(this.titles))
        {
            this.titles = titles;
            line.Children.Clear();
            for (var i = 0; i < titles.Count; i++)
            {
                var index = i;
                var chip = new ToggleButton { Content = titles[i], CornerRadius = new CornerRadius(16), Padding = new Thickness(14, 5, 14, 6) }
                    .Id($"chip.{i}");
                chip.Click += (_, _) => choose(index);
                line.Children.Add(chip);
            }
        }
        for (var i = 0; i < line.Children.Count; i++) ((ToggleButton)line.Children[i]).IsChecked = i == selected;
        Visibility = titles.Count > 0 ? Visibility.Visible : Visibility.Collapsed;
    }
}
