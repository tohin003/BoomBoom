using Microsoft.UI.Input;
using Microsoft.UI.Xaml.Automation.Peers;
using Microsoft.UI.Xaml.Automation.Provider;
using Microsoft.UI.Xaml.Controls.Primitives;
using Microsoft.UI.Xaml.Input;
using Microsoft.UI.Xaml.Shapes;
using Windows.Foundation;
using Path = Microsoft.UI.Xaml.Shapes.Path;
using Windows.System;
using Windows.UI.Core;

namespace BoomBoom.UI;

/// The graph, which is the equaliser itself: the curve, the spectrum behind it, and the dots of the bands or the points. What
/// the hand and the keys do is in `SoundHand`.
internal sealed partial class SoundGraphView : UserControl
{
    private const double NameRadius = 12;

    private readonly EqualizerStore equalizer;
    private readonly SoundHand hand;
    private readonly Grid surface = new()
    {
        Background = new SolidColorBrush(Microsoft.UI.Colors.Transparent),
        // A finger on the graph moves a dot and not the page.
        ManipulationMode = ManipulationModes.None,
    };
    private readonly Canvas grid = Layer();
    private readonly SpectrumView spectrum;
    private readonly Polygon shareArea = new() { Opacity = 0.16 };
    private readonly Polygon area = new() { Opacity = 0.14 };
    private readonly Polyline line = new() { StrokeThickness = 2.5, StrokeLineJoin = PenLineJoin.Round };
    private readonly Canvas names = Layer();
    private readonly Canvas dots = new() { TabFocusNavigation = KeyboardNavigationMode.Once };
    private readonly TextBlock plateWords = new() { FontSize = 12, FontWeight = Microsoft.UI.Text.FontWeights.SemiBold };
    private readonly Border plate;
    private readonly Dictionary<SoundTarget, SoundDotView> made = [];
    /// The dot the keyboard is on, as long as it is the keyboard that is used.
    private SoundTarget? keyed;
    private uint? pointer;
    private double range = GraphScale.Ranges[0];
    private GraphScale scale = new(1, 1);
    private (GraphScale Scale, EqualizerMode Mode, ElementTheme Theme)? gridFor;
    private bool isAsked;

    public SoundGraphView(UiContext context, Control page, SoundHand hand)
    {
        this.hand = hand;
        equalizer = context.Services.Equalizer;
        IsTabStop = false;
        this.Id("sound.graph");
        AutomationProperties.SetName(this, "Equaliser curve");
        spectrum = new SpectrumView(context, page);
        plateWords.Themed(TextBlock.ForegroundProperty, "TextFillColorPrimaryBrush");
        plate = new Border
        {
            Child = plateWords, Padding = new Thickness(6, 2, 6, 3), CornerRadius = new CornerRadius(4), BorderThickness = new Thickness(1),
            Visibility = Visibility.Collapsed,
        }.Themed(Border.BackgroundProperty, "SolidBackgroundFillColorQuarternaryBrush").Themed(Border.BorderBrushProperty, "SurfaceStrokeColorFlyoutBrush");
        AutomationProperties.SetAccessibilityView(plate, AccessibilityView.Raw);
        var curve = Layer();
        foreach (var shape in new Shape[] { shareArea, area, line }) curve.Children.Add(shape);
        var over = Layer();
        over.Children.Add(plate);
        foreach (var layer in new FrameworkElement[] { grid, spectrum, curve, names, dots, over }) surface.Children.Add(layer);
        Content = surface;

        surface.PointerPressed += OnPress;
        surface.PointerMoved += (_, move) =>
        {
            if (move.Pointer.PointerId != pointer) return;
            hand.Move(Place(move), scale);
            move.Handled = true;
        };
        surface.PointerReleased += (_, up) =>
        {
            if (up.Pointer.PointerId != pointer) return;
            pointer = null;
            var added = hand.Release(Place(up), scale);
            surface.ReleasePointerCapture(up.Pointer);
            up.Handled = true;
            if (added is not null) GoTo(added, FocusState.Pointer);
        };
        surface.PointerCaptureLost += (_, lost) =>
        {
            if (lost.Pointer.PointerId != pointer) return;
            pointer = null;
            hand.Cancel();
        };
        surface.PointerWheelChanged += OnWheel;
        // The page must not move under a hand that holds a dot.
        surface.BringIntoViewRequested += (_, request) =>
        {
            if (pointer is not null) request.Handled = true;
        };
        surface.SizeChanged += (_, _) => Draw();
        ActualThemeChanged += (_, _) => Draw();
        this.Follow(equalizer.State, _ => Ask());
        this.Follow(hand.Touch, _ => Ask());
        this.Follow(hand.Chosen, _ => Ask());
    }

