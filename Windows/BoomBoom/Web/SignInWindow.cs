using BoomBoom.Logic;
using BoomBoom.UI;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;
using Microsoft.Web.WebView2.Core;
using Windows.Graphics;

namespace BoomBoom.Web;

/// <summary>
/// Google's own sign-in page in a window on one browser profile, the one the hidden tab uses for that account, so signing in
/// here signs that profile in. The app never sees what is typed: it only notices, from the address, when Google sends the
/// listener back to YouTube Music, and then closes the window by itself.
/// <para>Not tested against a real sign-in: that needs a real account and must never be typed by a machine.</para>
/// </summary>
internal sealed class SignInWindow : Window
{
    /// <summary>Google's page for signing in to YouTube Music; it returns to music.youtube.com when done.</summary>
    private const string Start = "https://accounts.google.com/ServiceLogin?ltmpl=music&service=youtube&uilel=3&passive=true" +
        "&continue=https%3A%2F%2Fwww.youtube.com%2Fsignin%3Faction_handle_signin%3Dtrue%26app%3Ddesktop" +
        "%26next%3Dhttps%253A%252F%252Fmusic.youtube.com%252F";

    private readonly HiddenTab tab;
    private readonly string profile;
    private readonly WebView2 view = new WebView2().Id("SignIn.Page");
    private readonly ProgressBar progress = new ProgressBar { IsIndeterminate = true, VerticalAlignment = VerticalAlignment.Top }.Id("SignIn.Progress");
    private readonly Grid root = new Grid().Id("SignIn.Root");

    /// <summary>Held for as long as the window lives: the browser's events go through this very object, and one that nobody
    /// holds is collected and then called.</summary>
    private CoreWebView2? held;
    private bool didSignIn;

    /// <param name="profile">The profile to sign in, from <see cref="SessionStore.BeginAddingAccount"/>.</param>
    public SignInWindow(HiddenTab tab, SessionStore session, string profile)
    {
        this.tab = tab;
        this.profile = profile;
        Title = "Sign in";
        AutomationProperties.SetName(progress, "Loading");
        root.Themed(Panel.BackgroundProperty, "SolidBackgroundFillColorBaseBrush");
        root.Children.Add(view);
        root.Children.Add(progress);
        Content = root;
        var icon = Path.Combine(AppContext.BaseDirectory, "Assets", "BoomBoom.ico");
        if (File.Exists(icon)) AppWindow.SetIcon(icon);
        root.Loaded += (_, _) => AppWindow.Resize(new SizeInt32((int)(520 * root.XamlRoot.RasterizationScale), (int)(720 * root.XamlRoot.RasterizationScale)));
        Closed += (_, _) =>
        {
            view.Close();
            if (didSignIn) session.FinishAddingAccount(profile);
            else session.CancelAddingAccount(profile);
        };
        _ = LoadAsync();
    }

    private async Task LoadAsync()
    {
        try
        {
            await view.EnsureCoreWebView2Async(await tab.Browser.EnvironmentAsync(), await tab.Browser.OptionsAsync(HiddenTab.BrowserNameOf(profile)));
            var web = held = view.CoreWebView2;
            web.Settings.AreDevToolsEnabled = false;
            web.Settings.AreHostObjectsAllowed = false;
            web.Settings.IsWebMessageEnabled = false;
            web.Settings.IsGeneralAutofillEnabled = false;
            web.Settings.IsPasswordAutosaveEnabled = false;
            web.Settings.IsStatusBarEnabled = false;
            web.NavigationStarting += (_, load) => Starting(web, load);
            web.NavigationCompleted += (_, done) =>
            {
                progress.Visibility = Visibility.Collapsed;
                // The host alone: the rest of the address belongs to the listener.
                if (Uri.TryCreate(web.Source, UriKind.Absolute, out var page)) Trace.Write($"sign-in page: {page.Host} {(done.IsSuccess ? "shown" : "failed")}");
            };
            web.LaunchingExternalUriScheme += (_, request) => request.Cancel = true;
            web.DownloadStarting += (_, request) => request.Cancel = true;
            web.NewWindowRequested += (sender, request) =>
            {
                // "Help" and "Privacy": in the listener's own browser.
                request.Handled = true;
                if (request.IsUserInitiated && Uri.TryCreate(request.Uri, UriKind.Absolute, out var address) && address.Scheme == "https")
                    _ = Windows.System.Launcher.LaunchUriAsync(address);
            };
            web.Navigate(Start);
        }
        catch (Exception error)
        {
            Trace.Fault("the sign-in window", error);
            root.Children.Clear();
            root.Children.Add(new TextBlock
            {
                Text = error is BrowserMissingException
                    ? "Signing in needs Microsoft WebView2, which is missing on this PC. Install it from https://go.microsoft.com/fwlink/p/?LinkId=2124703"
                    : "Google's sign-in page couldn't be opened. Close this window and try again.",
                TextWrapping = TextWrapping.Wrap,
                IsTextSelectionEnabled = true,
                Margin = new Thickness(UI.Theme.Margin),
                VerticalAlignment = VerticalAlignment.Center,
            }.Id("SignIn.Failed"));
        }
    }

    private void Starting(CoreWebView2 web, CoreWebView2NavigationStartingEventArgs load)
    {
        if (!Uri.TryCreate(load.Uri, UriKind.Absolute, out var address) || address.Scheme != "https")
        {
            load.Cancel = true;
            return;
        }
        progress.Visibility = Visibility.Visible;
        if (address.Host != HiddenTab.Host || didSignIn) return;
        // Back on YouTube Music: Google is done, and the page itself is not needed here.
        load.Cancel = true;
        didSignIn = true;
        _ = CloseWhenSignedInAsync(web);
    }

    /// <summary>Google's last answer may still be settling into the store.</summary>
    private async Task CloseWhenSignedInAsync(CoreWebView2 web)
    {
        for (var look = 0; look < 5; look++)
        {
            if (await HiddenTab.CookiesAsync(web) is not { } cookies || PageSession.AreSignedIn(cookies)) break;
            await Task.Delay(400);
        }
        Close();
    }
}
