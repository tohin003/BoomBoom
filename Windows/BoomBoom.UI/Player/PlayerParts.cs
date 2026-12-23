using Microsoft.UI.Dispatching;
using Microsoft.UI.Xaml.Controls.Primitives;
using Microsoft.UI.Xaml.Input;

namespace BoomBoom.UI;

/// The signs the player needs beyond the shared ones.
internal static class PlayerGlyphs
{
    public const string RepeatOnce = "\uE8ED";
    public const string Lyrics = "\uE8BD";
    public const string UpNext = "\uE8FD";
    public const string Sleep = "\uE708";
    public const string Down = "\uE70D";
    public const string Muted = "\uE74F";
    public const string VolumeLow = "\uE993";
    public const string VolumeMiddle = "\uE994";

    public static string Speaker(double volume) =>
        volume <= 0 ? Muted : volume < 0.34 ? VolumeLow : volume < 0.67 ? VolumeMiddle : Glyphs.Volume;
}

/// Follows the playback clock only while its view can be seen: in the window, the window not hidden, and not covered.
internal sealed class ClockWatch
{
    private readonly FrameworkElement view;
    private readonly UiContext context;
    private readonly Action<ClockState> changed;
    private readonly Action<ClockState> returned;
    private bool isOn;
    private bool isCovered;

    /// <param name="returned">What to do when the view is seen again, or for the first time.</param>
    public ClockWatch(FrameworkElement view, UiContext context, Action<ClockState> changed, Action<ClockState>? returned = null)
    {
        (this.view, this.context, this.changed, this.returned) = (view, context, changed, returned ?? changed);
        view.Loaded += (_, _) => Tell();
        view.Unloaded += (_, _) => Tell();
        view.Follow(context.IsVisible, _ => Tell());
    }

    /// Something else lies over the view.
    public bool IsCovered
    {
        set { isCovered = value; Tell(); }
    }

    private void Tell()
    {
        var on = view.IsLoaded && context.IsVisible.Value && !isCovered;
        if (on == isOn) return;
        isOn = on;
        var clock = context.Services.Player.Clock.State;
        if (on)
        {
            clock.Changed += changed;
            returned(clock.Value);
        }
        else clock.Changed -= changed;
    }
}

internal static class PlayerButtons
{
    /// A button that is on wears the accent.
    public static void Light(this Button button, bool isOn)
    {
        var icon = (FontIcon)button.Content;
        if (isOn) icon.Foreground = Theme.Brush("BoomAccentText", button.ActualTheme);
        else icon.ClearValue(IconElement.ForegroundProperty);
    }

    public static void Sign(this Button button, string glyph) => ((FontIcon)button.Content).Glyph = glyph;

    /// Play, pause or "retry", with a ring in its place while the song is on its way.
    public static Grid PlayControl(UiContext context, Button button, double ring)
    {
        var waiting = new ProgressRing
        {
            Width = ring, Height = ring, MinWidth = 0, MinHeight = 0, IsActive = false, IsHitTestVisible = false,
            HorizontalAlignment = HorizontalAlignment.Center, VerticalAlignment = VerticalAlignment.Center,
        };
        var both = new Grid { VerticalAlignment = VerticalAlignment.Center, Children = { button, waiting } };
        both.Follow(context.Services.Player.State, state =>
        {
            var failed = state.Status is PlaybackStatus.Failed;
            var isWaiting = state.Status is PlaybackStatus.Loading or PlaybackStatus.Buffering;
            button.IsEnabled = state.Current is not null;
            button.Sign(failed ? Glyphs.Refresh : state.IsPlayingOrAboutTo ? Glyphs.Pause : Glyphs.Play);
            ((FontIcon)button.Content).Opacity = isWaiting ? 0 : 1;
            button.Named(failed ? "Try the song again" : state.IsPlayingOrAboutTo ? "Pause" : "Play");
            waiting.IsActive = isWaiting;
        });
        return both;
    }

