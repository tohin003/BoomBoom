namespace BoomBoom.UI;

/// Up next, the lyrics and related music, beside the pages.
public sealed partial class SidePanelView : UserControl
{
    private readonly PlayerSides sides;

    public SidePanelView(UiContext context)
    {
        sides = new PlayerSides(context, "panel", isLarge: false, which => context.Navigator.ShowPanel(which));
        var close = Ui.Icon(Glyphs.Close, "Close", () => context.Navigator.ShowPanel(null), 28).Id("panel.Close");
        close.HorizontalAlignment = HorizontalAlignment.Right;
        close.VerticalAlignment = VerticalAlignment.Top;
        close.Margin = new Thickness(0, 8, 8, 0);
        Content = new Grid { Padding = new Thickness(0, 8, 0, 0), Children = { sides, close } };
        IsTabStop = false;
        AutomationProperties.SetName(this, "Side panel");
    }

    /// Null when the panel is closed or covered: what it showed is let go, and nothing in it ticks.
    public void Show(SidePanel? panel) => sides.Show(panel);
}
