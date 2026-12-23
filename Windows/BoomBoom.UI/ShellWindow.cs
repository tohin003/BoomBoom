using Microsoft.UI.Composition.SystemBackdrops;
using Microsoft.UI.Windowing;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media;
using Windows.Graphics;

namespace BoomBoom.UI;

/// One page of the sidebar. `Make` runs the first time the page is opened.
public sealed record ShellPage(string Name, string Title, Symbol Icon, Func<FrameworkElement> Make);

/// The window: title bar, sidebar and the page beside it.
public sealed class ShellWindow : Window
{
    private readonly NavigationView navigation = new NavigationView
    {
        IsSettingsVisible = false,
        IsBackButtonVisible = NavigationViewBackButtonVisible.Collapsed,
        OpenPaneLength = 240,
    }.Id("Shell.Navigation");
    private readonly Dictionary<string, FrameworkElement> made = [];

    public ShellWindow(AppOptions options, IReadOnlyList<ShellPage> pages)
    {
        Title = "BoomBoom";

        var root = new Grid().Id("Shell.Root");
        root.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
        root.RowDefinitions.Add(new RowDefinition());
        var titleBar = new TitleBar { Title = "BoomBoom" }.Id("Shell.TitleBar");
        root.Children.Add(titleBar);
        Grid.SetRow(navigation, 1);
        root.Children.Add(navigation);

        root.RequestedTheme = options.Theme switch
        {
            "light" => ElementTheme.Light,
            "dark" => ElementTheme.Dark,
            _ => ElementTheme.Default,
        };

        // Mica needs Windows 11; on Windows 10 the window gets the plain colour of its theme.
        if (MicaController.IsSupported()) SystemBackdrop = new MicaBackdrop();
        else root.Themed(Panel.BackgroundProperty, "SolidBackgroundFillColorBaseBrush");

        foreach (var page in pages)
        {
            var item = new NavigationViewItem { Content = page.Title, Icon = new SymbolIcon(page.Icon), Tag = page }.Id($"Nav.{page.Name}");
            navigation.MenuItems.Add(item);
        }
        navigation.SelectionChanged += (_, change) =>
        {
            if ((change.SelectedItem as NavigationViewItem)?.Tag is ShellPage page) Show(page);
        };

        Content = root;
        ExtendsContentIntoTitleBar = true;
        SetTitleBar(titleBar);
        AppWindow.TitleBar.PreferredHeightOption = TitleBarHeightOption.Tall;
        void PaintCaptionButtons() => AppWindow.TitleBar.PreferredTheme =
            root.ActualTheme == ElementTheme.Light ? TitleBarTheme.Light : TitleBarTheme.Dark;
        root.ActualThemeChanged += (_, _) => PaintCaptionButtons();
        PaintCaptionButtons();

        var icon = Path.Combine(AppContext.BaseDirectory, "Assets", "BoomBoom.ico");
        if (File.Exists(icon)) AppWindow.SetIcon(icon);
        if (options.Size is { } size) AppWindow.Resize(new SizeInt32(size.Width, size.Height));

        Open(options.Page ?? pages[0].Name);
    }

    /// Opens a page by its name; an unknown name opens the first one.
    public void Open(string name)
    {
        var items = navigation.MenuItems.OfType<NavigationViewItem>().ToList();
        navigation.SelectedItem = items.FirstOrDefault(item => (item.Tag as ShellPage)?.Name == name) ?? items.FirstOrDefault();
    }

    public void BringToFront()
    {
        if (AppWindow.Presenter is OverlappedPresenter { State: OverlappedPresenterState.Minimized } presenter) presenter.Restore();
        AppWindow.Show();
        Activate();
        AppWindow.MoveInZOrderAtTop();
    }

    private void Show(ShellPage page)
    {
        if (!made.TryGetValue(page.Name, out var view)) made[page.Name] = view = page.Make();
        navigation.Content = view;
        Trace.Write($"page {page.Name}");
    }
}
