using Microsoft.UI.Dispatching;
using Microsoft.UI.Xaml.Media.Animation;

namespace BoomBoom.UI;

/// Everything under the title bar: the sidebar, the one stack of pages, and the places of the player's bar, the side
/// panel and Now Playing.
public sealed partial class ShellView : Grid, INavigator
{
    private const double PanelWidth = 340;
    /// From this width on the panel stands beside the pages; in a narrower window it lies over them.
    private const double RoomForPanel = 1100;
    /// How many opened albums, artists and other pages stay as they were, for the way back.
    private const int MostKept = 8;

    private readonly UiContext context;
    private readonly PageHistory history;
    private readonly Sidebar sidebar;
    private readonly Dictionary<string, BoomPage> kept = [];
    private readonly List<string> opened = [];
    private readonly ContentControl host;
    private readonly Grid body = new();
    private readonly SidePanelView panel;
    private readonly Border panelPlace;
    private readonly PlayerBar bar;
    /// The tab the side panel is open on, or null while it is closed: the bar's buttons show it.
    private readonly Observable<SidePanel?> panelShown = new(null);
    private readonly InfoBar trouble = new InfoBar { IsClosable = false, Severity = InfoBarSeverity.Warning }.Id("Shell.Trouble");
    private readonly InfoBar note = new InfoBar { Severity = InfoBarSeverity.Informational }.Id("Shell.Note");
    private readonly Border notePlace;
    private readonly DispatcherQueueTimer noteTime;
    private NowPlayingView? nowPlaying;
    private BoomPage? page;

    public ShellView(AppServices services, ISystemShell shell, Route start)
    {
        context = new UiContext(services, this, shell);
        history = new PageHistory(start);
        sidebar = new Sidebar(context, Open);

        host = new ContentControl
        {
            IsTabStop = false,
            HorizontalContentAlignment = HorizontalAlignment.Stretch,
            VerticalContentAlignment = VerticalAlignment.Stretch,
            ContentTransitions = [new EntranceThemeTransition { FromVerticalOffset = 16 }],
        };
        panel = new SidePanelView(context);
        panelPlace = new Border
        {
            Child = panel, Width = PanelWidth, Visibility = Visibility.Collapsed, BorderThickness = new Thickness(1, 0, 0, 0),
            HorizontalAlignment = HorizontalAlignment.Right,
        };
        panelPlace.Themed(Border.BorderBrushProperty, "CardStrokeColorDefaultBrush");
        panelPlace.Themed(Border.BackgroundProperty, "AcrylicInAppFillColorDefaultBrush");
        bar = new PlayerBar(context, panelShown)
        {
            VerticalAlignment = VerticalAlignment.Bottom, Margin = new Thickness(Theme.Margin, 0, Theme.Margin, 16),
        };
        notePlace = new Border
        {
            Child = note, CornerRadius = new CornerRadius(4), MaxWidth = 480, Visibility = Visibility.Collapsed,
            HorizontalAlignment = HorizontalAlignment.Center, VerticalAlignment = VerticalAlignment.Bottom,
            Margin = new Thickness(Theme.Margin, 0, Theme.Margin, BoomPage.BottomRoom),
        };
        notePlace.Themed(Border.BackgroundProperty, "SolidBackgroundFillColorQuarternaryBrush");
        note.Closed += (_, _) => notePlace.Visibility = Visibility.Collapsed;
        noteTime = DispatcherQueue.CreateTimer();
        noteTime.Interval = TimeSpan.FromSeconds(4);
        noteTime.IsRepeating = false;
        noteTime.Tick += (_, _) => note.IsOpen = false;

        body.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
        body.RowDefinitions.Add(new RowDefinition());
        body.ColumnDefinitions.Add(new ColumnDefinition());
        body.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        body.Children.Add(trouble);
        foreach (var view in new FrameworkElement[] { host, bar, notePlace, panelPlace })
        {
            SetRow(view, 1);
            body.Children.Add(view);
        }
        sidebar.View.Content = body;
        Children.Add(sidebar.View);
        SizeChanged += (_, _) => PlacePanel();

        UpdatePrompt.Watch(this, context);

        var again = new Button { Content = "Try again" }.Id("Shell.TryAgain");
        again.Click += (_, _) => services.Session.RetryBackend();
        trouble.ActionButton = again;
        this.Follow(services.Session.State, state =>
        {
            var failed = state.BackendState as BackendState.Failed;
            trouble.Message = failed?.Message ?? "";
            trouble.IsOpen = failed is not null;
        });
    }

