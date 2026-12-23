using System.Globalization;
using Microsoft.UI.Composition.SystemBackdrops;
using Microsoft.UI.Input;
using Microsoft.UI.Windowing;
using Microsoft.UI.Xaml.Input;
using Windows.Graphics;
using Windows.System;
using Windows.UI;
using Windows.UI.Core;

namespace BoomBoom.UI;

/// The window: title bar, keys, theme, and whether anyone can see it. What is in it is `ShellView`.
public sealed partial class ShellWindow : Window
{
    private readonly Grid root = new Grid().Id("Shell.Root");
    private readonly TitleBar titleBar = new TitleBar { Title = "BoomBoom" }.Id("Shell.TitleBar");
    private readonly ShellView? view;
    private bool isClosed;

    /// <param name="services">Null when the player could not start: the window then says so.</param>
    public ShellWindow(AppOptions options, AppServices? services, ISystemShell shell)
    {
        Styles.Add();
        Title = "BoomBoom";
        root.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
        root.RowDefinitions.Add(new RowDefinition());
        // Now Playing is dark in both themes, and so is the bar above it.
        var shade = new Border { Background = new SolidColorBrush(Color.FromArgb(255, 32, 32, 32)), Visibility = Visibility.Collapsed };
        root.Children.Add(shade);
        root.Children.Add(titleBar);
        ElementTheme? asked = options.Theme switch
        {
            "light" => ElementTheme.Light,
            "dark" => ElementTheme.Dark,
            _ => null,
        };
        root.RequestedTheme = asked ?? ElementTheme.Default;
        // Mica needs Windows 11; on Windows 10 the window gets the plain colour of its theme.
        if (MicaController.IsSupported()) SystemBackdrop = new MicaBackdrop();
        else root.Themed(Panel.BackgroundProperty, "SolidBackgroundFillColorBaseBrush");

        FrameworkElement inside;
        if (services is null) inside = Broken(shell);
        else
        {
            inside = view = new ShellView(services, shell, Route.Parse(options.Page) ?? new Route.Home());
            if (asked is { } theme) view.Context.Theme.Value = theme;
            root.RequestedTheme = view.Context.Theme.Value;
            view.Context.Theme.Changed += chosen => root.RequestedTheme = chosen;
            titleBar.IsPaneToggleButtonVisible = true;
            titleBar.PaneToggleRequested += (_, _) => view.TogglePane();
            titleBar.IsBackButtonVisible = true;
            titleBar.IsBackButtonEnabled = false;
            titleBar.BackRequested += (_, _) => view.Back();
            view.Moved += () =>
            {
                titleBar.IsBackButtonEnabled = view.CanGoBack || view.IsNowPlayingOpen;
                shade.Visibility = view.IsNowPlayingOpen ? Visibility.Visible : Visibility.Collapsed;
                titleBar.RequestedTheme = view.IsNowPlayingOpen ? ElementTheme.Dark : ElementTheme.Default;
            };
            AddKeys(view);
        }
        Grid.SetRow(inside, 1);
        root.Children.Add(inside);

        Content = root;
        if (options.WatchesFrames) FrameWatch.Follow(root);
        ExtendsContentIntoTitleBar = true;
        SetTitleBar(titleBar);
        AppWindow.TitleBar.PreferredHeightOption = TitleBarHeightOption.Standard;
        void PaintCaptionButtons() => AppWindow.TitleBar.PreferredTheme =
            titleBar.ActualTheme == ElementTheme.Light ? TitleBarTheme.Light : TitleBarTheme.Dark;
        titleBar.ActualThemeChanged += (_, _) => PaintCaptionButtons();
        PaintCaptionButtons();

        var icon = Path.Combine(AppContext.BaseDirectory, "Assets", "BoomBoom.ico");
        if (File.Exists(icon)) AppWindow.SetIcon(icon);
        if (options.Size is { } size) AppWindow.Resize(new SizeInt32(size.Width, size.Height));

        // Minimised is not hidden to Windows, and not seen either.
        AppWindow.Changed += (_, change) => { if (change.DidPresenterChange || change.DidVisibilityChange || change.DidSizeChange) TellVisible(); };
        VisibilityChanged += (_, _) => TellVisible();
        Closed += (_, _) => isClosed = true;

        root.Loaded += Loaded;
    }

    /// Whether the window can be seen. Null when the player could not start.
    public Observable<bool>? IsSeen => view?.Context.IsVisible;

    public void BringToFront()
    {
        if (AppWindow.Presenter is OverlappedPresenter { State: OverlappedPresenterState.Minimized } presenter) presenter.Restore();
        AppWindow.Show();
        Activate();
        AppWindow.MoveInZOrderAtTop();
    }

    private void Loaded(object sender, RoutedEventArgs args)
    {
        root.Loaded -= Loaded;
        void TakeScale()
        {
            Cover.ScreenScale = root.XamlRoot.RasterizationScale;
            Trace.Write(string.Create(CultureInfo.InvariantCulture, $"screen scale: {Cover.ScreenScale}"));
            if (AppWindow.Presenter is not OverlappedPresenter presenter) return;
            presenter.PreferredMinimumWidth = (int)(640 * Cover.ScreenScale);
            presenter.PreferredMinimumHeight = (int)(480 * Cover.ScreenScale);
        }
        root.XamlRoot.Changed += (_, _) => { if (root.XamlRoot.RasterizationScale != Cover.ScreenScale) TakeScale(); };
        TakeScale();
        view?.Start();
    }

    public void Tell(string message) => view?.Tell(message);

