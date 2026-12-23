using Xunit;

namespace BoomBoom.Core.Tests;

public class LiveTests
{
    /// Against the real service, signed out. Runs only when BOOM_LIVE=1.
    [Fact]
    public async Task SearchFindsSongs()
    {
        // shortcut: xunit 2 has no runtime skip, so without BOOM_LIVE this reports as passed; use xunit 3 to show a skip.
        if (Environment.GetEnvironmentVariable("BOOM_LIVE") != "1") return;
        var api = new InnerTubeClient(new BootstrapSessionProvider());
        var results = await api.SearchAsync("oasis wonderwall", SearchFilter.Songs);
        Assert.Contains(results.Shelves.SelectMany(s => s.Items), item => item.AsSong != null);
    }
}