    private static Canvas Layer() => new() { IsHitTestVisible = false };

    // The hand

    private GraphPlace Place(PointerRoutedEventArgs e)
    {
        var place = e.GetCurrentPoint(surface).Position;
        return new(place.X, place.Y);
    }

    private void OnPress(object sender, PointerRoutedEventArgs press)
    {
        if (pointer is not null || !press.GetCurrentPoint(surface).Properties.IsLeftButtonPressed || !surface.CapturePointer(press.Pointer)) return;
        pointer = press.Pointer.PointerId;
        press.Handled = true;
        keyed = null;
        var target = hand.Press(Place(press), scale, Reach(press));
        if (target is not null) GoTo(target, FocusState.Pointer);
    }

    private static double Reach(PointerRoutedEventArgs e) =>
        e.Pointer.PointerDeviceType == PointerDeviceType.Touch ? SoundHand.FingerReach : SoundHand.PointerReach;

    /// Only over a point: everywhere else the wheel moves the page.
    private void OnWheel(object sender, PointerRoutedEventArgs wheel)
    {
        var turned = wheel.GetCurrentPoint(surface).Properties.MouseWheelDelta;
        if (turned == 0 || hand.TargetAt(Place(wheel), scale, SoundHand.FingerReach) is not SoundTarget.Point { Id: var id }) return;
        wheel.Handled = true;
        hand.Sharpen(id, Math.Pow(1.12, turned / 120.0));
    }

    private void GoTo(SoundTarget target, FocusState how)
    {
        // A dot that was added a moment ago is not drawn yet.
        Draw();
        if (made.TryGetValue(target, out var dot)) dot.Focus(how);
    }

    private void OnKey(object sender, KeyRoutedEventArgs press)
    {
        static bool IsDown(VirtualKey key) => InputKeyboardSource.GetKeyStateForCurrentThread(key).HasFlag(CoreVirtualKeyStates.Down);
        // Alt with an arrow goes back a page.
        if (IsDown(VirtualKey.Menu)) return;
        SoundKey? key = press.Key switch
        {
            VirtualKey.Up => SoundKey.Up,
            VirtualKey.Down => SoundKey.Down,
            VirtualKey.PageUp => SoundKey.PageUp,
            VirtualKey.PageDown => SoundKey.PageDown,
            VirtualKey.Left => SoundKey.Left,
            VirtualKey.Right => SoundKey.Right,
            VirtualKey.Enter or VirtualKey.Insert => SoundKey.Add,
            VirtualKey.Delete or VirtualKey.Back => SoundKey.Remove,
            VirtualKey.Number0 or VirtualKey.NumberPad0 => SoundKey.Zero,
            _ => null,
        };
        var dot = (SoundDotView)sender;
        if (key is not { } known) return;
        var answer = hand.Key(dot.Target, known, IsDown(VirtualKey.Control));
        if (!answer.IsHandled) return;
        press.Handled = true;
        if (answer.Next is { } next && (next != dot.Target || known == SoundKey.Add)) GoTo(next, FocusState.Keyboard);
    }

    /// Adds a point from outside the graph, in the widest gap, and brings the keyboard to it.
    public void AddPoint()
    {
        if (hand.AddPoint() is { } added) GoTo(added, FocusState.Programmatic);
    }

