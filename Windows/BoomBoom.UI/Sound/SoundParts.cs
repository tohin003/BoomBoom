using Microsoft.UI.Xaml.Automation.Peers;
using Microsoft.UI.Xaml.Automation.Provider;
using Microsoft.UI.Xaml.Controls.Primitives;

namespace BoomBoom.UI;

/// Lets a view follow the meters only while it can be seen: in the window, scrolled into sight, the window not hidden, and
/// the page not covered by Now Playing (the shell disables what lies under it). The store reads the engine only while
/// at least one view asks for it, so with none in sight nothing ticks at all.
internal sealed class MeterWatch
{
    private readonly FrameworkElement view;
    private readonly Control page;
    private readonly UiContext context;
    private readonly Action<MeterState> show;
    private bool isInSight = true;
    private bool isOn;

    public MeterWatch(FrameworkElement view, Control page, UiContext context, Action<MeterState> show)
    {
        (this.view, this.page, this.context, this.show) = (view, page, context, show);
        view.Loaded += (_, _) => Tell();
        view.Unloaded += (_, _) => Tell();
        view.EffectiveViewportChanged += (_, change) =>
        {
            var seen = change.EffectiveViewport;
            isInSight = seen.Width > 0 && seen.Height > 0 && seen.Bottom > 0 && seen.Right > 0
                && seen.Top < view.ActualHeight && seen.Left < view.ActualWidth;
            Tell();
        };
        page.IsEnabledChanged += (_, _) => Tell();
        view.Follow(context.IsVisible, _ => Tell());
        show(new MeterState());
    }

    private void Tell()
    {
        var on = view.IsLoaded && isInSight && page.IsEnabled && context.IsVisible.Value;
        if (on == isOn) return;
        isOn = on;
        var equalizer = context.Services.Equalizer;
        if (on)
        {
            equalizer.Meter.State.Changed += show;
            equalizer.StartMetering();
        }
        else
        {
            equalizer.Meter.State.Changed -= show;
            equalizer.StopMetering();
            show(new MeterState());
        }
    }
}

/// Windows' slider with a resting value: it holds there lightly, a small mark shows where it is, and the menu key or the
/// right button brings it back. A screen reader hears the value in words and not as a bare number.
internal sealed partial class RestingSlider : Slider
{
    private readonly Func<double, string> words;
    private readonly double rest;
    private double shown;
    /// True while the slider is moved by code: that is not the listener.
    private bool isSetting;

    public RestingSlider(string name, string id, (double Min, double Max) range, double rest, (double Finest, double Small, double Large) step,
        Func<double, string> words, Action<double> change)
    {
        (this.words, this.rest) = (words, rest);
        isSetting = true;
        Minimum = range.Min;
        Maximum = range.Max;
        StepFrequency = step.Finest;
        SmallChange = step.Small;
        LargeChange = step.Large;
        Value = shown = rest;
        isSetting = false;
        IsThumbToolTipEnabled = false;
        MinWidth = 0;
        VerticalAlignment = VerticalAlignment.Center;
        // Marks at both ends and in the middle, where the middle is the resting place.
        if (Math.Abs(rest - (range.Min + range.Max) / 2) < step.Finest / 2)
        {
            TickFrequency = (range.Max - range.Min) / 2;
            TickPlacement = TickPlacement.Outside;
        }
        this.Id(id);
        AutomationProperties.SetName(this, name);
        ValueChanged += (_, moved) =>
        {
            if (isSetting) return;
            var next = SoundControl.Settled(moved.NewValue, range.Min, range.Max, rest, step.Finest);
            // The store answers with Show; without a change the thumb goes back to where the value is.
            if (Math.Abs(next - shown) > step.Finest / 2) change(next);
            else Put(shown);
        };
        var reset = new MenuFlyoutItem { Text = $"Reset to {words(rest)}", Icon = Ui.Glyph(Glyphs.Refresh) };
        reset.Click += (_, _) => change(rest);
        ContextFlyout = new MenuFlyout { Items = { reset } };
    }

    public void Show(double value, bool isLive)
    {
        shown = value;
        Put(value);
        // Off, it is paler and still moves: moving it turns the sound on.
        Opacity = isLive ? 1 : 0.55;
    }

    private void Put(double value)
    {
        isSetting = true;
        Value = value;
        isSetting = false;
    }

    protected override AutomationPeer OnCreateAutomationPeer() => new Peer(this);

    private sealed partial class Peer(RestingSlider slider) : SliderAutomationPeer(slider), IValueProvider
    {
        protected override object GetPatternCore(PatternInterface pattern) =>
            pattern == PatternInterface.Value ? this : base.GetPatternCore(pattern);

        bool IValueProvider.IsReadOnly => true;
        string IValueProvider.Value => slider.words(slider.shown);
        void IValueProvider.SetValue(string value) { }
    }
}

