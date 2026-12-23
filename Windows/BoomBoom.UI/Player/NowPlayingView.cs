namespace BoomBoom.UI;

/// The place of the full Now Playing. It covers the pages and the sidebar while it is open.
public sealed partial class NowPlayingView : UserControl
{
    public NowPlayingView(UiContext context)
    {
        var title = Ui.Title("").Id("nowPlaying.Title");
        var close = Ui.Icon(Glyphs.Close, "Close", context.Navigator.CloseNowPlaying).Id("nowPlaying.Close");
        close.HorizontalAlignment = HorizontalAlignment.Right;
        close.VerticalAlignment = VerticalAlignment.Top;
        var ground = new Grid
        {
            Padding = new Thickness(Theme.Margin),
            Children =
            {
                new StackPanel { Spacing = 8, VerticalAlignment = VerticalAlignment.Center, Children = { title, Ui.Secondary("This page is being made") } },
                close,
            },
        };
        ground.Themed(Panel.BackgroundProperty, "SolidBackgroundFillColorBaseBrush");
        Content = ground;
        this.Follow(context.Services.Player.State, state => title.Text = state.Current?.Title ?? "Nothing is playing");
    }
}
