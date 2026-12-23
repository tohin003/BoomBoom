namespace BoomBoom.UI;

/// The floating bar: the transport on the left, the song and its position in the middle, the panel's buttons and the
/// volume on the right. It stays with nothing loaded and says so. Where it is narrow, controls give way (`PlayerBarFit`)
/// and wait in "…".
public sealed partial class PlayerBar : UserControl
{
    private readonly UiContext context;
    private readonly Observable<SidePanel?> panel;
    private readonly Button cover;
    private readonly Cover picture = new();
    private readonly TextBlock title = Ui.Caption("").Trimmed();
    private readonly TextBlock second = Ui.Secondary("").Trimmed();
    private readonly TextBlock idle = Ui.Secondary("Not playing");
    private readonly StackPanel texts;
    private readonly Scrubber scrubber;
    private readonly Button shuffle;
    private readonly Button repeat;
    private readonly Button like;
    private readonly Button lyrics;
    private readonly Button upNext;
    private readonly Button equalizer;
    private readonly Button more;
    private PlayerBarFit fit = PlayerBarFit.Of(760);
    private bool isCovered;

    public PlayerBar(UiContext context, Observable<SidePanel?> panel)
    {
        (this.context, this.panel) = (context, panel);
        var player = context.Services.Player;
        MaxWidth = 760;
        IsTabStop = false;

        shuffle = PlayerButtons.Shuffle(context).Id("player.shuffle");
        repeat = PlayerButtons.Repeat(context).Id("player.repeat");
        var transport = new StackPanel { Orientation = Orientation.Horizontal, VerticalAlignment = VerticalAlignment.Center };
        transport.Children.Add(shuffle);
        transport.Children.Add(PlayerButtons.Previous(context).Id("player.previous"));
        transport.Children.Add(PlayerButtons.PlayControl(context,
            Ui.Icon(Glyphs.Play, "Play", player.TogglePlayPause, 40).Id("player.playPause"), 24));
        transport.Children.Add(PlayerButtons.Next(context).Id("player.next"));
        transport.Children.Add(repeat);

        cover = new Button
        {
            Style = Theme.Style("BoomPlainButton"), Content = picture, Width = 40, Height = 40,
            VerticalAlignment = VerticalAlignment.Center,
        }.Id("player.cover");
        cover.Click += (_, _) => context.Navigator.OpenNowPlaying();
        title.FontWeight = Microsoft.UI.Text.FontWeights.SemiBold;
        scrubber = new Scrubber(context, "player.position");
        texts = new StackPanel { VerticalAlignment = VerticalAlignment.Center, Children = { title, second, scrubber } };
        idle.HorizontalAlignment = HorizontalAlignment.Center;
        idle.VerticalAlignment = VerticalAlignment.Center;
        var song = new Grid { ColumnSpacing = 8, Margin = new Thickness(8, 0, 8, 0) };
        song.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        song.ColumnDefinitions.Add(new ColumnDefinition());
        Grid.SetColumn(texts, 1);
        Grid.SetColumn(idle, 1);
        song.Children.Add(cover);
        song.Children.Add(texts);
        song.Children.Add(idle);

        like = PlayerButtons.Like(context).Id("player.like");
        more = Ui.Icon(Glyphs.More, "More", () => { }).Id("player.more");
        more.Click += (_, _) => PlayerMenus.More(context, fit).ShowAt(more);
        lyrics = Ui.Icon(PlayerGlyphs.Lyrics, "Show lyrics", () => Switch(SidePanel.Lyrics)).Id("player.lyrics");
        upNext = Ui.Icon(PlayerGlyphs.UpNext, "Show Up next", () => Switch(SidePanel.UpNext)).Id("player.upNext");
        equalizer = Ui.Icon(Glyphs.Equalizer, "Equaliser", context.Navigator.OpenEqualizer).Id("player.equalizer");
        var volume = Ui.Icon(Glyphs.Volume, "Volume", () => { }).Id("player.volume");
        volume.Flyout = new Flyout { Content = new VolumeControl(context, "player.volume.Slider") };
        volume.Follow(player.State, state => volume.Sign(PlayerGlyphs.Speaker(state.Volume)));
        var trailing = new StackPanel
        {
            Orientation = Orientation.Horizontal, VerticalAlignment = VerticalAlignment.Center,
            Children = { like, more, lyrics, upNext, equalizer, volume },
        };

        var line = new Grid
        {
            Padding = new Thickness(8, 4, 9, 4), MinHeight = 56, CornerRadius = new CornerRadius(12), BorderThickness = new Thickness(1),
        }.Id("player.bar");
        line.Themed(Panel.BackgroundProperty, "AcrylicInAppFillColorDefaultBrush");
        line.Themed(Grid.BorderBrushProperty, "CardStrokeColorDefaultBrush");
        line.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        line.ColumnDefinitions.Add(new ColumnDefinition());
        line.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        Grid.SetColumn(song, 1);
        Grid.SetColumn(trailing, 2);
        line.Children.Add(transport);
        line.Children.Add(song);
        line.Children.Add(trailing);
        Content = line;
        AutomationProperties.SetName(line, "Player");

        SizeChanged += (_, _) => Fit();
        this.Follow(player.State, Show);
        this.Follow(panel, _ => LightButtons());
        this.Follow(context.Services.Equalizer.State, _ => LightButtons());
        ActualThemeChanged += (_, _) => { LightButtons(); Show(player.State.Value); };
    }

