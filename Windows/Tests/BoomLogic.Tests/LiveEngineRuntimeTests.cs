using BoomBoom.Core;
using BoomBoom.Logic;
using Xunit;

namespace BoomBoom.Logic.Tests;

/// <summary>Everything put together as the app does it, on the stand-in tab, engine and network.</summary>
public class LiveEngineRuntimeTests
{
    private sealed class Backend : ISessionBackend
    {
        public BackendState State => new BackendState.Ready();
        public bool IsSignedIn => false;
        public event Action? Changed { add { } remove { } }
        public IReadOnlyList<SessionProfile> Profiles => [];
        public int ProfileLimit => 3;
        public void SwitchProfile(string id) { }
        public string? AddProfile() => null;
        public Task RemoveProfileAsync(string id) => Task.CompletedTask;
        public Task DidFinishSignInAsync(string profile) => Task.CompletedTask;
        public Task SignOutAsync() => Task.CompletedTask;
        public void Reload() { }
    }

    [Fact]
    public void ASongIsChosenFetchedPlayedKeptAndPlayedAgainAfterARestart() => CaptureRig.Run(async rig =>
    {
        var folder = Path.Combine(rig.Folder, "data");
        var song = new Song("aaaaaaaaaaa", "A", Duration: 30);
        BoomRuntime Launch() => new(new StubApi(), rig.Tab, new Backend(), rig.Native, rig.Network, rig.Storage, folder, rig.Trace.Add, rig.Clock);

        rig.ServeSongs();
        var runtime = Launch();
        runtime.Start();
        runtime.Player.Play([song], 0);
        runtime.Downloads.Download(song);
        rig.Pass(1);
        rig.Native.Look();
        rig.Pass(1);
        await rig.SettleAsync();
        await runtime.Cache.RefreshAsync();
        // The download is written on a thread of its own, in a folder the rig does not know.
        for (var i = 0; i < 500 && !runtime.Downloads.Items.All(it => it.IsDownloaded); i++)
        {
            await Task.Delay(10);
            rig.Pass(1);
        }
        Assert.IsType<PlaybackStatus.Playing>(runtime.Player.Status);
        Assert.Contains(rig.Trace, line => line.StartsWith("first sound of aaaaaaaaaaa after", StringComparison.Ordinal));
        Assert.True(Assert.Single(runtime.Downloads.Items).IsDownloaded);
        Assert.Equal("Speakers", runtime.Equalizer.Output);
        Assert.NotNull(rig.Native.Sound);
        runtime.Dispose();
        rig.Native.EndWait();

        rig.Tab.OnLoad = null;
        rig.Network.Turn(isOnline: false);
        rig.Tab.Phase = new TabPhase.Failed("No connection.");
        var again = Launch();
        again.Start();
        Assert.True(Assert.Single(again.Downloads.Items).IsDownloaded);
        again.Player.Play([song], 0);
        Assert.True(rig.Native.Now!.Value.Track.IsComplete);
        Assert.True(rig.Native.IsPlaying);
        again.Dispose();
    });
}
