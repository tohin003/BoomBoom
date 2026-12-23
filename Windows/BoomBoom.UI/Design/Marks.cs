using System.Numerics;
using Microsoft.UI.Composition;
using Microsoft.UI.Xaml.Hosting;
using Microsoft.UI.Xaml.Shapes;

namespace BoomBoom.UI.Design;

/// The three bars of what is playing. They move on the compositor, and only while they can be seen.
public sealed partial class PlayingBars : StackPanel
{
    private readonly UiContext context;
    private readonly double high;
    private bool isOn;
    /// Null until they were set for the first time.
    private bool? isMoving;

    public PlayingBars(UiContext context, double height = 14, bool isOverCover = false)
    {
        this.context = context;
        high = height;
        Visibility = Visibility.Collapsed;
        Orientation = Orientation.Horizontal;
        Spacing = 2;
        HorizontalAlignment = HorizontalAlignment.Center;
        VerticalAlignment = VerticalAlignment.Center;
        for (var i = 0; i < 3; i++)
        {
            var bar = new Rectangle { Width = Math.Round(height / 4.5), Height = height, RadiusX = 1, RadiusY = 1 };
            if (isOverCover) bar.Fill = new SolidColorBrush(Theme.Accent);
            else bar.Themed(Shape.FillProperty, "BoomAccentText");
            Children.Add(bar);
        }
        this.Follow(context.IsVisible, _ => Move());
        this.Follow(context.Services.Player.State, _ => Move());
        Unloaded += (_, _) => Move();
    }

    public void Show(bool isOn)
    {
        this.isOn = isOn;
        Visibility = isOn ? Visibility.Visible : Visibility.Collapsed;
        Move();
    }

    private void Move()
    {
        var moves = isOn && IsLoaded && context.IsVisible.Value && context.Services.Player.IsPlayingOrAboutTo && Ui.HasAnimations;
        if (moves == isMoving) return;
        isMoving = moves;
        for (var i = 0; i < Children.Count; i++)
        {
            var visual = ElementCompositionPreview.GetElementVisual(Children[i]);
            visual.CenterPoint = new Vector3(0, (float)high, 0);
            if (!moves)
            {
                visual.StopAnimation("Scale.Y");
                visual.Scale = new Vector3(1, i == 1 ? 1 : 0.55f, 1);
                continue;
            }
            var wave = visual.Compositor.CreateScalarKeyFrameAnimation();
            wave.InsertKeyFrame(0, 0.3f);
            wave.InsertKeyFrame(0.5f, 1);
            wave.InsertKeyFrame(1, 0.3f);
            wave.Duration = TimeSpan.FromMilliseconds(720 + i * 170);
            wave.IterationBehavior = AnimationIterationBehavior.Forever;
            visual.StartAnimation("Scale.Y", wave);
        }
    }
}

/// The small signs beside a second line: downloaded (or on its way, or failed), and in one of the listener's playlists.
public sealed partial class ItemMarks : StackPanel
{
    private readonly UiContext context;
    private readonly FontIcon download = Ui.Glyph(Glyphs.Downloaded, 12);
    private readonly FontIcon saved = Ui.Glyph(Glyphs.Playlist, 12);
    private MusicItem? item;

    public ItemMarks(UiContext context)
    {
        this.context = context;
        Orientation = Orientation.Horizontal;
        Spacing = 5;
        VerticalAlignment = VerticalAlignment.Center;
        download.Themed(IconElement.ForegroundProperty, "BoomAccentText");
        saved.Themed(IconElement.ForegroundProperty, "TextFillColorSecondaryBrush");
        ToolTipService.SetToolTip(saved, "In one of your playlists");
        Children.Add(download);
        Children.Add(saved);
        this.Follow(context.Downloads.State, _ => Tell());
        this.Follow(context.Services.Playlists.State, _ => Tell());
    }

    public void Show(MusicItem item)
    {
        this.item = item;
        Tell();
    }

    /// For the name that is read out: "Downloaded", or nothing.
    public string Words { get; private set; } = "";

    private void Tell()
    {
        var state = item is null ? null : context.Marks.Of(item);
        Words = state is null ? "" : DownloadMarks.Words(state);
        download.Visibility = state is null ? Visibility.Collapsed : Visibility.Visible;
        if (state is not null)
        {
            download.Glyph = state switch
            {
                DownloadItem.Status.Downloaded => Glyphs.Downloaded,
                DownloadItem.Status.Failed => Glyphs.Warning,
                _ => Glyphs.Download,
            };
            ToolTipService.SetToolTip(download, Words);
        }
        var isSaved = item?.AsSong is { } song && context.Services.Playlists.IsSaved(song.VideoId);
        saved.Visibility = isSaved ? Visibility.Visible : Visibility.Collapsed;
    }
}

/// The "E" of a song with strong language.
public sealed partial class ExplicitBadge : Grid
{
    public ExplicitBadge()
    {
        Width = 14;
        Height = 14;
        CornerRadius = new CornerRadius(3);
        VerticalAlignment = VerticalAlignment.Center;
        this.Themed(BackgroundProperty, "ControlStrongFillColorDefaultBrush");
        var letter = new TextBlock
        {
            Text = "E", FontSize = 9, IsTextScaleFactorEnabled = false,
            HorizontalAlignment = HorizontalAlignment.Center, VerticalAlignment = VerticalAlignment.Center,
        }.Themed(TextBlock.ForegroundProperty, "TextFillColorInverseBrush");
        Children.Add(letter);
        ToolTipService.SetToolTip(this, "Explicit");
    }
}
