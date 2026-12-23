using System.Net;
using BoomBoom.Logic;
using Xunit;

namespace BoomBoom.Logic.Tests;

public sealed class UpdateStoreTests
{
    private sealed class Feed : HttpMessageHandler
    {
        public string Body { get; set; } = Answer(2);
        public HttpStatusCode Status { get; set; } = HttpStatusCode.OK;
        public bool IsOffline { get; set; }
        public List<HttpRequestMessage> Requests { get; } = [];

        protected override Task<HttpResponseMessage> SendAsync(HttpRequestMessage request, CancellationToken cancel)
        {
            Requests.Add(request);
            if (IsOffline) throw new HttpRequestException("No network.");
            return Task.FromResult(new HttpResponseMessage(Status) { Content = new StringContent(Body) });
        }
    }

    private const string Download = "https://github.com/tohin003/BoomBoom/releases/download/windows-v1.0/BoomBoom-Setup.exe";
    private const string Page = "https://getboomboom.vercel.app/#windows";
    private static readonly string Sum = new('a', 64);

    private static string Answer(long build, string url = Download, string page = Page) =>
        $$$"""
        {"mac":{"build":99},"windows":{"version":"1.1","build":{{{build}}},"date":"2026-12-23","url":"{{{url}}}",
        "sha256":"{{{Sum}}}","size":123,"page":"{{{page}}}","notes":["line"]}}
        """;

    private readonly TestLoop loop = new();
    private readonly Feed feed = new();
    private readonly InMemoryKeyValueStore storage = new();

    private UpdateStore Store() => new(1, storage, feed, time: loop);

    [Fact]
    public void ANewerBuildIsFoundTenSecondsAfterTheStartAndAgainEverySixHours() => loop.Run(() =>
    {
        using var store = Store();
        store.Start();
        loop.Advance(9_999);
        Assert.Empty(feed.Requests);
        loop.Advance(1);
        var release = Assert.IsType<UpdateState.Available>(store.State.Value).Release;
        Assert.Equal(new Release("1.1", 2, "2026-12-23", Download, Sum, 123, Page, ["line"]), release);
        Assert.Equal(release, store.Prompt.Value);
        loop.Advance(TimeSpan.FromHours(6));
        Assert.Equal(2, feed.Requests.Count);
        var request = feed.Requests[0];
        Assert.Equal(HttpMethod.Get, request.Method);
        Assert.Equal("https://getboomboom.vercel.app/releases.json", request.RequestUri!.AbsoluteUri);
        Assert.Empty(request.Headers);
    });

    [Fact]
    public void LaterKeepsQuietForADayAboutThatBuildOnly() => loop.Run(() =>
    {
        using var store = Store();
        store.Start();
        loop.Advance(10_000);
        store.Later();
        Assert.Null(store.Prompt.Value);
        Assert.IsType<UpdateState.Available>(store.State.Value);
        using var restarted = Store();
        restarted.Start();
        loop.Advance(10_000);
        Assert.IsType<UpdateState.Available>(restarted.State.Value);
        Assert.Null(restarted.Prompt.Value);
        loop.Advance(TimeSpan.FromHours(23));
        Assert.Null(store.Prompt.Value);
        loop.Advance(TimeSpan.FromHours(2));
        Assert.Equal(2, store.Prompt.Value?.Build);
        store.Later();
        feed.Body = Answer(3);
        loop.Advance(TimeSpan.FromHours(6));
        Assert.Equal(3, store.Prompt.Value?.Build);
    });

    [Fact]
    public void ByHandItSaysUpToDateOrFailedAndByItselfNeither() => loop.Run(async () =>
    {
        using var store = Store();
        var states = new List<UpdateState>();
        store.State.Changed += states.Add;
        store.Start();
        feed.Body = Answer(1);
        loop.Advance(10_000);
        feed.IsOffline = true;
        loop.Advance(TimeSpan.FromHours(6));
        Assert.Empty(states);
        await store.CheckAsync();
        Assert.Equal(new UpdateState.Failed(), store.State.Value);
        feed.IsOffline = false;
        await store.CheckAsync();
        Assert.Equal(new UpdateState.UpToDate(), store.State.Value);
        Assert.Contains(new UpdateState.Checking(), states);
        Assert.Null(store.Prompt.Value);
    });

    public static TheoryData<string> Unusable => new()
    {
        "",
        "nonsense",
        "[]",
        """{"mac":{"build":9}}""",
        Answer(2).Replace("\"build\":2", "\"build\":\"2\""),
        Answer(2).Replace("\"build\":2", "\"build\":2.5"),
        Answer(2).Replace("\"version\":\"1.1\"", "\"version\":null"),
        Answer(2).Replace("\"notes\":[\"line\"]", "\"notes\":[1]"),
        Answer(2).Replace("\"size\":123", "\"size\":-1"),
        Answer(2).Replace(Sum, "abc"),
        Answer(2, url: "http://github.com/a.exe"),
        Answer(2, url: "https://example.com/a.exe"),
        Answer(2, url: "https://github.com.example.com/a.exe"),
        Answer(2, url: "https://github.com@example.com/a.exe"),
        Answer(2, page: "file:///C:/a.exe"),
        Answer(2) + new string(' ', 64 * 1024),
    };

    [Theory]
    [MemberData(nameof(Unusable))]
    public void AnAnswerThatIsNotAsExpectedIsNoUpdate(string body) => loop.Run(async () =>
    {
        feed.Body = body;
        using var store = Store();
        await store.CheckAsync();
        Assert.Equal(new UpdateState.Failed(), store.State.Value);
        Assert.Null(store.Prompt.Value);
    });

    [Theory]
    [InlineData(HttpStatusCode.NotFound)]
    [InlineData(HttpStatusCode.Found)]
    public void AnotherStatusIsNoUpdate(HttpStatusCode status) => loop.Run(async () =>
    {
        feed.Status = status;
        using var store = Store();
        await store.CheckAsync();
        Assert.Equal(new UpdateState.Failed(), store.State.Value);
        Assert.Single(feed.Requests);
    });
}
