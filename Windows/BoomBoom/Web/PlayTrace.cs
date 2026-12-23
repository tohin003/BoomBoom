using System.Globalization;
using BoomBoom.Logic;
using BoomBoom.UI;
using Microsoft.UI.Dispatching;

namespace BoomBoom.Web;

/// <summary>
/// For <c>--trace</c>: one line a second about what plays, and every few seconds what the hidden page's player is doing while
/// nothing sounds. Only states, counts and formats: no title, no address, no name of a device (people name them after
/// themselves).
/// </summary>
internal sealed class PlayTrace
{
    private const int SilentSecondsBetweenReports = 5;

    /// <summary>Chosen field by field from the script's own report: how its requests fared, and what the service said.</summary>
    private const string PageReport =
        "(function () { var r = window.__boom.report(), m = r.media, p = r.player || {}; return { path: location.pathname, " +
        "requests: m.requests, answers: m.answers, failures: m.failures, status: m.lastStatus, failure: m.lastFailure, " +
        "errors: r.playerErrors, playability: r.playability, state: p.state, loaded: p.loaded, " +
        "drm: r.offer && r.offer.drm, sabr: r.offer && r.offer.sabr }; })()";

    private readonly DispatcherQueueTimer timer = DispatcherQueue.GetForCurrentThread().CreateTimer();
    private readonly BoomRuntime runtime;
    private readonly INativeEngine native;
    private readonly HiddenTab tab;
    private int silentSeconds;

    public PlayTrace(BoomRuntime runtime, INativeEngine native, HiddenTab tab)
    {
        this.runtime = runtime;
        this.native = native;
        this.tab = tab;
        timer.Interval = TimeSpan.FromSeconds(1);
        timer.Tick += (_, _) => Look();
        timer.Start();
    }

    public void Stop() => timer.Stop();

    private void Look()
    {
        var status = runtime.Player.Status;
        var clock = runtime.Player.Clock.State.Value;
        var output = native.OutputInfo;
        var phase = status is PlaybackStatus.Failed failed ? $"Failed \"{failed.Message}\"" : status.GetType().Name;
        var device = !output.Running ? "stopped" : !output.HasDevice ? "no device, time kept in silence"
            : $"device {output.SampleRate} Hz {(output.Resampled ? $"resampled to {output.NativeRate} Hz" : "not resampled")} {output.Channels} ch";
        Trace.Write(string.Create(CultureInfo.InvariantCulture,
            $"play: phase={phase} position={clock.Position:F1}/{clock.Duration:F1} buffered={clock.BufferedFraction:P0} " +
            $"format=\"{runtime.Player.AudioFormat ?? "-"}\" output=\"{device}\" sounding={output.SoundingFrames} underruns={output.Underruns} " +
            $"tab={tab.Phase.GetType().Name} frames={(tab.HasFrames ? "yes" : "no")} refused={tab.Refused}"));
        silentSeconds = status is PlaybackStatus.Loading or PlaybackStatus.Buffering or PlaybackStatus.Failed ? silentSeconds + 1 : 0;
        if (silentSeconds > 0 && silentSeconds % SilentSecondsBetweenReports == 0) _ = ReportPageAsync();
    }

    private async Task ReportPageAsync() =>
        Trace.Write($"page: {HiddenTab.ForTrace(await tab.CallAsync(PageReport) ?? "no answer")}");
}
