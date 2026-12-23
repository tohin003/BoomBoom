namespace BoomBoom.UI;

/// Lyrics, Up next or Related under a switch between them: in the side panel and in Now Playing. Only the one shown is
/// made, and none while nothing is to be seen.
internal sealed partial class PlayerSides : Grid
{
    private readonly UiContext context;
    private readonly bool isLarge;
    private readonly SelectorBar bar = new() { HorizontalAlignment = HorizontalAlignment.Center };
    private readonly ContentControl host = new()
    {
        IsTabStop = false, HorizontalContentAlignment = HorizontalAlignment.Stretch, VerticalContentAlignment = VerticalAlignment.Stretch,
    };
    private readonly Dictionary<SidePanel, SelectorBarItem> tabs = [];
    private SidePanel? shown;

    /// <param name="choose">The listener picked a tab.</param>
    public PlayerSides(UiContext context, string id, bool isLarge, Action<SidePanel> choose)
    {
        (this.context, this.isLarge) = (context, isLarge);
        RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
        RowDefinitions.Add(new RowDefinition());
        foreach (var (which, name, key) in new[]
        {
            (SidePanel.Lyrics, "Lyrics", "lyrics"), (SidePanel.UpNext, "Up next", "upnext"), (SidePanel.Related, "Related", "related"),
        })
        {
            var tab = new SelectorBarItem { Text = name }.Id($"{id}.tab.{key}");
            tabs[which] = tab;
            bar.Items.Add(tab);
        }
        bar.SelectionChanged += (_, _) =>
        {
            var picked = tabs.FirstOrDefault(it => ReferenceEquals(it.Value, bar.SelectedItem));
            if (picked.Value is not null && shown is not null && picked.Key != shown) choose(picked.Key);
        };
        SetRow(host, 1);
        Children.Add(bar);
        Children.Add(host);
    }

    public void Show(SidePanel? panel)
    {
        if (panel == shown) return;
        shown = panel;
        host.Content = panel switch
        {
            SidePanel.Lyrics => new LyricsView(context, isLarge),
            SidePanel.UpNext => new UpNextView(context),
            SidePanel.Related => new RelatedView(context),
            _ => null,
        };
        if (panel is { } which) bar.SelectedItem = tabs[which];
    }
}
