using Microsoft.UI.Xaml.Controls.Primitives;
using Windows.ApplicationModel.DataTransfer;

namespace BoomBoom.UI;

/// The equaliser: the graph, which is the equaliser itself, and under it the rest of the sound in groups. Every change
/// applies to the sound at once. Only the spectrum and the meters follow the live levels, each while it can be seen.
public sealed partial class EqualizerPage : BoomPage
{
    private readonly EqualizerStore equalizer;
    private readonly ScrollViewer list;
    private readonly SoundGraphView graph;
    private readonly Grid groups = new() { ColumnSpacing = 12, RowSpacing = 12 };
    private readonly StackPanel[] columns = [new() { Spacing = 12 }, new() { Spacing = 12 }, new() { Spacing = 12 }];
    /// What each control does with a new state.
    private readonly List<Action<EqualizerState>> shows = [];

    public EqualizerPage(UiContext context) : base(context, new Route.Equalizer())
    {
        equalizer = context.Services.Equalizer;
        var hand = new SoundHand(equalizer);
        graph = new SoundGraphView(context, this, hand);
        var menu = new SoundMenu(context, this);

        var column = new StackPanel
        {
            Spacing = 14, Padding = new Thickness(Theme.Margin, Theme.Margin, Theme.Margin, BottomRoom),
            Children = { Head(), Choices(menu), graph, PointRow(hand), Groups(), Output() },
        };
        list = new ScrollViewer { Content = column, VerticalScrollBarVisibility = ScrollBarVisibility.Auto }.Id("sound.List");
        Content = list;
        SizeChanged += (_, size) => Arrange(size.NewSize.Width, size.NewSize.Height);
        Arrange(0, 0);
        TakeFiles(menu);

        // First the hand, which lets go of what is no longer there; then all that shows it.
        this.Follow(equalizer.State, state =>
        {
            hand.Settle();
            foreach (var show in shows) show(state);
        });
    }

    /// The original is heard only while someone looks at the page.
    public override void Hidden() => equalizer.SetComparing(false);

    private T Row<T>((T Row, Action<EqualizerState> Show) made)
    {
        shows.Add(made.Show);
        return made.Row;
    }

    // The head

    private Grid Head()
    {
        var title = Ui.Title("Equaliser").Id("equalizer.Title");
        var master = new ToggleSwitch { OnContent = "On", OffContent = "Off", MinWidth = 0, VerticalAlignment = VerticalAlignment.Center }.Id("sound.master");
        AutomationProperties.SetName(master, "Equaliser");
        ToolTipService.SetToolTip(master, "Turns the whole sound processing on and off");
        master.Toggled += (_, _) =>
        {
            if (master.IsOn != equalizer.Settings.IsEnabled) equalizer.SetEnabled(master.IsOn);
        };
        shows.Add(state => master.IsOn = state.Settings.IsEnabled);
        return Ends(title, master);
    }

    private static Grid Ends(FrameworkElement start, FrameworkElement end)
    {
        var line = new Grid { ColumnSpacing = 12 };
        line.ColumnDefinitions.Add(new ColumnDefinition());
        line.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        Grid.SetColumn(end, 1);
        line.Children.Add(start);
        line.Children.Add(end);
        return line;
    }

    private Grid Choices(SoundMenu menu)
    {
        ChipBar? modes = null;
        void ShowMode() => modes!.Show(["Graphic", "Parametric"], equalizer.Settings.Mode == EqualizerMode.Graphic ? 0 : 1);
        modes = new ChipBar(index =>
        {
            equalizer.SetMode(index == 0 ? EqualizerMode.Graphic : EqualizerMode.Parametric);
            // A click on the one that is on would turn it off.
            ShowMode();
        }) { Margin = new Thickness(-Theme.Margin, 0, 0, 0) };
        shows.Add(_ => ShowMode());

        var flyout = new MenuFlyout();
        flyout.Opening += (_, _) => menu.Fill(flyout);
        // Empty, it would not open the first time.
        menu.Fill(flyout);
        var name = new TextBlock { MaxWidth = 180 }.Trimmed();
        var sounds = new DropDownButton { Content = name, Flyout = flyout }.Id("sound.presets");
        shows.Add(state =>
        {
            name.Text = state.Presets.FirstOrDefault(it => it.Id == state.SelectedPresetId)?.Name ?? "Custom";
            AutomationProperties.SetName(sounds, $"Sound: {name.Text}");
        });
        return Ends(modes, new StackPanel { Orientation = Orientation.Horizontal, Spacing = 8, Children = { sounds, Compare() } });
    }