    /// Thumbs up for the playing song. Signed out, it asks to sign in: a rating needs an account.
    public static Button Like(UiContext context, double size = 32)
    {
        var player = context.Services.Player;
        var button = Ui.Icon(Glyphs.Like, "Like", () => PlayerMenus.Rate(context, LikeStatus.Like), size);
        void Show(PlayerState state)
        {
            var isLiked = state.LikeStatus == LikeStatus.Like;
            button.IsEnabled = state.Current is not null;
            button.Light(isLiked);
            button.Named(isLiked ? "Remove like" : "Like");
        }
        button.Follow(player.State, Show);
        button.ActualThemeChanged += (_, _) => Show(player.State.Value);
        return button;
    }

    public static Button Shuffle(UiContext context, double size = 32)
    {
        var player = context.Services.Player;
        var button = Ui.Icon(Glyphs.Shuffle, "Shuffle", player.ToggleShuffle, size);
        void Show(PlayerState state)
        {
            button.Light(state.IsShuffled);
            button.Named(state.IsShuffled ? "Shuffle on" : "Shuffle off");
        }
        button.Follow(player.State, Show);
        button.ActualThemeChanged += (_, _) => Show(player.State.Value);
        return button;
    }

    public static Button Repeat(UiContext context, double size = 32)
    {
        var player = context.Services.Player;
        var button = Ui.Icon(Glyphs.Repeat, "Repeat off", player.CycleRepeatMode, size);
        void Show(PlayerState state)
        {
            button.Sign(state.RepeatMode == RepeatMode.Once ? PlayerGlyphs.RepeatOnce : Glyphs.Repeat);
            button.Light(state.RepeatMode != RepeatMode.Off);
            button.Named(PlayerWords.Repeat(state.RepeatMode));
        }
        button.Follow(player.State, Show);
        button.ActualThemeChanged += (_, _) => Show(player.State.Value);
        return button;
    }

    public static Button Previous(UiContext context, double size = 32)
    {
        var player = context.Services.Player;
        var button = Ui.Icon(Glyphs.Previous, "Previous", player.Previous, size);
        button.Follow(player.State, state => button.IsEnabled = state.Current is not null);
        return button;
    }

    public static Button Next(UiContext context, double size = 32)
    {
        var player = context.Services.Player;
        var button = Ui.Icon(Glyphs.Next, "Next", player.Next, size);
        button.Follow(player.State, state => button.IsEnabled = state.HasNext);
        return button;
    }
}

/// The position line with its times. Moving it seeks when it is let go, or at once from the keyboard.
internal sealed partial class Scrubber : Grid
{
    private readonly UiContext context;
    private readonly Slider slider;
    private readonly TextBlock elapsed = Ui.Secondary("0:00");
    private readonly TextBlock left = Ui.Secondary("-0:00");
    private readonly ClockWatch watch;
    private Scrub scrub = new Scrub.Idle();
    /// True while the line is moved by code: that is not the listener.
    private bool isSetting;

    public Scrubber(UiContext context, string id)
    {
        this.context = context;
        ColumnSpacing = 8;
        ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        ColumnDefinitions.Add(new ColumnDefinition());
        ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        // The slider is 32 high; it takes half of that in the layout, so that the bar stays low.
        slider = new Slider
        {
            Minimum = 0, Maximum = 1, StepFrequency = 1, SmallChange = 5, LargeChange = 15,
            IsThumbToolTipEnabled = false, MinWidth = 0, Margin = new Thickness(0, -8, 0, -8),
        }.Id(id);
        AutomationProperties.SetName(slider, "Position");
        elapsed.MinWidth = left.MinWidth = 36;
        elapsed.TextAlignment = TextAlignment.Right;
        elapsed.VerticalAlignment = left.VerticalAlignment = VerticalAlignment.Center;
        SetColumn(slider, 1);
        SetColumn(left, 2);
        Children.Add(elapsed);
        Children.Add(slider);
        Children.Add(left);

        // The slider takes the pointer's events for itself.
        slider.AddHandler(PointerPressedEvent, new PointerEventHandler((_, _) =>
        {
            if (context.Services.Player.CurrentEntryId is { } entry) scrub = new Scrub.Dragging(entry, slider.Value);
        }), true);
        slider.AddHandler(PointerReleasedEvent, new PointerEventHandler((_, _) => LetGo()), true);
        slider.PointerCaptureLost += (_, _) => LetGo();
        slider.ValueChanged += (_, change) =>
        {
            if (isSetting || context.Services.Player.CurrentEntryId is not { } entry) return;
            if (scrub is Scrub.Dragging) scrub = new Scrub.Dragging(entry, change.NewValue);
            // The slider moves before its press is told here: a moment later it is known whether the pointer holds it.
            else DispatcherQueue.TryEnqueue(() =>
            {
                if (scrub is not Scrub.Dragging && entry == context.Services.Player.CurrentEntryId) Seek(entry, change.NewValue);
            });
            Times(change.NewValue);
        };
        watch = new ClockWatch(this, context, Show);
        this.Follow(context.Services.Player.State, _ => Show(context.Services.Player.Clock.State.Value));
    }