    private MenuFlyout Menu(SoundTarget target)
    {
        var menu = new MenuFlyout();
        var point = target is SoundTarget.Point { Id: var id } ? equalizer.Settings.Points.FirstOrDefault(it => it.Id == id) : null;
        if (point is null || point.Kind.HasGain()) menu.Add("Set to 0 dB", Glyphs.Refresh, () => hand.SetToZero(target));
        if (point is null) return menu;
        menu.Add(point.IsEnabled ? "Turn this point off" : "Turn this point on", Glyphs.Equalizer, () => hand.SetPoint(point with { IsEnabled = !point.IsEnabled }));
        menu.Add("Delete point", Glyphs.Delete, () => hand.RemovePoint(point.Id));
        return menu;
    }

    // Drawing

    /// Several changes of one moment (the store's, the hand's) are drawn once.
    private void Ask()
    {
        if (isAsked) return;
        isAsked = DispatcherQueue.TryEnqueue(() =>
        {
            isAsked = false;
            if (IsLoaded) Draw();
        });
    }

    private void Draw()
    {
        var (width, height) = (surface.ActualWidth, surface.ActualHeight);
        if (width < 1 || height < 1) return;
        var picture = SoundPicture.Of(equalizer, hand.Chosen.Value);
        // Grows at once when the curve needs it; shrinks only once the hand is off, so nothing moves away under it.
        range = hand.Touch.Value is SoundTouch.Idle ? picture.Range : Math.Max(range, picture.Range);
        var next = new GraphScale(width, height, range, Ui.TextScale);
        if (next != scale)
        {
            scale = next;
            spectrum.Place(next);
        }
        DrawGrid();
        DrawCurve(picture);
        DrawDots(picture);
        AutomationProperties.SetItemStatus(this, equalizer.IsComparing ? "Original" : equalizer.Settings.IsEnabled ? "Equaliser on" : "Equaliser off");
    }

    private Brush Look(string key) => Theme.Brush(key, ActualTheme);

    private void DrawGrid()
    {
        var mode = equalizer.Settings.Mode;
        if (gridFor == (scale, mode, ActualTheme)) return;
        gridFor = (scale, mode, ActualTheme);
        grid.Children.Clear();
        var plot = scale.Plot;
        var thin = new GeometryGroup();
        var step = scale.Range == 6 ? 3 : 6;
        for (var decibels = -scale.Range; decibels <= scale.Range; decibels += step)
        {
            var y = scale.Y(decibels);
            if (decibels != 0) thin.Children.Add(new LineGeometry { StartPoint = new Point(plot.Left, y), EndPoint = new Point(plot.Right, y) });
            Label(SoundWords.Whole(decibels), plot.Left - 8, y, 1, 0.5);
        }
        if (mode == EqualizerMode.Graphic)
        {
            foreach (var band in EqualizerStore.Bands)
            {
                var x = scale.X(band.Frequency);
                var lane = new Rectangle { Width = 4, Height = plot.Height, RadiusX = 2, RadiusY = 2, Fill = Look("ControlStrongFillColorDefaultBrush"), Opacity = 0.35 };
                Canvas.SetLeft(lane, x - 2);
                Canvas.SetTop(lane, plot.Top);
                grid.Children.Add(lane);
                Label(band.Label, x, plot.Bottom + 8, 0.5, 0);
            }
        }
        else
        {
            foreach (var (frequency, name) in new (double, string)[]
                { (20, "20"), (50, "50"), (100, "100"), (200, "200"), (500, "500"), (1000, "1K"), (2000, "2K"), (5000, "5K"), (10_000, "10K"), (20_000, "20K") })
            {
                var x = scale.X(frequency);
                thin.Children.Add(new LineGeometry { StartPoint = new Point(x, plot.Top), EndPoint = new Point(x, plot.Bottom) });
                Label(name, x, plot.Bottom + 8, 0.5, 0);
            }
        }
        grid.Children.Add(new Path { Data = thin, Stroke = Look("DividerStrokeColorDefaultBrush"), StrokeThickness = 1 });
        grid.Children.Add(new Line
        {
            X1 = plot.Left, X2 = plot.Right, Y1 = scale.Y(0), Y2 = scale.Y(0), Stroke = Look("ControlStrongStrokeColorDefaultBrush"), StrokeThickness = 1,
        });
    }

