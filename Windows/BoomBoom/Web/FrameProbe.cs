using System.Diagnostics;
using System.Globalization;
using Microsoft.Web.WebView2.Core;
using Trace = BoomBoom.UI.Trace;

namespace BoomBoom.Web;

/// <summary>
/// <c>--tab-check</c>: whether a page in a window nobody sees gets its animation frames, and stops getting them at rest.
/// Without network. One line for each measurement in the trace.
/// </summary>
internal static class FrameProbe
{
    /// <summary>Chromium's own rate is 60; the site's work needs far less.</summary>
    private const double Enough = 20;
    private const double NextToNone = 2;

    private const string Page = "data:text/html,<title>frames</title><script>var n=0;(function f(){n++;requestAnimationFrame(f)})()</script>";
    private static readonly TimeSpan Measured = TimeSpan.FromSeconds(3);
    private static readonly TimeSpan ShortSettle = TimeSpan.FromSeconds(3);

    /// <summary>True when the window the hidden tab uses passes; the other ways to hide are measured for comparison.</summary>
    public static async Task<bool> RunAsync(Browser browser)
    {
        try
        {
            var clock = Stopwatch.StartNew();
            var environment = await browser.EnvironmentAsync();
            Trace.Write($"check: WebView2 {environment.BrowserVersionString}, started in {clock.ElapsedMilliseconds} ms");
        }
        catch (Exception error)
        {
            Trace.Fault("the check: no browser", error);
            return false;
        }

        var passes = false;
        foreach (var hiding in Enum.GetValues<Hiding>().OrderBy(each => each != HostWindow.ForTab))
        {
            try
            {
                var (busy, rest) = await MeasureAsync(browser, hiding);
                var isGood = busy >= Enough && rest <= NextToNone;
                if (hiding == HostWindow.ForTab) passes = isGood;
                Trace.Write(string.Create(CultureInfo.InvariantCulture,
                    $"check: frames {hiding}{(hiding == HostWindow.ForTab ? " (the tab's)" : "")}: {busy:F1} a second with work, " +
                    $"{rest:F1} at rest, {(isGood ? "good" : "not good")}"));
            }
            catch (Exception error)
            {
                Trace.Write($"check: frames {hiding}: could not be measured");
                Trace.Fault("the check", error);
            }
        }
        Trace.Write($"check: at rest means {ShortSettle.TotalSeconds:F0} s after the last work here, {HiddenTab.Settle.TotalSeconds:F0} s in the app");
        return passes;
    }

    private static async Task<(double Busy, double Idle)> MeasureAsync(Browser browser, Hiding hiding)
    {
        using var window = new HostWindow(hiding);
        var controller = await browser.OpenAsync(window, null);
        // The same gate the hidden tab has, with a shorter wait.
        var gate = new FrameGate(ShortSettle, isOpen => controller.IsVisible = isOpen) { HasWork = true };
        try
        {
            controller.IsVisible = gate.IsOpen;
            var loaded = new TaskCompletionSource();
            // Held to the end, as in the hidden tab.
            var web = controller.CoreWebView2;
            web.NavigationCompleted += (_, _) => loaded.TrySetResult();
            web.Navigate(Page);
            await loaded.Task.WaitAsync(TimeSpan.FromSeconds(8));
            var busy = await CountAsync(web);
            gate.HasWork = false;
            await Task.Delay(ShortSettle + TimeSpan.FromMilliseconds(500));
            return (busy, await CountAsync(web));
        }
        finally
        {
            gate.Stop();
            controller.Close();
        }
    }

    private static async Task<double> CountAsync(CoreWebView2 web)
    {
        async Task<double> SoFar() => double.Parse(await web.ExecuteScriptAsync("n"), CultureInfo.InvariantCulture);
        var clock = Stopwatch.StartNew();
        var before = await SoFar();
        await Task.Delay(Measured);
        return (await SoFar() - before) / clock.Elapsed.TotalSeconds;
    }
}