    public bool IsCovered
    {
        set => watch.IsCovered = value;
    }

    private void LetGo()
    {
        if (scrub is not Scrub.Dragging held) return;
        if (held.Entry == context.Services.Player.CurrentEntryId) Seek(held.Entry, held.Seconds);
        else scrub = new Scrub.Idle();
    }

    private void Seek(Guid entry, double seconds)
    {
        scrub = new Scrub.Landing(entry, seconds, Environment.TickCount64);
        context.Services.Player.Seek(seconds);
    }

    private void Show(ClockState clock)
    {
        (scrub, var seconds) = scrub.Look(context.Services.Player.CurrentEntryId, clock.Position, Environment.TickCount64);
        isSetting = true;
        slider.Maximum = Math.Max(1, clock.Duration);
        slider.IsEnabled = clock.Duration > 0;
        if (scrub is not Scrub.Dragging) slider.Value = seconds;
        isSetting = false;
        Times(seconds);
    }

    private void Times(double seconds)
    {
        var duration = context.Services.Player.Clock.Duration;
        elapsed.Text = ItemTexts.Time(seconds);
        left.Text = "-" + ItemTexts.Time(Math.Max(0, duration - seconds));
    }
}

/// The player's own volume: a speaker that mutes, and a slider.
internal sealed partial class VolumeControl : StackPanel
{
    private double shown = -1;

    public VolumeControl(UiContext context, string id, double width = 150)
    {
        var player = context.Services.Player;
        Orientation = Orientation.Horizontal;
        Spacing = 4;
        var mute = Ui.Icon(Glyphs.Volume, "Mute", player.ToggleMute).Id($"{id}.Mute");
        var slider = new Slider
        {
            Minimum = 0, Maximum = 100, Width = width, VerticalAlignment = VerticalAlignment.Center, IsThumbToolTipEnabled = false,
        }.Id(id);
        AutomationProperties.SetName(slider, "Volume");
        Children.Add(mute);
        Children.Add(slider);
        slider.ValueChanged += (_, change) =>
        {
            if (Math.Abs(change.NewValue - shown) > 0.5) player.Volume = change.NewValue / 100;
        };
        this.Follow(player.State, state =>
        {
            shown = Math.Round(state.Volume * 100);
            slider.Value = shown;
            mute.Sign(PlayerGlyphs.Speaker(state.Volume));
            mute.Named(state.Volume == 0 ? "Unmute" : "Mute");
            ToolTipService.SetToolTip(slider, $"Volume {shown} percent");
        });
    }
}

/// Runs once a second while asked to: for a sleep timer's countdown.
internal sealed class Seconds
{
    private readonly DispatcherQueueTimer timer;

    public Seconds(FrameworkElement view, Action tick)
    {
        timer = view.DispatcherQueue.CreateTimer();
        timer.Interval = TimeSpan.FromSeconds(1);
        timer.Tick += (_, _) => tick();
        view.Unloaded += (_, _) => timer.Stop();
    }

    public void Run(bool isOn)
    {
        if (isOn && !timer.IsRunning) timer.Start();
        else if (!isOn) timer.Stop();
    }
}