    private void Label(string text, double x, double y, double alignX, double alignY)
    {
        var word = Ui.Secondary(text);
        AutomationProperties.SetAccessibilityView(word, AccessibilityView.Raw);
        word.Measure(new Size(double.PositiveInfinity, double.PositiveInfinity));
        Canvas.SetLeft(word, x - word.DesiredSize.Width * alignX);
        Canvas.SetTop(word, y - word.DesiredSize.Height * alignY);
        grid.Children.Add(word);
    }

    private void DrawCurve(SoundPicture picture)
    {
        var tint = Look(picture.IsLive ? "BoomAccentText" : "ControlStrongFillColorDefaultBrush");
        line.Stroke = area.Fill = tint;
        shareArea.Fill = Look("TextFillColorPrimaryBrush");
        line.Points = Points(picture.Curve, isClosed: false);
        area.Points = Points(picture.Curve, isClosed: true);
        shareArea.Visibility = picture.Share is null ? Visibility.Collapsed : Visibility.Visible;
        if (picture.Share is { } share) shareArea.Points = Points(share, isClosed: true);
    }

    private PointCollection Points(double[] curve, bool isClosed)
    {
        var points = new PointCollection();
        for (var i = 0; i < curve.Length; i++) points.Add(new Point(scale.X(GraphScale.Frequencies[i]), scale.Y(curve[i])));
        if (!isClosed) return points;
        points.Add(new Point(scale.Plot.Right, scale.Plot.MiddleY));
        points.Add(new Point(scale.Plot.Left, scale.Plot.MiddleY));
        return points;
    }

    private void DrawDots(SoundPicture picture)
    {
        var there = picture.Dots.Select(dot => dot.Target).ToHashSet();
        foreach (var gone in made.Keys.Where(target => !there.Contains(target)).ToList())
        {
            dots.Children.Remove(made[gone]);
            made.Remove(gone);
        }
        var active = hand.ActiveBand is { } band ? new SoundTarget.Band(band)
            : hand.Chosen.Value is { } chosen ? new SoundTarget.Point(chosen)
            : keyed;
        for (var i = 0; i < picture.Dots.Count; i++)
        {
            var dot = picture.Dots[i];
            if (!made.TryGetValue(dot.Target, out var view))
            {
                made[dot.Target] = view = Make(dot.Target);
                dots.Children.Add(view);
            }
            Canvas.SetLeft(view, scale.X(dot.Frequency) - SoundDotView.Side / 2);
            Canvas.SetTop(view, scale.Y(dot.Decibels) - SoundDotView.Side / 2);
            Canvas.SetZIndex(view, dot.Target == active ? 1 : 0);
            view.Show(equalizer.Settings, i, dot.Target == active, picture.IsLive && dot.IsOn);
        }
        var figures = ShowPlate(picture, active);
        DrawNames(picture, active, figures);
    }

    private SoundDotView Make(SoundTarget target)
    {
        var view = new SoundDotView(target, value => hand.SetGain(value, target));
        view.KeyDown += OnKey;
        view.OpensMenu(() => Menu(target));
        view.GotFocus += (_, _) =>
        {
            keyed = view.FocusState == FocusState.Keyboard ? target : null;
            if (target is SoundTarget.Point { Id: var id }) hand.Chosen.Value = id;
            Ask();
        };
        view.LostFocus += (_, _) =>
        {
            if (keyed != target) return;
            keyed = null;
            Ask();
        };
        return view;
    }

