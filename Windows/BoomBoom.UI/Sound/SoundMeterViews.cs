using Microsoft.UI.Xaml.Automation.Peers;
using Microsoft.UI.Xaml.Automation.Provider;
using Microsoft.UI.Xaml.Shapes;
using Windows.Foundation;
using Path = Microsoft.UI.Xaml.Shapes.Path;

namespace BoomBoom.UI;

/// A bar that grows from its left end. Its scale is changed and never its width: no layout runs thirty times a second.
internal sealed partial class LevelBar : Grid
{
    private readonly (Rectangle Bar, ScaleTransform Scale)[] levels;

    /// <param name="opacities">One bar for each level, lying on each other.</param>
    public LevelBar(string brush, params double[] opacities)
    {
        Height = 6;
        CornerRadius = new CornerRadius(3);
        VerticalAlignment = VerticalAlignment.Center;
        // The grid's own round corners cut the bars.
        var ground = new Rectangle { RadiusX = 3, RadiusY = 3, Opacity = 0.14 }.Themed(Shape.FillProperty, "TextFillColorPrimaryBrush");
        Children.Add(ground);
        levels = [.. opacities.Select(opacity =>
        {
            var scale = new ScaleTransform { ScaleX = 0 };
            var bar = new Rectangle { Opacity = opacity, RenderTransform = scale }.Themed(Shape.FillProperty, brush);
            Children.Add(bar);
            return (bar, scale);
        })];
    }

    public void Show(int level, double share) => levels[level].Scale.ScaleX = share;
}

/// Left and right output, −60 to 0 dBFS: the average solid, the peak lighter, a mark that holds the peak. Past full scale
/// the end of the bar turns red.
internal sealed partial class OutputMeters : UserControl
{
    private static readonly float[] Marks = [-60, -30, -18, -12, -6, -3, 0];

    private readonly EqualizerStore equalizer;
    private readonly (LevelBar Bar, Rectangle Hold, TranslateTransform HoldPlace, Rectangle Clip)[] channels;
    private readonly Grid lanes = new() { RowSpacing = 4, Margin = new Thickness(18, 0, 0, 0) };
    private readonly Canvas marks = new();

    public OutputMeters(UiContext context, Control page)
    {
        equalizer = context.Services.Equalizer;
        IsTabStop = false;
        MinWidth = 160;
        this.Id("sound.output");
        AutomationProperties.SetName(this, "Output level");
        channels = [Channel(0), Channel(1)];
        var letters = new Grid { RowSpacing = 4 };
        for (var i = 0; i < 2; i++)
        {
            letters.RowDefinitions.Add(new RowDefinition { Height = new GridLength(12) });
            var letter = new TextBlock { Text = i == 0 ? "L" : "R", FontSize = 10, IsTextScaleFactorEnabled = false, LineHeight = 12, VerticalAlignment = VerticalAlignment.Center }
                .Themed(TextBlock.ForegroundProperty, "TextFillColorSecondaryBrush");
            AutomationProperties.SetAccessibilityView(letter, AccessibilityView.Raw);
            Grid.SetRow(letter, i);
            letters.Children.Add(letter);
        }
        foreach (var mark in Marks)
        {
            var word = Ui.Secondary(SoundWords.Whole(mark));
            AutomationProperties.SetAccessibilityView(word, AccessibilityView.Raw);
            marks.Children.Add(word);
        }
        marks.Height = 16 * Ui.TextScale;
        marks.Margin = new Thickness(18, 2, 0, 0);
        marks.SizeChanged += (_, _) => PlaceMarks();
        Content = new StackPanel { Children = { new Grid { Children = { letters, lanes } }, marks } };
        _ = new MeterWatch(this, page, context, Show);
    }

    private (LevelBar, Rectangle, TranslateTransform, Rectangle) Channel(int row)
    {
        var bar = new LevelBar("TextFillColorPrimaryBrush", 0.3, 0.5);
        var place = new TranslateTransform();
        var hold = new Rectangle { Width = 2, Height = 6, HorizontalAlignment = HorizontalAlignment.Left, RenderTransform = place }
            .Themed(Shape.FillProperty, "TextFillColorPrimaryBrush");
        var clip = new Rectangle { Width = 14, Height = 6, RadiusX = 3, RadiusY = 3, HorizontalAlignment = HorizontalAlignment.Right }
            .Themed(Shape.FillProperty, "SystemFillColorCriticalBrush");
        var lane = new Grid { Children = { bar, hold, clip } };
        lanes.RowDefinitions.Add(new RowDefinition { Height = new GridLength(12) });
        Grid.SetRow(lane, row);
        lanes.Children.Add(lane);
        return (bar, hold, place, clip);
    }

    private void Show(MeterState meter)
    {
        Show(channels[0], meter.Left, meter.RmsLeft, meter.HoldLeft, meter.IsClipping);
        Show(channels[1], meter.Right, meter.RmsRight, meter.HoldRight, meter.IsClipping);
    }

    private void Show((LevelBar Bar, Rectangle Hold, TranslateTransform HoldPlace, Rectangle Clip) channel, float peak, float average, float hold, bool isClipping)
    {
        channel.Bar.Show(0, SoundWords.MeterPlace(peak));
        channel.Bar.Show(1, SoundWords.MeterPlace(average));
        channel.Hold.Opacity = hold > LevelMeter.Floor + 1 ? 1 : 0;
        channel.HoldPlace.X = Math.Max(0, SoundWords.MeterPlace(hold) * lanes.ActualWidth - 2);
        channel.Clip.Opacity = isClipping ? 1 : 0;
    }

