namespace BoomBoom.UI.Design;

/// What only the app itself can do, not its screens.
public interface ISystemShell
{
    /// A page in the listener's own browser. Anything but http and https is refused.
    void OpenUrl(string address);
    /// The sign-in window: for the first account, or for another one.
    void ShowSignIn();
    void OpenDataFolder();
    /// The diagnostic log, shown in its folder.
    void ShowLog();
    void Quit();
    /// "1.0 (12)".
    string Version { get; }
    /// Whether closing the window can leave BoomBoom playing, with its icon by the clock to come back by.
    bool CanStayByTheClock { get; }
}

/// Everything a page needs. One for each window.
public sealed class UiContext(AppServices services, INavigator navigator, ISystemShell shell)
{
    public AppServices Services { get; } = services;
    public INavigator Navigator { get; } = navigator;
    public ISystemShell Shell { get; } = shell;
    public DownloadStore Downloads => Services.Downloads;
    /// Null in the preview and in a build that does not know its own number.
    public UpdateStore? Updates => Services.Updates;

    public ItemActions Actions { get; } = new(services, navigator);
    public SongChanges Changes { get; } = new(services);
    public DownloadMarks Marks { get; } = new(services.Downloads);
    public DownloadCollector Collector { get; } = new(services.Api, services.Downloads, navigator.Notify);

    /// False while the window is hidden or minimised: what ticks or moves rests then.
    public Observable<bool> IsVisible { get; } = new(true);

    /// The window's colours: the window follows it, the settings change it.
    public Observable<ElementTheme> Theme { get; } = new(ElementThemeOf(SettingsLogic.Theme(services.Storage)));

    public static ElementTheme ElementThemeOf(ThemeChoice choice) => choice switch
    {
        ThemeChoice.Light => ElementTheme.Light,
        ThemeChoice.Dark => ElementTheme.Dark,
        _ => ElementTheme.Default,
    };
}

public static class FollowExtensions
{
    /// Shows the value now and after each change, for as long as the view is in the window. A view that comes back
    /// shows what it missed.
    public static void Follow<T>(this FrameworkElement view, Observable<T> value, Action<T> show)
    {
        var follows = false;
        view.Loaded += (_, _) =>
        {
            if (follows) return;
            follows = true;
            value.Changed += show;
            show(value.Value);
        };
        view.Unloaded += (_, _) =>
        {
            // A view that moved hears of leaving its old place after it came to the new one.
            if (view.IsLoaded || !follows) return;
            follows = false;
            value.Changed -= show;
        };
        show(value.Value);
    }
}