    /// What the dot is at while it moves: over it, or under it when it stands at the top. The room it takes.
    private GraphBox? ShowPlate(SoundPicture picture, SoundTarget? active)
    {
        var words = active switch
        {
            SoundTarget.Band { Index: var band } when hand.ActiveBand is not null || keyed is not null => SoundWords.Decibels(equalizer.Settings.Gains[band]),
            SoundTarget.Point when hand.ChosenPoint is { } point && (hand.Touch.Value is SoundTouch.Moving || keyed is not null) =>
                SoundWords.Hertz(point.Frequency) + (point.Kind.HasGain() ? $"  {SoundWords.Decibels(point.Gain)}" : ""),
            _ => null,
        };
        var dot = words is null ? null : picture.Dots.FirstOrDefault(it => it.Target == active);
        plate.Visibility = dot is null ? Visibility.Collapsed : Visibility.Visible;
        if (dot is null) return null;
        plateWords.Text = words;
        plate.Measure(new Size(double.PositiveInfinity, double.PositiveInfinity));
        var (width, height) = (plate.DesiredSize.Width, plate.DesiredSize.Height);
        var (x, y) = (scale.X(dot.Frequency), scale.Y(dot.Decibels));
        var above = y - SoundDotView.Side / 2 - 4 - height;
        var box = new GraphBox(Math.Clamp(x - width / 2, 0, Math.Max(0, scale.Width - width)), above < 0 ? y + SoundDotView.Side / 2 + 4 : above, width, height);
        Canvas.SetLeft(plate, box.Left);
        Canvas.SetTop(plate, box.Top);
        return box;
    }

    private void DrawNames(SoundPicture picture, SoundTarget? active, GraphBox? figures)
    {
        var count = picture.Dots.Count(dot => dot.Name is not null);
        while (names.Children.Count > count) names.Children.RemoveAt(names.Children.Count - 1);
        while (names.Children.Count < count)
        {
            var word = new TextBlock { FontSize = 12 };
            AutomationProperties.SetAccessibilityView(word, AccessibilityView.Raw);
            names.Children.Add(word);
        }
        if (count == 0) return;
        var words = names.Children.Cast<TextBlock>().ToList();
        for (var i = 0; i < count; i++)
        {
            var dot = picture.Dots[i];
            words[i].Text = dot.Name;
            words[i].FontWeight = dot.Target == active ? Microsoft.UI.Text.FontWeights.Bold : Microsoft.UI.Text.FontWeights.Normal;
            words[i].Foreground = Look(dot.IsOn ? "TextFillColorPrimaryBrush" : "TextFillColorTertiaryBrush");
            words[i].Measure(new Size(double.PositiveInfinity, double.PositiveInfinity));
        }
        var plot = scale.Plot;
        var first = picture.Dots.ToList().FindIndex(dot => dot.Target == active);
        var places = DotNames.Places(
            [.. picture.Dots.Select(dot => new GraphPlace(scale.X(dot.Frequency), scale.Y(dot.Decibels)))],
            [.. words.Select(word => new GraphSize(word.DesiredSize.Width, word.DesiredSize.Height))],
            NameRadius, first < 0 ? null : first, new GraphBox(plot.Left + 2, 0, plot.Width + 8, plot.Bottom + 6),
            figures is { } box ? [box] : [],
            x => scale.Y(picture.Curve[(int)(Math.Clamp((x - plot.Left) / plot.Width, 0, 1) * (picture.Curve.Length - 1))]));
        for (var i = 0; i < count; i++)
        {
            words[i].Opacity = places[i] is null ? 0 : 1;
            if (places[i] is not { } place) continue;
            Canvas.SetLeft(words[i], place.X - words[i].DesiredSize.Width / 2);
            Canvas.SetTop(words[i], place.Y - words[i].DesiredSize.Height / 2);
        }
    }

    // A plain UserControl is not in UI Automation's tree, and with it its id is not either.
    protected override AutomationPeer OnCreateAutomationPeer() => new Peer(this);

    private sealed partial class Peer(SoundGraphView view) : FrameworkElementAutomationPeer(view)
    {
        protected override AutomationControlType GetAutomationControlTypeCore() => AutomationControlType.Group;
        protected override string GetClassNameCore() => nameof(SoundGraphView);
        protected override bool IsControlElementCore() => true;
        protected override bool IsContentElementCore() => true;
    }
}

/// One dot of the graph, drawn as the thumb of Windows' slider. The keyboard stands on it, and a screen reader hears a
/// slider with a name and a value in words.
internal sealed partial class SoundDotView : UserControl
{
    public const double Side = 22;

