using Xunit;

namespace BoomBoom.Core.Tests;

/// Requests for one account are never sent with another's cookies.
public class ProfileTests
{
    /// The hidden tab: the listener may switch in it at any moment.
    private sealed class Tab : IInnerTubeSessionProviding
    {
        public string Profile { get; set; } = "one";

        public Task<InnerTubeSession> CurrentSessionAsync(CancellationToken cancel = default) =>
            Task.FromResult(Sessions.SignedIn with { Profile = Profile });
    }

    [Fact]
    public async Task ARequestForAProfileThatIsNoLongerActiveIsNotSent()
    {
        var tab = new Tab();
        var transport = new FakeTransport(fallback: new FakeTransport.Reply.Text(200, """{"playlistId":"PLnew"}"""));
        IMusicApi all = new InnerTubeClient(tab, transport);
        var one = all.ForProfile("one");
        Assert.Equal("PLnew", await one.CreatePlaylistAsync("Mix", "", PlaylistPrivacy.Private, []));
        tab.Profile = "two";
        await Assert.ThrowsAsync<MusicApiException.SignedOut>(() => one.CreatePlaylistAsync("Mix", "", PlaylistPrivacy.Private, []));
        await Assert.ThrowsAsync<MusicApiException.SignedOut>(() => one.EditPlaylistAsync("PLnew", null, "text", null));
        await Assert.ThrowsAsync<MusicApiException.SignedOut>(() => one.PlaylistAsync("PLnew"));
        Assert.Single(transport.Requests);
        // The client the screens use follows the listener, and no request names the profile.
        await all.CreatePlaylistAsync("Mix", "", PlaylistPrivacy.Private, []);
        Assert.Equal(2, transport.Requests.Count);
        Assert.Equal(transport.Requests[0].Body, transport.Requests[1].Body);
    }
}