    /// In a narrow place the marks that would touch the one before are left out; the last, 0, always stands.
    private void PlaceMarks()
    {
        var words = marks.Children.Cast<TextBlock>().ToList();
        var width = marks.ActualWidth;
        foreach (var word in words) word.Measure(new Size(double.PositiveInfinity, double.PositiveInfinity));
        var end = width - words[^1].DesiredSize.Width;
        Canvas.SetLeft(words[^1], end);
        var free = 0.0;
        for (var i = 0; i < words.Count - 1; i++)
        {
            var size = words[i].DesiredSize.Width;
            var left = Math.Max(0, SoundWords.MeterPlace(Marks[i]) * width - size / 2);
            var fits = left >= free && left + size + 6 <= end;
            words[i].Opacity = fits ? 1 : 0;
            if (!fits) continue;
            Canvas.SetLeft(words[i], left);
            free = left + size + 6;
        }
    }

    protected override AutomationPeer OnCreateAutomationPeer() => new Peer(this);

    /// Reads the levels when it is asked, instead of telling every change to a screen reader.
    private sealed partial class Peer(OutputMeters view) : FrameworkElementAutomationPeer(view), IValueProvider
    {
        protected override AutomationControlType GetAutomationControlTypeCore() => AutomationControlType.Text;
        protected override string GetClassNameCore() => nameof(OutputMeters);
        protected override bool IsControlElementCore() => true;
        protected override bool IsContentElementCore() => true;
        protected override object GetPatternCore(PatternInterface pattern) =>
            pattern == PatternInterface.Value ? this : base.GetPatternCore(pattern);

        public bool IsReadOnly => true;
        public string Value => SoundWords.Output(view.equalizer.Meter.State.Value);
        public void SetValue(string value) { }
    }
}

/// What the amplifier really gives, as measured, and how much is held back right now.
internal sealed partial class AmplifierReadings : UserControl
{
    private readonly TextBlock loudness = SoundRows.Words("").Id("sound.loudness");
    private readonly TextBlock held = SoundRows.Words("").Id("sound.limiterMeter");
    private readonly LevelBar bar = new("TextFillColorPrimaryBrush", 0.7) { Width = 72 };

    public AmplifierReadings(UiContext context, Control page)
    {
        IsTabStop = false;
        var line = new Grid { ColumnSpacing = 8 };
        line.ColumnDefinitions.Add(new ColumnDefinition());
        line.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        Grid.SetColumn(bar, 1);
        line.Children.Add(held);
        line.Children.Add(bar);
        Content = new StackPanel { Spacing = 5, Children = { loudness, line } };
        _ = new MeterWatch(this, page, context, Show);
    }

    private void Show(MeterState meter)
    {
        Put(loudness, SoundWords.Loudness(meter.Loudness));
        Put(held, SoundWords.HeldBack(meter.GainReduction));
        bar.Show(0, Math.Clamp(meter.GainReduction / 12, 0, 1));
    }

    private static void Put(TextBlock block, string text)
    {
        if (block.Text != text) block.Text = text;
    }
}

/// The live spectrum behind the curve: one path, given new points thirty times a second and only while it is seen.
internal sealed partial class SpectrumView : Canvas
{
    private readonly PathFigure figure = new() { IsClosed = true };
    private readonly LineSegment rise = new();
    private readonly PolyQuadraticBezierSegment line = new();
    private readonly PolyLineSegment fall = new();
    private readonly Path area;
    private GraphScale scale = new(1, 1);
    private IReadOnlyList<float>? drawn;

    public SpectrumView(UiContext context, Control page)
    {
        IsHitTestVisible = false;
        figure.Segments.Add(rise);
        figure.Segments.Add(line);
        figure.Segments.Add(fall);
        area = new Path { Data = new PathGeometry { Figures = { figure } }, Opacity = 0.16, Visibility = Visibility.Collapsed }
            .Themed(Shape.FillProperty, "TextFillColorPrimaryBrush");
        Children.Add(area);
        _ = new MeterWatch(this, page, context, meter => Show(meter.Spectrum));
    }

    public void Place(GraphScale scale)
    {
        this.scale = scale;
        var bars = drawn;
        drawn = null;
        if (bars is not null) Show(bars);
    }

    private void Show(IReadOnlyList<float> bars)
    {
        // The meter hands out the same list while nothing changes: silence is not drawn again.
        if (ReferenceEquals(bars, drawn)) return;
        drawn = bars;
        var isHeard = bars.Count == GraphScale.SpectrumFrequencies.Length && bars.Any(bar => bar > LevelMeter.SpectrumFloor + 1);
        area.Visibility = isHeard ? Visibility.Visible : Visibility.Collapsed;
        if (!isHeard) return;
        var plot = scale.Plot;
        Point At(int i) => new(scale.X(GraphScale.SpectrumFrequencies[i]), scale.SpectrumY(bars[i]));
        var last = At(0);
        figure.StartPoint = new Point(plot.Left, plot.Bottom);
        rise.Point = new Point(plot.Left, last.Y);
        // Through the midpoints between bars, with each bar as the control point: a smooth line that never overshoots.
        var points = new PointCollection();
        for (var i = 1; i < bars.Count; i++)
        {
            var next = At(i);
            points.Add(last);
            points.Add(new Point((last.X + next.X) / 2, (last.Y + next.Y) / 2));
            last = next;
        }
        line.Points = points;
        fall.Points = [last, new Point(plot.Right, last.Y), new Point(plot.Right, plot.Bottom)];
    }
}