    public UiContext Context => context;
    public event Action? Moved;

    /// Shows the first page. Not before the window has its size and its scale.
    public void Start() => Put(isNew: true);

    // The stack of pages

    public bool CanGoBack => history.CanGoBack;

    public void Open(Route route)
    {
        CloseNowPlaying();
        if (history.Open(route)) Put(isNew: true);
    }

    public void Back()
    {
        if (nowPlaying is not null) CloseNowPlaying();
        else if (history.Back()) Put(isNew: false);
    }

    public void Reload() => page?.Reload();

    public void OpenEndpoint(BrowseEndpoint endpoint, string? title = null) => Open(Route.Of(endpoint, title));
    public void OpenItem(MusicItem item) => context.Actions.Tap(item);
    public void OpenEqualizer() => Open(new Route.Equalizer());
    public void SignIn() => context.Shell.ShowSignIn();
    public void Search() => sidebar.Search();
    public void TogglePane() => sidebar.View.IsPaneOpen = !sidebar.View.IsPaneOpen;

    public void SaveToPlaylist(IReadOnlyList<Song> songs) => _ = PlaylistDialogs.SaveAsync(context, this, songs);

    /// A section keeps its page for as long as the window lives; another page is made anew each time it is opened, and
    /// kept only for the way back to it.
    private void Put(bool isNew)
    {
        var route = history.Current;
        var stays = route.IsSection && route is not Route.Search;
        if (isNew && !stays) kept.Remove(route.Key);
        if (!kept.TryGetValue(route.Key, out var next)) kept[route.Key] = next = Pages.Make(route, context);
        if (!stays)
        {
            opened.Remove(route.Key);
            opened.Add(route.Key);
            if (opened.Count > MostKept)
            {
                kept.Remove(opened[0]);
                opened.RemoveAt(0);
            }
        }
        sidebar.Select(route, history.Section);
        if (!ReferenceEquals(page, next))
        {
            page?.Hidden();
            page = next;
            host.Content = next;
        }
        next.Shown();
        Moved?.Invoke();
        Trace.Write($"page {route.Name}");
    }

    // What lies beside and over the pages

    public void ShowPanel(SidePanel? shown)
    {
        panelShown.Value = shown;
        PutPanel();
    }

    /// Under Now Playing the panel and the bar rest: nothing in them ticks or is fetched.
    private void PutPanel()
    {
        var covered = nowPlaying is not null;
        var shown = covered ? null : panelShown.Value;
        panel.Show(shown);
        panelPlace.Visibility = shown is null ? Visibility.Collapsed : Visibility.Visible;
        bar.IsCovered = covered;
    }

    private void PlacePanel() => SetColumn(panelPlace, ActualWidth >= RoomForPanel ? 1 : 0);

    public void OpenNowPlaying()
    {
        if (nowPlaying is not null) return;
        nowPlaying = new NowPlayingView(context) { Transitions = [new EntranceThemeTransition { FromVerticalOffset = 80 }] };
        // The pages stay as they are behind it, out of reach of the keyboard.
        sidebar.View.IsEnabled = false;
        Children.Add(nowPlaying);
        PutPanel();
        Moved?.Invoke();
    }

    public void CloseNowPlaying()
    {
        if (nowPlaying is null) return;
        Children.Remove(nowPlaying);
        nowPlaying = null;
        sidebar.View.IsEnabled = true;
        PutPanel();
        Moved?.Invoke();
    }

    public bool IsNowPlayingOpen => nowPlaying is not null;

    public void Notify(string message)
    {
        note.Message = message;
        notePlace.Visibility = Visibility.Visible;
        note.IsOpen = true;
        Ui.Announce(note, message);
        noteTime.Start();
    }

    /// Stays until it is closed.
    public void Tell(string message)
    {
        Notify(message);
        noteTime.Stop();
    }
}