    /// Held by the pointer or the space bar: the song as it was made. Let go: the settings again. A screen reader and Enter,
    /// which cannot hold, switch between the two.
    private Button Compare()
    {
        var button = new Button { Content = "Compare", MinWidth = 92 * Ui.TextScale }.Id("sound.original");
        AutomationProperties.SetName(button, "Compare");
        AutomationProperties.SetHelpText(button, "Switches between the original and your sound");
        ToolTipService.SetToolTip(button, "Hold to hear the original");
        var wasHeld = false;
        button.RegisterPropertyChangedCallback(ButtonBase.IsPressedProperty, (_, _) =>
        {
            equalizer.SetComparing(button.IsPressed);
            if (button.IsPressed) wasHeld = true;
            // The click of a hold comes with its end.
            else DispatcherQueue.TryEnqueue(() => wasHeld = button.IsPressed);
        });
        button.Click += (_, _) =>
        {
            if (!wasHeld) equalizer.SetComparing(!equalizer.IsComparing);
        };
        shows.Add(state =>
        {
            button.IsEnabled = state.Settings.IsEnabled || state.Settings.IsFullSoundEnabled;
            button.Content = state.IsComparing ? "Original" : "Compare";
            AutomationProperties.SetItemStatus(button, state.IsComparing ? "Hearing the original" : "Off");
        });
        return button;
    }

    private SoundPointRow PointRow(SoundHand hand)
    {
        var row = new SoundPointRow(equalizer, hand, graph.AddPoint);
        shows.Add(state => row.Visibility = state.Settings.Mode == EqualizerMode.Parametric ? Visibility.Visible : Visibility.Collapsed);
        return row;
    }

    // The groups

    private Grid Groups()
    {
        Grid Slider(SoundControl control) => Row(SoundRows.Slider(control, equalizer));
        Grid Switch(string title, string detail, string id, Func<EqualizerState, bool> isOn, Action<bool> change) =>
            Row(SoundRows.Switch(_ => title, detail, id, isOn, change));

        const string full = "Louder, with a fuller voice, and never distorted. It works with the equaliser off, too.";
        columns[0].Children.Add(SoundRows.Card(null,
            Switch("Full sound", full, "sound.full", s => s.Settings.IsFullSoundEnabled, equalizer.SetFullSoundEnabled), SoundRows.Words(full)));
        columns[0].Children.Add(SoundRows.Card("Amplifier",
            Slider(SoundControl.Boost),
            Slider(SoundControl.Preamp),
            Switch("Limiter", "On: peaks are turned down just in time, the smoothest. Off: they are rounded off softly, which keeps more punch.",
                "sound.limiter", s => s.Settings.IsLimiterEnabled, equalizer.SetLimiterEnabled),
            Row(SoundRows.Switch(_ => SoundWords.AutoHeadroom(equalizer.Headroom),
                "Lowers the level by the curve's highest boost, so the curve alone never works the limiter.",
                "sound.autoHeadroom", s => s.Settings.IsAutoHeadroomEnabled, equalizer.SetAutoHeadroomEnabled)),
            new AmplifierReadings(Context, this)));

        columns[1].Children.Add(SoundRows.Card("Tone", Slider(SoundControl.Bass), Slider(SoundControl.Treble)));
        columns[1].Children.Add(SoundRows.Card("Enhance", Slider(SoundControl.DeepBass), Slider(SoundControl.Air)));

        var apart = SoundRows.Words("").Id("sound.separation.State");
        shows.Add(state => apart.Text = SoundWords.Separation(state.IsOnOwnSpeakers));
        columns[2].Children.Add(SoundRows.Card(null,
            Switch("Speaker separation", "For the PC's own speakers: each side is kept from reaching the other ear.",
                "sound.separation", s => s.IsSeparationEnabled, equalizer.SetSeparationEnabled), apart));
        columns[2].Children.Add(SoundRows.Card("Stereo",
            Slider(SoundControl.Width), Slider(SoundControl.Balance), Slider(SoundControl.Crossfeed),
            Switch("Spatial", "For headphones: two loudspeakers in front of you, each reaching both ears as in a room.",
                "sound.spatial", s => s.Settings.IsSpatialEnabled, isOn =>
                {
                    // Like the sliders: turning it on means wanting to hear it.
                    if (isOn && !equalizer.Settings.IsEnabled) equalizer.SetEnabled(true);
                    equalizer.SetSpatialEnabled(isOn);
                })));
        for (var i = 0; i < 3; i++)
        {
            groups.ColumnDefinitions.Add(new ColumnDefinition());
            groups.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
            groups.Children.Add(columns[i]);
        }
        return groups;
    }

