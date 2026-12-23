namespace BoomBoom.UI;

/// Now Playing over the whole window, always dark: the cover's colours behind a large cover, the title, the position and
/// the controls, with the lyrics, Up next or the related music beside them.
public sealed partial class NowPlayingView : UserControl
{
    /// The side the listener picked, for as long as the app runs.
    private static SidePanel? picked;

    private readonly UiContext context;
    private readonly PlayerExtras extras;
    private readonly CoverBackdrop backdrop = new();
    private readonly TextBlock from = Ui.Secondary("").Trimmed();
    private readonly Cover cover = new() { HorizontalAlignment = HorizontalAlignment.Center };
    private readonly TextBlock title = Ui.Header("").Id("nowPlaying.Title");
    private readonly TextBlock artist = Ui.Secondary("").Trimmed();
    private readonly Scrubber scrubber;
    private readonly StackPanel trouble = new() { Orientation = Orientation.Horizontal, Spacing = 12, HorizontalAlignment = HorizontalAlignment.Center };
    private readonly TextBlock failure = Ui.Body("").Trimmed(2);
    private readonly TextBlock left = Ui.Caption("");
    private readonly Button moon;
    private readonly Button equalizer;
    private readonly Seconds seconds;
    private readonly StackPanel column = new() { VerticalAlignment = VerticalAlignment.Center };
    private readonly Grid body = new() { ColumnSpacing = 64, Padding = new Thickness(48, 0, 48, 28), HorizontalAlignment = HorizontalAlignment.Center };
    private readonly PlayerSides side;
    private NowPlayingColumns layout = new(false, 400);
    private SidePanel lastSide = SidePanel.Lyrics;
    private string? song;

    public NowPlayingView(UiContext context)
    {
        this.context = context;
        var player = context.Services.Player;
        extras = PlayerExtras.For(player);
        RequestedTheme = ElementTheme.Dark;
        // The keyboard comes here, so that Space plays and pauses and Escape is heard.
        IsTabStop = true;
        UseSystemFocusVisuals = false;
        AutomationProperties.SetName(this, "Now Playing");

        var close = Ui.Icon(PlayerGlyphs.Down, "Close Now Playing", context.Navigator.CloseNowPlaying, 36).Id("nowPlaying.Close");
        ToolTipService.SetToolTip(close, "Close Now Playing (Esc)");
        close.HorizontalAlignment = HorizontalAlignment.Right;
        from.HorizontalAlignment = HorizontalAlignment.Center;
        from.VerticalAlignment = VerticalAlignment.Center;
        from.Margin = new Thickness(48, 0, 48, 0);
        var top = new Grid { Padding = new Thickness(20, 12, 20, 8), Children = { from, close } };

        title.TextAlignment = artist.TextAlignment = TextAlignment.Center;
        title.HorizontalAlignment = artist.HorizontalAlignment = HorizontalAlignment.Center;
        failure.VerticalAlignment = VerticalAlignment.Center;
        trouble.Children.Add(failure);
        var retry = new Button { Content = "Retry" }.Id("nowPlaying.Retry");
        retry.Click += (_, _) => player.Retry();
        trouble.Children.Add(retry);
        scrubber = new Scrubber(context, "nowPlaying.position");
        var position = new Grid { Margin = new Thickness(0, 14, 0, 0), Children = { scrubber, trouble } };

        var transport = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 8, HorizontalAlignment = HorizontalAlignment.Center };
        transport.Children.Add(PlayerButtons.Shuffle(context).Id("nowPlaying.shuffle"));
        transport.Children.Add(PlayerButtons.Previous(context, 40).Id("nowPlaying.previous"));
        transport.Children.Add(PlayerButtons.PlayControl(context,
            Ui.PlayButton("Play", player.TogglePlayPause, 56).Id("nowPlaying.playPause"), 30));
        transport.Children.Add(PlayerButtons.Next(context, 40).Id("nowPlaying.next"));
        transport.Children.Add(PlayerButtons.Repeat(context).Id("nowPlaying.repeat"));
        transport.Margin = new Thickness(0, 8, 0, 0);

        var like = PlayerButtons.Like(context).Id("nowPlaying.like");
        var more = Ui.Icon(Glyphs.More, "More", () => { }).Id("nowPlaying.more");
        more.Click += (_, _) => PlayerMenus.More(context, null).ShowAt(more);
        equalizer = Ui.Icon(Glyphs.Equalizer, "Equaliser", context.Navigator.OpenEqualizer).Id("nowPlaying.equalizer");
        moon = Ui.Icon(PlayerGlyphs.Sleep, "Sleep timer", () => { }).Id("nowPlaying.sleep");
        moon.Click += (_, _) =>
        {
            var menu = new MenuFlyout();
            PlayerMenus.Sleep(menu.Items, player);
            menu.ShowAt(moon);
        };
        left.VerticalAlignment = VerticalAlignment.Center;
        var tools = new StackPanel
        {
            Orientation = Orientation.Horizontal, HorizontalAlignment = HorizontalAlignment.Center, Margin = new Thickness(0, 14, 0, 0),
            Children = { like, more, equalizer, moon, left },
        };
        var volume = new VolumeControl(context, "nowPlaying.volume") { HorizontalAlignment = HorizontalAlignment.Center };