    private readonly Action<double> change;
    private readonly Ellipse ground = new() { StrokeThickness = 1 };
    private readonly Ellipse middle = new() { HorizontalAlignment = HorizontalAlignment.Center, VerticalAlignment = VerticalAlignment.Center };
    private (double Gain, string Words) said;
    private double limit;
    private bool canChange = true;

    public SoundDotView(SoundTarget target, Action<double> change)
    {
        Target = target;
        this.change = change;
        Width = Height = Side;
        IsTabStop = true;
        UseSystemFocusVisuals = true;
        CornerRadius = new CornerRadius(Side / 2);
        AutomationProperties.SetHelpText(this, target is SoundTarget.Band
            ? "Left and right go to the next band, up and down change it, 0 sets it to zero."
            : "The arrow keys move it. Control with left or right goes to the next point. Page up and page down make it narrower and wider. "
                + "Enter adds a point, Delete removes this one.");
        Content = new Grid { Children = { ground, middle } };
    }

    public SoundTarget Target { get; }

    public void Show(SoundSettings settings, int index, bool isActive, bool isLive)
    {
        ground.Fill = Theme.Brush("ControlSolidFillColorDefaultBrush", ActualTheme);
        ground.Stroke = Theme.Brush(isActive ? "TextFillColorPrimaryBrush" : "ControlStrongStrokeColorDefaultBrush", ActualTheme);
        ground.StrokeThickness = isActive ? 2 : 1;
        middle.Fill = Theme.Brush(isLive ? "BoomAccentText" : "ControlStrongFillColorDefaultBrush", ActualTheme);
        middle.Width = middle.Height = isActive ? 14 : 10;

        string name, words;
        double gain;
        if (Target is SoundTarget.Band { Index: var band })
        {
            (name, gain, limit) = (SoundWords.SpokenHertz(EqualizerStore.Bands[band].Frequency), settings.Gains[band], EqualizerStore.GainRange.Max);
            words = SoundWords.SpokenDecibels(gain);
            this.Id($"sound.band.{band}");
        }
        else
        {
            var point = settings.Points[index];
            (name, gain, limit) = (SoundWords.PointName(point), point.Gain, EqualizerPoints.GainRange.Max);
            words = SoundWords.PointValue(point);
            canChange = point.Kind.HasGain();
            this.Id($"sound.point.{index + 1}");
        }
        AutomationProperties.SetName(this, name);
        if (said == (gain, words)) return;
        var before = said;
        said = (gain, words);
        if (FrameworkElementAutomationPeer.FromElement(this) is not { } peer) return;
        if (before.Gain != gain) peer.RaisePropertyChangedEvent(RangeValuePatternIdentifiers.ValueProperty, before.Gain, gain);
        peer.RaisePropertyChangedEvent(ValuePatternIdentifiers.ValueProperty, before.Words ?? "", words);
    }

    protected override AutomationPeer OnCreateAutomationPeer() => new Peer(this);

    private sealed partial class Peer(SoundDotView dot) : FrameworkElementAutomationPeer(dot), IRangeValueProvider, IValueProvider, IInvokeProvider
    {
        protected override AutomationControlType GetAutomationControlTypeCore() => AutomationControlType.Slider;
        protected override string GetClassNameCore() => nameof(SoundDotView);
        protected override bool IsControlElementCore() => true;
        protected override bool IsContentElementCore() => true;
        protected override AutomationOrientation GetOrientationCore() => AutomationOrientation.Vertical;
        protected override object GetPatternCore(PatternInterface pattern) =>
            pattern is PatternInterface.RangeValue or PatternInterface.Value or PatternInterface.Invoke ? this : base.GetPatternCore(pattern);

        public bool IsReadOnly => !dot.canChange;
        public double Minimum => -dot.limit;
        public double Maximum => dot.limit;
        public double SmallChange => 0.5;
        public double LargeChange => 3;
        public double Value => dot.said.Gain;
        public void SetValue(double value) => dot.change(value);

        bool IValueProvider.IsReadOnly => true;
        string IValueProvider.Value => dot.said.Words;
        void IValueProvider.SetValue(string value) { }

        /// Chooses it, as a click does.
        public void Invoke() => dot.Focus(FocusState.Programmatic);
    }
}
