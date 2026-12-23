namespace BoomBoom.UI;

/// Under the graph, for the chosen point: its name, kind, frequency, gain, width, whether it is on, and delete. With no
/// point chosen it says what to do with them. In a narrow window the figures take a second line.
internal sealed partial class SoundPointRow : Grid
{
    /// From this width on everything stands on one line.
    private const double RoomForOneLine = 820;

    private readonly EqualizerStore equalizer;
    private readonly SoundHand hand;
    private readonly TextBlock hint = SoundRows.Words(
        "Drag a point up for more, down for less, sideways to move it. Double-click an empty place to add one. The wheel over a point makes it wider or narrower.");
    private readonly TextBlock name = new TextBlock { Style = Theme.Style("BodyStrongTextBlockStyle"), VerticalAlignment = VerticalAlignment.Center }.Id("sound.point.name");
    private readonly ComboBox kind = new ComboBox { MinWidth = 120 }.Id("sound.point.kind");
    private readonly NumberBox frequency;
    private readonly NumberBox gain;
    private readonly RestingSlider breadth;
    private readonly Button q;
    private readonly ToggleSwitch on = new ToggleSwitch { OnContent = "", OffContent = "", MinWidth = 0, VerticalAlignment = VerticalAlignment.Center }.Id("sound.point.on");
    private readonly Button add;
    private readonly StackPanel who = Line();
    private readonly StackPanel figures = Line();
    private readonly StackPanel actions = Line();
    /// True while the fields are filled by code: that is not the listener.
    private bool isFilling;

    public SoundPointRow(EqualizerStore equalizer, SoundHand hand, Action addPoint)
    {
        (this.equalizer, this.hand) = (equalizer, hand);
        ColumnSpacing = 16;
        RowSpacing = 8;
        MinHeight = 36;
        ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        ColumnDefinitions.Add(new ColumnDefinition());
        ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
        RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });

        AutomationProperties.SetName(kind, "Kind of point");
        foreach (var each in SoundWords.Kinds) kind.Items.Add(SoundWords.Kind(each));
        kind.SelectionChanged += (_, _) =>
        {
            if (kind.SelectedIndex >= 0) Change(point => point with { Kind = SoundWords.Kinds[kind.SelectedIndex] });
        };
        frequency = Field("Frequency in hertz", "sound.point.frequency", EqualizerPoints.FrequencyRange, (point, value) => point with { Frequency = value });
        gain = Field("Gain in decibels", "sound.point.gain", EqualizerPoints.GainRange, (point, value) => point with { Gain = value });
        gain.SmallChange = 0.5;
        gain.LargeChange = 3;
        // To the right is wider: a low Q.
        var (narrowest, widest) = (-Math.Log2(EqualizerPoints.QRange.Max), -Math.Log2(EqualizerPoints.QRange.Min));
        breadth = new RestingSlider("Width of the point", "sound.point.q", (narrowest, widest), 0, (0.01, 0.2, 0.6),
            value => SoundWords.Breadth(Math.Pow(2, -value)), value => Change(point => point with { Q = Math.Round(Math.Pow(2, -value), 2) })) { Width = 130 };
        ToolTipService.SetToolTip(breadth, "From narrow to wide. The figure is the Q other equalisers show: small is wide.");
        q = SoundRows.Figure("sound.point.q.Reset", "Reset the width", () => Change(point => point with { Q = 1 }));
        q.MinWidth = 44 * Ui.TextScale;
        AutomationProperties.SetName(on, "Point on");
        ToolTipService.SetToolTip(on, "Turns this point off and on, to hear what it does");
        on.Toggled += (_, _) => Change(point => point with { IsEnabled = on.IsOn });
        var delete = Ui.Icon(Glyphs.Delete, "Delete point", () =>
        {
            if (hand.Chosen.Value is { } id) hand.RemovePoint(id);
        }).Id("sound.point.delete");
        add = Ui.Icon(Glyphs.Add, "Add point", addPoint).Id("sound.point.add");
        add.VerticalAlignment = VerticalAlignment.Top;

        who.Children.Add(name);
        who.Children.Add(kind);
        foreach (var view in new UIElement[] { frequency, Unit("Hz"), gain, Unit("dB"), Unit("Width"), breadth, q }) figures.Children.Add(view);
        actions.Children.Add(on);
        actions.Children.Add(delete);
        var end = Line();
        end.Children.Add(actions);
        end.Children.Add(add);
        SetColumn(end, 2);
        SetColumnSpan(hint, 2);
        hint.VerticalAlignment = VerticalAlignment.Center;
        foreach (var view in new UIElement[] { hint, who, figures, end }) Children.Add(view);
        SizeChanged += (_, size) => Arrange(size.NewSize.Width);
        Arrange(0);

        this.Follow(equalizer.State, _ => Show());
        this.Follow(hand.Chosen, _ => Show());
    }

    private static StackPanel Line() => new() { Orientation = Orientation.Horizontal, Spacing = 8 };

    private static TextBlock Unit(string text)
    {
        var unit = Ui.Secondary(text);
        unit.VerticalAlignment = VerticalAlignment.Center;
        return unit;
    }

    private NumberBox Field(string title, string id, (double Min, double Max) range, Func<EqualizerPoint, double, EqualizerPoint> with)
    {
        var field = new NumberBox { Minimum = range.Min, Maximum = range.Max, Width = 84 * Ui.TextScale, VerticalAlignment = VerticalAlignment.Center }.Id(id);
        AutomationProperties.SetName(field, title);
        field.ValueChanged += (_, change) =>
        {
            // An emptied field gets its value back.
            if (double.IsNaN(change.NewValue)) Show();
            else Change(point => with(point, change.NewValue));
        };
        return field;
    }

    private void Arrange(double width)
    {
        var isWide = width >= RoomForOneLine * Ui.TextScale;
        SetRow(figures, isWide ? 0 : 1);
        SetColumn(figures, isWide ? 1 : 0);
        SetColumnSpan(figures, isWide ? 1 : 3);
    }

    private void Change(Func<EqualizerPoint, EqualizerPoint> change)
    {
        if (!isFilling && hand.ChosenPoint is { } point) hand.SetPoint(change(point));
    }

    private void Show()
    {
        if (equalizer.Settings.Mode != EqualizerMode.Parametric) return;
        var count = equalizer.Settings.Points.Count;
        add.IsEnabled = count < EqualizerPoint.Limit;
        var point = hand.ChosenPoint;
        hint.Visibility = point is null ? Visibility.Visible : Visibility.Collapsed;
        who.Visibility = figures.Visibility = actions.Visibility = point is null ? Visibility.Collapsed : Visibility.Visible;
        if (point is null) return;
        isFilling = true;
        name.Text = SoundWords.Region(point.Frequency);
        // As wide as the longest of them, so that nothing beside it moves while a point is dragged.
        name.MinWidth = 74 * Ui.TextScale;
        kind.SelectedIndex = SoundWords.Kinds.ToList().IndexOf(point.Kind);
        frequency.Value = Math.Round(point.Frequency, 1);
        frequency.SmallChange = point.Frequency < 100 ? 1 : point.Frequency < 1000 ? 10 : 100;
        frequency.LargeChange = frequency.SmallChange * 5;
        gain.Value = Math.Round(point.Gain, 1);
        gain.IsEnabled = point.Kind.HasGain();
        breadth.Show(-Math.Log2(point.Q), point.IsEnabled && equalizer.Settings.IsEnabled);
        q.Content = SoundWords.Q(point.Q);
        on.IsOn = point.IsEnabled;
        isFilling = false;
    }
}