/// The groups under the graph. Each control is told the state as a whole and changes only what differs.
internal static class SoundRows
{
    public static Border Card(string? title, params UIElement[] rows)
    {
        var column = new StackPanel { Spacing = 8 };
        if (title is not null)
        {
            var head = new TextBlock { Text = title, Style = Theme.Style("BodyStrongTextBlockStyle") };
            AutomationProperties.SetHeadingLevel(head, AutomationHeadingLevel.Level2);
            column.Children.Add(head);
        }
        foreach (var row in rows) column.Children.Add(row);
        return new Border { Child = column, Padding = new Thickness(16, 12, 16, 14), CornerRadius = new CornerRadius(8), BorderThickness = new Thickness(1) }
            .Themed(Border.BackgroundProperty, "CardBackgroundFillColorDefaultBrush")
            .Themed(Border.BorderBrushProperty, "CardStrokeColorDefaultBrush");
    }

    public static TextBlock Words(string text)
    {
        var words = Ui.Secondary(text);
        words.TextWrapping = TextWrapping.Wrap;
        return words;
    }

    /// One control on one line: its name, the slider, and the value, which is also the way back to rest.
    public static (Grid Row, Action<EqualizerState> Show) Slider(SoundControl control, EqualizerStore equalizer)
    {
        var slider = new RestingSlider(control.Title, control.Id, (control.Min, control.Max), control.Rest,
            (control.Step, control.SmallStep, control.LargeStep), control.Words, value => control.Apply(value, equalizer));
        AutomationProperties.SetHelpText(slider, control.Detail);
        var name = Ui.Body(control.Title).Trimmed();
        name.VerticalAlignment = VerticalAlignment.Center;
        var figure = Figure($"{control.Id}.Reset", $"Reset {control.Title}", () => control.Apply(control.Rest, equalizer));
        var row = Line(name, slider, figure, 78, 78);
        ToolTipService.SetToolTip(slider, control.Detail);
        var said = "";
        return (row, state =>
        {
            var value = control.ValueIn(state.Settings);
            slider.Show(value, state.Settings.IsEnabled);
            // One control moves at a time: the others' figures are not laid out again.
            if (control.Words(value) is var words && words != said) figure.Content = said = words;
            // Beside Spatial it has nothing to add.
            if (control == SoundControl.Crossfeed) slider.IsEnabled = figure.IsEnabled = !state.Settings.IsSpatialEnabled;
        });
    }

    /// A value as a button that puts it back. Not a stop of the Tab key: the slider's own menu does the same.
    public static Button Figure(string id, string name, Action reset)
    {
        var button = new Button
        {
            Style = Theme.Style("BoomPlainButton"), IsTabStop = false, Padding = new Thickness(6, 4, 6, 4),
            HorizontalAlignment = HorizontalAlignment.Right, HorizontalContentAlignment = HorizontalAlignment.Right,
            VerticalAlignment = VerticalAlignment.Center,
        }.Id(id);
        button.Named(name);
        button.Click += (_, _) => reset();
        return button;
    }

    public static Grid Line(FrameworkElement name, FrameworkElement middle, FrameworkElement end, double nameWidth, double endWidth)
    {
        var row = new Grid { ColumnSpacing = 8 };
        row.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(nameWidth * Ui.TextScale) });
        row.ColumnDefinitions.Add(new ColumnDefinition());
        row.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(endWidth * Ui.TextScale) });
        Grid.SetColumn(middle, 1);
        Grid.SetColumn(end, 2);
        row.Children.Add(name);
        row.Children.Add(middle);
        row.Children.Add(end);
        return row;
    }

    /// A switch at the end of its line.
    public static (Grid Row, Action<EqualizerState> Show) Switch(Func<EqualizerState, string> title, string detail, string id,
        Func<EqualizerState, bool> isOn, Action<bool> change)
    {
        var button = new ToggleSwitch { OnContent = "", OffContent = "", MinWidth = 0, VerticalAlignment = VerticalAlignment.Center }.Id(id);
        AutomationProperties.SetHelpText(button, detail);
        var shown = false;
        button.Toggled += (_, _) =>
        {
            if (button.IsOn != shown) change(button.IsOn);
        };
        var name = Ui.Body("");
        name.TextWrapping = TextWrapping.Wrap;
        name.VerticalAlignment = VerticalAlignment.Center;
        ToolTipService.SetToolTip(name, detail);
        var row = new Grid { ColumnSpacing = 8 };
        row.ColumnDefinitions.Add(new ColumnDefinition());
        row.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        Grid.SetColumn(button, 1);
        row.Children.Add(name);
        row.Children.Add(button);
        return (row, state =>
        {
            name.Text = title(state);
            AutomationProperties.SetName(button, name.Text);
            button.IsOn = shown = isOn(state);
        });
    }
}
