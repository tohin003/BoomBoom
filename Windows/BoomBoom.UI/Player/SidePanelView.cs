namespace BoomBoom.UI;

/// The place of Up next, the lyrics and related music.
public sealed partial class SidePanelView : UserControl
{
    private readonly TextBlock title = Ui.Header("");

    public SidePanelView(UiContext context)
    {
        var close = Ui.Icon(Glyphs.Close, "Close", () => context.Navigator.ShowPanel(null)).Id("panel.Close");
        close.HorizontalAlignment = HorizontalAlignment.Right;
        close.VerticalAlignment = VerticalAlignment.Top;
        Content = new Grid
        {
            Padding = new Thickness(16),
            Children = { new StackPanel { Spacing = 8, Children = { title, Ui.Secondary("This panel is being made") } }, close },
        };
    }

    public void Show(SidePanel panel) => title.Text = panel switch
    {
        SidePanel.UpNext => "Up next",
        SidePanel.Lyrics => "Lyrics",
        _ => "Related",
    };
}
