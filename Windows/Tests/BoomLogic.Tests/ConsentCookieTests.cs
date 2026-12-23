using Xunit;

namespace BoomBoom.Logic.Tests;

public class ConsentCookieTests
{
    [Fact]
    public void AProfileWithoutAnAnswerNeedsTheCookie()
    {
        Assert.True(ConsentCookie.IsMissing(new Dictionary<string, string>()));
        Assert.True(ConsentCookie.IsMissing(new Dictionary<string, string> { ["PREF"] = "CAI" }));
        Assert.True(ConsentCookie.IsMissing(new Dictionary<string, string> { ["SOCS"] = "" }));
    }

    [Fact]
    public void TheListenersOwnAnswerStays() =>
        Assert.False(ConsentCookie.IsMissing(new Dictionary<string, string> { ["SOCS"] = "CAESHAgB" }));

    [Theory]
    [InlineData("capture start dQw4w9WgXcQ tab=Loaded", "capture start … tab=Loaded")]
    [InlineData("capture of -_abcdefg-_ set aside for abcdefghijk", "capture of … set aside for …")]
    [InlineData("capture FAILED dQw4w9WgXcQ: Couldn't reach it.", "capture FAILED …: Couldn't reach it.")]
    [InlineData("could not be read, put aside as abcdefghijk.audio.damaged", "could not be read, put aside as ….audio.damaged")]
    [InlineData("page {\"v\":\"dQw4w9WgXcQ\"} watch?v=dQw4w9WgXcQ&t=1", "page {\"v\":\"…\"} watch?v=…&t=1")]
    [InlineData("tab: consent cookie there", "tab: consent cookie there")]
    public void TheLogNamesNoSong(string line, string written) => Assert.Equal(written, SongIds.Without(line));
}
