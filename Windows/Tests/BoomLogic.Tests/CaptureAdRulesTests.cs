using BoomBoom.Logic;
using Xunit;

namespace BoomBoom.Logic.Tests;

/// <summary>The iPhone app's own rules, read the way the hidden tab reads them.</summary>
public class CaptureAdRulesTests
{
    private readonly AdRules rules = AdRules.Parse(File.ReadAllText(Resource("ad-rules.json")));

    /// <summary>What the hidden page only shows.</summary>
    private readonly AdRules tabRules = AdRules.Parse(File.ReadAllText(Resource("tab-rules.json")));

    private static string Resource(string name)
    {
        var root = new DirectoryInfo(AppContext.BaseDirectory);
        while (!Directory.Exists(Path.Combine(root.FullName, "Packages"))) root = root.Parent!;
        return Path.Combine(root.FullName, "Packages/BoomEngine/Sources/BoomPlayer/Resources", name);
    }

    [Theory]
    [InlineData("https://rr5---sn-ci5gup-cvhe.googlevideo.com/videoplayback?expire=1&ei=x&ip=1&id=o-A&itag=251&source=youtube&ctier=A&mime=audio%2Fwebm")]
    [InlineData("https://rr1---sn-abc.googlevideo.com/videoplayback?ctier=SH&itag=140&pcm2=yes&sabr=1")]
    [InlineData("https://redirector.googlevideo.com/videoplayback?itag=251&ctier=A")]
    public void NeverRefusesTheMediaRequests(string url)
    {
        Assert.True(AdRules.IsMedia(url));
        Assert.False(rules.Refuses(url));
        Assert.False(tabRules.Refuses(url, isStyleSheet: true));
    }

    [Fact]
    public void RefusesAdAndTrackingHosts()
    {
        string[] refused =
        [
            "https://googleads.g.doubleclick.net/pagead/id",
            "https://pagead2.googlesyndication.com/pagead/js/adsbygoogle.js",
            "https://www.google-analytics.com/analytics.js",
            "https://www.youtube.com/pagead/viewthroughconversion/1/",
            "https://music.youtube.com/api/stats/ads?ver=2",
            "https://www.youtube.com/ptracking?pltype=content",
            "https://music.youtube.com/youtubei/v1/player/ad_break?prettyPrint=false",
            "https://s0.2mdn.net/ads/x.mp4",
        ];
        Assert.All(refused, url => Assert.True(rules.Refuses(url), url));
        Assert.Equal(refused.Length, rules.Refused);
    }

    [Theory]
    [InlineData("https://music.youtube.com/")]
    [InlineData("https://music.youtube.com/youtubei/v1/player?prettyPrint=false")]
    [InlineData("https://music.youtube.com/youtubei/v1/next?prettyPrint=false")]
    [InlineData("https://www.youtube.com/s/player/abc/player_ias.vflset/en_US/base.js")]
    [InlineData("https://accounts.google.com/ServiceLogin")]
    [InlineData("https://i.ytimg.com/vi/x/hqdefault.jpg")]
    [InlineData("https://music.youtube.com/api/stats/playback?ns=yt")]
    public void LetsTheSiteItselfThrough(string url) => Assert.False(rules.Refuses(url));

    [Fact]
    public void ARuleThatWouldRefuseTheMediaIsLeftOut()
    {
        var parsed = AdRules.Parse("""
            [{"trigger":{"url-filter":"ctier=A"},"action":{"type":"block"}},
             {"trigger":{"url-filter":"^https?://([a-z0-9-]+\\.)*doubleclick\\.net/"},"action":{"type":"block"}}]
            """);
        Assert.False(parsed.Refuses("https://rr5---sn-x.googlevideo.com/videoplayback?ctier=A"));
        Assert.False(parsed.Refuses("https://example.com/?ctier=A"));
        Assert.True(parsed.Refuses("https://ad.doubleclick.net/x"));
    }

    [Theory]
    [InlineData("https://i.ytimg.com/vi/x/hqdefault.jpg")]
    [InlineData("https://yt3.ggpht.com/a/photo=s88")]
    [InlineData("https://lh3.googleusercontent.com/cover=w544-h544")]
    [InlineData("https://fonts.gstatic.com/s/roboto/v18/x.woff2")]
    [InlineData("https://fonts.googleapis.com/css2?family=Roboto")]
    [InlineData("https://music.youtube.com/img/on_platform_logo_dark.svg")]
    public void TheHiddenPageGetsNoPicturesAndNoFonts(string url) => Assert.True(tabRules.Refuses(url));

    [Fact]
    public void TheSitesOwnFilesAreRefusedOnlyAsStyleSheets()
    {
        const string file = "https://music.youtube.com/s/_/ytmusic/_/ss/k=ytmusic.x/d=0";
        Assert.True(tabRules.Refuses(file, isStyleSheet: true));
        Assert.False(tabRules.Refuses(file));
        Assert.False(tabRules.Refuses("https://music.youtube.com/s/_/ytmusic/_/js/k=ytmusic.y/d=1"));
    }

    [Theory]
    [InlineData("https://music.youtube.com/")]
    [InlineData("https://music.youtube.com/watch?v=dQw4w9WgXcQ")]
    [InlineData("https://music.youtube.com/s/player/abc/player_ias.vflset/en_US/base.js")]
    [InlineData("https://music.youtube.com/youtubei/v1/player?prettyPrint=false")]
    [InlineData("https://music.youtube.com/youtubei/v1/next?prettyPrint=false")]
    public void ThePageItsPlayerAndTheMusicAreLetThrough(string url) => Assert.False(tabRules.Refuses(url));

    [Fact]
    public void ARuleForAnotherKindOfRequestIsLeftOut()
    {
        var parsed = AdRules.Parse("""[{"trigger":{"url-filter":"example","resource-type":["script"]},"action":{"type":"block"}}]""");
        Assert.False(parsed.Refuses("https://example.com/a.js"));
        Assert.False(parsed.Refuses("https://example.com/a.css", isStyleSheet: true));
    }

    [Theory]
    [InlineData("not json")]
    [InlineData("{}")]
    [InlineData("""[1, {"action":"block"}, {"trigger":{"url-filter":"("},"action":{"type":"block"}}]""")]
    public void UnreadableRulesRefuseNothing(string text) => Assert.False(AdRules.Parse(text).Refuses("https://example.com/"));
}