    private Border Output()
    {
        var name = Ui.Body("").Trimmed().Id("sound.output.Name");
        shows.Add(state => name.Text = state.Output is { } output ? $"Playing on {output}" : "Playing on this PC");
        return SoundRows.Card("Output", name, new OutputMeters(Context, this),
            Row(SoundRows.Switch(_ => "Keep a sound for each output",
                "The speakers and every pair of headphones get a sound of their own, which comes back with them.",
                "sound.perOutput", s => s.KeepsSoundPerOutput, equalizer.SetKeepsSoundPerOutput)),
            Row(SoundRows.Switch(_ => "Normalise loudness", "Plays every song at a similar level, also while the equaliser is off.",
                "sound.normalise", s => s.Settings.IsLoudnessNormalizationEnabled, equalizer.SetLoudnessNormalizationEnabled)));
    }

    /// Three columns, two, or one, by the room there is; the graph takes what a glance needs and leaves the groups in sight.
    private void Arrange(double width, double height)
    {
        graph.Height = Math.Clamp(height * 0.42, 220, 420);
        var (three, two) = (width >= 940 * Ui.TextScale, width >= 600 * Ui.TextScale);
        for (var i = 0; i < 3; i++)
        {
            Grid.SetColumn(columns[i], three ? i : two ? Math.Min(i, 1) : 0);
            Grid.SetRow(columns[i], three ? 0 : two ? Math.Max(i - 1, 0) : i);
            Grid.SetRowSpan(columns[i], two && !three && i == 0 ? 2 : 1);
        }
        var used = three ? 3 : two ? 2 : 1;
        for (var i = 0; i < 3; i++) groups.ColumnDefinitions[i].Width = i < used ? new GridLength(1, GridUnitType.Star) : new GridLength(0);
        groups.ColumnSpacing = used == 1 ? 0 : 12;
    }

    /// A correction's file dropped on the page is imported.
    private void TakeFiles(SoundMenu menu)
    {
        AllowDrop = true;
        DragOver += (_, drag) =>
        {
            if (drag.DataView.Contains(StandardDataFormats.StorageItems)) drag.AcceptedOperation = DataPackageOperation.Copy;
        };
        Drop += async (_, drop) =>
        {
            try
            {
                if (!drop.DataView.Contains(StandardDataFormats.StorageItems)) return;
                var items = await drop.DataView.GetStorageItemsAsync();
                if (items.FirstOrDefault(it => it.Path.Length > 0) is { } file) await menu.ImportAsync(file.Path);
            }
            catch (Exception error)
            {
                Trace.Fault("taking a dropped file", error);
            }
        };
    }
}