    private void TellVisible()
    {
        if (view is null || isClosed) return;
        view.Context.IsVisible.Value = AppWindow.IsVisible
            && AppWindow.Presenter is not OverlappedPresenter { State: OverlappedPresenterState.Minimized };
    }

    private static PageState Broken(ISystemShell shell)
    {
        var state = new PageState("Shell.Broken");
        var words = Ui.Header("BoomBoom can't play music on this computer");
        words.TextWrapping = TextWrapping.Wrap;
        words.MaxLines = 0;
        var advice = Ui.Body("A part of BoomBoom is missing, or it belongs to another version. Install BoomBoom again: your songs, your settings and your sign-in stay as they are.");
        var get = Ui.Pill("Get BoomBoom", Glyphs.Download, () => shell.OpenUrl("https://getboomboom.vercel.app"), isAccent: true).Id("Shell.Broken.Get");
        var quit = new Button { Content = "Quit", CornerRadius = new CornerRadius(16) };
        quit.Click += (_, _) => shell.Quit();
        state.Show(new StackPanel
        {
            Spacing = 16, MaxWidth = 460, Padding = new Thickness(Theme.Margin), VerticalAlignment = VerticalAlignment.Center,
            Children = { words, advice, new StackPanel { Orientation = Orientation.Horizontal, Spacing = 8, Children = { get, quit } } },
        });
        return state;
    }

    // Keys

    private void AddKeys(ShellView shown)
    {
        // Or Windows writes them into a tooltip over the whole window.
        root.KeyboardAcceleratorPlacementMode = KeyboardAcceleratorPlacementMode.Hidden;
        Key(VirtualKey.F, VirtualKeyModifiers.Control, shown.Search);
        Key(VirtualKey.Left, VirtualKeyModifiers.Menu, shown.Back);
        Key(VirtualKey.GoBack, VirtualKeyModifiers.None, shown.Back);
        Key(VirtualKey.R, VirtualKeyModifiers.Control, shown.Reload);
        Key(VirtualKey.F5, VirtualKeyModifiers.None, shown.Reload);
        Key(VirtualKey.F11, VirtualKeyModifiers.None, ToggleFullScreen);
        AddPlayerKeys(shown);
        for (var i = 0; i < Route.Numbered.Count; i++)
        {
            var route = Route.Numbered[i];
            Key(VirtualKey.Number1 + i, VirtualKeyModifiers.Control, () => shown.Open(route));
        }
        // Escape belongs to whatever is open first: only what nothing else wanted closes Now Playing or full screen.
        root.KeyDown += (_, key) =>
        {
            if (key.Key != VirtualKey.Escape) return;
            if (shown.IsNowPlayingOpen) shown.CloseNowPlaying();
            else if (AppWindow.Presenter.Kind == AppWindowPresenterKind.FullScreen) ToggleFullScreen();
            else return;
            key.Handled = true;
        };
        // The mouse's back button, also over a row that takes presses for itself.
        root.AddHandler(UIElement.PointerPressedEvent, new PointerEventHandler((_, press) =>
        {
            if (press.GetCurrentPoint(root).Properties.IsXButton1Pressed) shown.Back();
        }), handledEventsToo: true);
    }

    /// The player's keys, never while a text is being typed. Space comes only when nothing else wanted it (a focused
    /// button or row does); the others are taken before the lists, which would move their focus with them.
    private void AddPlayerKeys(ShellView shown)
    {
        static bool Held(VirtualKey key) =>
            InputKeyboardSource.GetKeyStateForCurrentThread(key).HasFlag(CoreVirtualKeyStates.Down);
        bool IsTyping() => FocusManager.GetFocusedElement(root.XamlRoot) is TextBox or PasswordBox or RichEditBox;
        var context = shown.Context;
        var player = context.Services.Player;
        root.KeyDown += (_, key) =>
        {
            if (key.Key != VirtualKey.Space || IsTyping() || Held(VirtualKey.Control) || Held(VirtualKey.Menu)) return;
            player.TogglePlayPause();
            key.Handled = true;
        };
        root.PreviewKeyDown += (_, key) =>
        {
            if (!Held(VirtualKey.Control) || Held(VirtualKey.Menu) || IsTyping()) return;
            // There Ctrl with an arrow goes to the next dot of the equaliser.
            if (FocusManager.GetFocusedElement(root.XamlRoot) is SoundDotView) return;
            if (Held(VirtualKey.Shift))
            {
                if (key.Key != VirtualKey.S) return;
                player.ToggleShuffle();
            }
            else if (key.Key == VirtualKey.Right) player.Next();
            else if (key.Key == VirtualKey.Left) player.Previous();
            else if (key.Key == VirtualKey.Up) player.Volume = PlayerWords.Stepped(player.Volume, 1);
            else if (key.Key == VirtualKey.Down) player.Volume = PlayerWords.Stepped(player.Volume, -1);
            else if (key.Key == VirtualKey.L) PlayerMenus.Rate(context, LikeStatus.Like);
            else return;
            key.Handled = true;
        };
    }

    private void Key(VirtualKey key, VirtualKeyModifiers with, Action action)
    {
        var accelerator = new KeyboardAccelerator { Key = key, Modifiers = with };
        accelerator.Invoked += (_, pressed) =>
        {
            pressed.Handled = true;
            action();
        };
        root.KeyboardAccelerators.Add(accelerator);
    }

    private void ToggleFullScreen() => AppWindow.SetPresenter(
        AppWindow.Presenter.Kind == AppWindowPresenterKind.FullScreen ? AppWindowPresenterKind.Default : AppWindowPresenterKind.FullScreen);
}