    /// Now Playing lies over the bar: nothing ticks.
    public bool IsCovered
    {
        set { isCovered = value; RestScrubber(); }
    }

    /// Covered, or given way for want of room: the position line does not tick.
    private void RestScrubber() => scrubber.IsCovered = isCovered || !fit.Position;

    private void Switch(SidePanel which) => context.Navigator.ShowPanel(panel.Value == which ? null : which);

    private void Show(PlayerState state)
    {
        var song = state.Current;
        texts.Visibility = song is null ? Visibility.Collapsed : Visibility.Visible;
        idle.Visibility = song is null ? Visibility.Visible : Visibility.Collapsed;
        cover.IsEnabled = song is not null;
        picture.Show(song?.Artwork ?? Artwork.Empty, 40, Theme.CoverRadius);
        var name = song is null ? "Nothing is playing" : $"Now Playing: {song.Title}, {song.ArtistLine}";
        AutomationProperties.SetName(cover, name);
        ToolTipService.SetToolTip(cover, song is null ? null : "Show Now Playing");
        title.Text = song?.Title ?? "";
        if (state.Status is PlaybackStatus.Failed failed)
        {
            second.Text = failed.Message;
            second.Foreground = Theme.Brush("BoomAccentText", ActualTheme);
        }
        else
        {
            second.Text = song is null ? ""
                : string.Join(" — ", new[] { song.ArtistLine, song.Album?.Name ?? "" }.Where(it => it.Length > 0));
            second.ClearValue(TextBlock.ForegroundProperty);
        }
    }

    private void LightButtons()
    {
        var shown = panel.Value;
        lyrics.Light(shown == SidePanel.Lyrics);
        lyrics.Named(shown == SidePanel.Lyrics ? "Hide lyrics" : "Show lyrics");
        upNext.Light(shown == SidePanel.UpNext);
        upNext.Named(shown == SidePanel.UpNext ? "Hide Up next" : "Show Up next");
        var isOn = context.Services.Equalizer.Settings.IsEnabled;
        equalizer.Light(isOn);
        equalizer.Named(isOn ? "Equaliser (on)" : "Equaliser (off)");
    }

    private void Fit()
    {
        fit = PlayerBarFit.Of(ActualWidth);
        static Visibility Shows(bool shows) => shows ? Visibility.Visible : Visibility.Collapsed;
        equalizer.Visibility = Shows(fit.Equalizer);
        shuffle.Visibility = repeat.Visibility = Shows(fit.ShuffleAndRepeat);
        like.Visibility = Shows(fit.Like);
        scrubber.Visibility = Shows(fit.Position);
        lyrics.Visibility = Shows(fit.Lyrics);
        RestScrubber();
    }
}