        var names = new StackPanel { Spacing = 2, Margin = new Thickness(0, 22, 0, 0), Children = { title, artist } };
        foreach (var part in new FrameworkElement[] { cover, names, position, transport, tools, volume }) column.Children.Add(part);
        side = new PlayerSides(context, "nowPlaying", isLarge: true, which =>
        {
            picked = which;
            ShowSide();
        });
        side.MaxWidth = 520;
        body.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        body.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        Grid.SetColumn(side, 1);
        var scroll = new ScrollViewer { Content = column, VerticalScrollBarVisibility = ScrollBarVisibility.Auto, IsTabStop = false };
        body.Children.Add(scroll);
        body.Children.Add(side);

        var page = new Grid { Children = { backdrop, new Grid() } };
        var content = (Grid)page.Children[1];
        content.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
        content.RowDefinitions.Add(new RowDefinition());
        Grid.SetRow(body, 1);
        content.Children.Add(top);
        content.Children.Add(body);
        Content = page;

        // Both: the columns keep their width while the window's changes.
        SizeChanged += (_, _) => Place();
        body.SizeChanged += (_, _) => Place();
        seconds = new Seconds(this, Countdown);
        this.Follow(player.State, Show);
        this.Follow(context.IsVisible, _ => Countdown());
        this.Follow(extras.Lyrics, _ => ShowSide());
        this.Follow(context.Services.Equalizer.State, _ =>
        {
            var isOn = context.Services.Equalizer.Settings.IsEnabled;
            equalizer.Light(isOn);
            equalizer.Named(isOn ? "Equaliser (on)" : "Equaliser (off)");
        });
        Loaded += (_, _) => Focus(FocusState.Programmatic);
    }

    private void Show(PlayerState state)
    {
        // With nothing to play there is nothing to show.
        if (state.Current is not { } current)
        {
            if (IsLoaded) DispatcherQueue.TryEnqueue(context.Navigator.CloseNowPlaying);
            return;
        }
        from.Text = PlayerWords.PlayingFrom(state);
        title.Text = current.Title;
        artist.Text = string.Join(" — ", new[] { current.ArtistLine, current.Album?.Name ?? "" }.Where(it => it.Length > 0));
        var failed = state.Status as PlaybackStatus.Failed;
        failure.Text = failed?.Message ?? "";
        trouble.Visibility = failed is null ? Visibility.Collapsed : Visibility.Visible;
        scrubber.Visibility = failed is null ? Visibility.Visible : Visibility.Collapsed;
        ShowCover(current);
        Countdown();
        if (current.VideoId != song)
        {
            song = current.VideoId;
            if (picked is null) _ = extras.LoadLyricsAsync();
            ShowSide();
        }
    }

    private void Countdown()
    {
        var timer = context.Services.Player.SleepTimer;
        left.Text = PlayerWords.SleepLeft(timer, DateTimeOffset.UtcNow.ToUnixTimeMilliseconds());
        moon.Light(timer is not null);
        moon.Named(timer is null ? "Sleep timer" : "Sleep timer on");
        seconds.Run(timer is SleepTimer.At && context.IsVisible.Value);
    }

    private void ShowCover(Song current)
    {
        backdrop.Show(current.Artwork);
        // The cover takes what the controls under it leave of the height.
        var height = body.ActualHeight > 0 ? body.ActualHeight : 700;
        var width = Math.Min(layout.Column, Math.Max(120, height - 300));
        if (current.Kind == SongKind.Video)
            cover.Show(current.Artwork, Math.Round(layout.Column * 9 / 16), 12, width: layout.Column);
        else cover.Show(current.Artwork, width, 12);
    }

    private void Place()
    {
        layout = NowPlayingColumns.Of(ActualWidth, body.ActualHeight,
            context.Services.Player.Current is not null);
        column.Width = layout.Column;
        side.Visibility = layout.ShowsSide ? Visibility.Visible : Visibility.Collapsed;
        side.Width = layout.ShowsSide ? Math.Clamp(ActualWidth - layout.Column - 160, 300, 520) : 0;
        if (context.Services.Player.Current is { } current) ShowCover(current);
        ShowSide();
    }

    private void ShowSide()
    {
        if (!layout.ShowsSide)
        {
            side.Show(null);
            return;
        }
        var lyrics = extras.Lyrics.Value;
        var which = picked ?? NowPlayingSide.Unpicked(
            lyrics.VideoId == song ? lyrics.Load : new LoadState<Lyrics?>.Loading(), lastSide);
        lastSide = which;
        side.Show(which);
    }
}
