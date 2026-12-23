namespace BoomBoom.UI;

/// Explore's three ways further: New releases, Charts and Moods & genres, side by side.
public static class ExploreEntries
{
    public static UIElement Make(UiContext context)
    {
        var line = new Grid { ColumnSpacing = 12, Margin = new Thickness(Theme.Margin, 0, Theme.Margin, 0) };
        (string Text, string Glyph, string Id, Action Open)[] entries =
        [
            ("New releases", Glyphs.Star, "explore.NewReleases", () => context.Navigator.OpenEndpoint(new BrowseEndpoint("FEmusic_new_releases"), "New releases")),
            ("Charts", Glyphs.Explore, "explore.Charts", () => context.Navigator.Open(new Route.Charts())),
            ("Moods & genres", Glyphs.Song, "explore.Moods", () => context.Navigator.Open(new Route.Moods())),
        ];
        foreach (var (text, glyph, id, open) in entries)
        {
            var sign = Ui.Glyph(glyph, 20).Themed(IconElement.ForegroundProperty, "BoomAccentText");
            var words = Ui.Body(text).Trimmed(lines: 2);
            words.VerticalAlignment = VerticalAlignment.Center;
            var inside = new Grid { ColumnSpacing = 12 };
            inside.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
            inside.ColumnDefinitions.Add(new ColumnDefinition());
            inside.Children.Add(sign);
            Grid.SetColumn(words, 1);
            inside.Children.Add(words);
            var button = new Button
            {
                Content = inside, MinHeight = 52, Padding = new Thickness(14, 8, 14, 8),
                HorizontalAlignment = HorizontalAlignment.Stretch, HorizontalContentAlignment = HorizontalAlignment.Left,
            }.Id(id);
            AutomationProperties.SetName(button, text);
            button.Click += (_, _) => open();
            Grid.SetColumn(button, line.ColumnDefinitions.Count);
            line.ColumnDefinitions.Add(new ColumnDefinition());
            line.Children.Add(button);
        }
        return line;
    }
}
