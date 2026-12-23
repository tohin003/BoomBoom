using Windows.UI;
using Windows.UI.ViewManagement;

namespace BoomBoom.UI;

/// The mood and genre tiles, in titled groups. Each opens its page.
public sealed partial class MoodsPage : BoomPage
{
    private const double TileFrom = 180;
    private const double TileHeight = 76;
    private const double Gap = 12;

    private readonly MoodsModel model;
    private readonly PageState state = new("moods");
    private IReadOnlyList<ChipGroup>? made;

    public MoodsPage(UiContext context) : base(context, new Route.Moods())
    {
        model = new MoodsModel(context.Services.Api);
        var title = Ui.Title("Moods & genres").Id("moods.Title");
        title.Margin = new Thickness(Theme.Margin, 0, Theme.Margin, 0);
        Content = new ScrollViewer
        {
            VerticalScrollBarVisibility = ScrollBarVisibility.Auto,
            Content = new StackPanel
            {
                Padding = new Thickness(0, Theme.Margin, 0, BottomRoom), Spacing = Theme.ShelfSpacing,
                Children = { title, state },
            },
        }.Id("moods.List");
        this.Follow(model.State, Show);
    }

    public override void Shown() => model.LoadIfNeeded();
    public override void Reload() => model.Load();

    private void Show(LoadState<IReadOnlyList<ChipGroup>> now)
    {
        switch (now)
        {
            case LoadState<IReadOnlyList<ChipGroup>>.Failed failed:
                state.Failed(failed.Message, model.Load);
                break;
            case LoadState<IReadOnlyList<ChipGroup>>.Loaded { Value.Count: 0 }:
                state.Empty("Nothing here yet", Glyphs.Song);
                break;
            case LoadState<IReadOnlyList<ChipGroup>>.Loaded loaded:
                if (!ReferenceEquals(made, loaded.Value)) state.Show(Groups(made = loaded.Value));
                break;
            default:
                state.Loading();
                break;
        }
    }

    private StackPanel Groups(IReadOnlyList<ChipGroup> groups)
    {
        var all = new StackPanel { Spacing = Theme.ShelfSpacing };
        foreach (var group in groups)
        {
            var heading = Ui.Header(group.Title);
            var tiles = new VariableSizedWrapGrid { Orientation = Orientation.Horizontal, ItemHeight = TileHeight + Gap, ItemWidth = TileFrom + Gap };
            foreach (var chip in group.Chips) tiles.Children.Add(Tile(chip));
            // Each tile carries its gap at the right and foot: the line takes the last one from the margin.
            tiles.Margin = new Thickness(0, 0, -Gap, -Gap);
            tiles.SizeChanged += (_, change) =>
            {
                if (change.NewSize.Width == change.PreviousSize.Width || change.NewSize.Width <= 0) return;
                var columns = Math.Max(2, (int)(change.NewSize.Width / (TileFrom + Gap)));
                tiles.ItemWidth = Math.Floor(change.NewSize.Width / columns);
                tiles.MaximumRowsOrColumns = columns;
            };
            all.Children.Add(new StackPanel { Spacing = 14, Margin = new Thickness(Theme.Margin, 0, Theme.Margin, 0), Children = { heading, tiles } });
        }
        return all;
    }

    private Button Tile(Chip chip)
    {
        var words = new TextBlock { Text = chip.Title, Style = Theme.Style("BodyStrongTextBlockStyle") }.Trimmed(lines: 2);
        words.VerticalAlignment = VerticalAlignment.Bottom;
        var button = new Button
        {
            Content = words, Height = TileHeight, Margin = new Thickness(0, 0, Gap, Gap), Padding = new Thickness(12),
            HorizontalAlignment = HorizontalAlignment.Stretch, VerticalAlignment = VerticalAlignment.Stretch,
            HorizontalContentAlignment = HorizontalAlignment.Left, VerticalContentAlignment = VerticalAlignment.Stretch,
            CornerRadius = new CornerRadius(12),
        }.Id("mood.tile");
        AutomationProperties.SetName(button, chip.Title);
        // High contrast keeps Windows' own button; otherwise the mood's colour, dark enough for white words, in both themes.
        if (!new AccessibilitySettings().HighContrast)
        {
            var colour = chip.ColorHex ?? 0x777777;
            var white = new SolidColorBrush(Microsoft.UI.Colors.White);
            LinearGradientBrush Ground(double light)
            {
                Color At(double share)
                {
                    var (red, green, blue) = MoodTint.Of(colour, share * light);
                    return Color.FromArgb(255, red, green, blue);
                }
                var brush = new LinearGradientBrush { StartPoint = new(0, 0), EndPoint = new(1, 1) };
                brush.GradientStops.Add(new GradientStop { Color = At(1), Offset = 0 });
                brush.GradientStops.Add(new GradientStop { Color = At(0.62), Offset = 1 });
                return brush;
            }
            button.Resources["ButtonBackground"] = Ground(1);
            button.Resources["ButtonBackgroundPointerOver"] = Ground(0.8);
            button.Resources["ButtonBackgroundPressed"] = Ground(0.65);
            foreach (var key in (string[])["ButtonForeground", "ButtonForegroundPointerOver", "ButtonForegroundPressed"]) button.Resources[key] = white;
        }
        if (chip.Endpoint is { } endpoint) button.Click += (_, _) => Context.Navigator.OpenEndpoint(endpoint, chip.Title);
        else button.IsEnabled = false;
        return button;
    }
}
