namespace BoomBoom.UI;

/// The place of the floating player bar. For now what is playing, and a button to stop it.
public sealed partial class PlayerBar : UserControl
{
    public PlayerBar(UiContext context)
    {
        var player = context.Services.Player;
        var title = Ui.Body("").Trimmed();
        var artist = Ui.Secondary("").Trimmed();
        var button = Ui.Icon(Glyphs.Play, "Play", player.TogglePlayPause).Id("player.playPause");
        var texts = new StackPanel { VerticalAlignment = VerticalAlignment.Center, Children = { title, artist } };
        var line = new Grid { ColumnSpacing = 12, Padding = new Thickness(16, 8, 16, 8), CornerRadius = new CornerRadius(Theme.CardRadius) };
        line.Themed(Panel.BackgroundProperty, "AcrylicInAppFillColorDefaultBrush");
        line.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        line.ColumnDefinitions.Add(new ColumnDefinition());
        line.Children.Add(button);
        Grid.SetColumn(texts, 1);
        line.Children.Add(texts);
        Content = line;
        MaxWidth = 720;
        this.Follow(player.State, state =>
        {
            Visibility = state.Current is null ? Visibility.Collapsed : Visibility.Visible;
            title.Text = state.Current?.Title ?? "";
            artist.Text = state.Current?.ArtistLine ?? "";
            ((FontIcon)button.Content).Glyph = state.IsPlayingOrAboutTo ? Glyphs.Pause : Glyphs.Play;
            button.Named(state.IsPlayingOrAboutTo ? "Pause" : "Play");
        });
    }
}
