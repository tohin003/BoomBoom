using BoomBoom.Logic;
using Xunit;

namespace BoomBoom.Logic.Tests;

/// <summary>
/// What the capture broker asks of the page, step by step, without the network. The expected lines are those of the iPhone's
/// CaptureDecisionTests, recorded from the shipped app; only the pump's place has three decimals, as on Android.
/// </summary>
public class CaptureDecisionTests
{
    [Fact]
    public void TheDecisionsAreTheShippedOnes() => CaptureRig.Run(rig =>
    {
        var (broker, tab) = (rig.Broker, rig.Tab);
        var log = new List<string>();
        void Step(string name) => log.AddRange([$"# {name}", .. rig.Asked()]);

        broker.Track("aaaaaaaaaaa", StreamBroker.Purpose.Playing);
        Step("play a");
        var a = tab.Token(1);
        tab.Player(a, "aaaaaaaaaaa", 30);
        tab.Buffer(a, 1);
        tab.Append(a, 1, [.. FakeStream.Header(), .. FakeStream.Fragment(0, 94)]);
        tab.Append(a, 1, FakeStream.Fragment(282, 1124));
        Step("audio 0-2 s and 6-30 s");
        broker.SetPlayhead(10, "aaaaaaaaaaa");
        Step("listener at 10 s");
        // The page's player started over: a second buffer for the same song.
        tab.Buffer(a, 2);
        broker.SetPlayhead(20, "aaaaaaaaaaa");
        Step("second buffer, listener at 20 s");
        tab.Append(a, 2, [.. FakeStream.Header(), .. FakeStream.Fragment(94, 188)]);
        broker.Track("bbbbbbbbbbb", StreamBroker.Purpose.Upcoming);
        Step("a whole, b next");
        var b = tab.Token(2);
        tab.Player(b, "bbbbbbbbbbb", 30);
        tab.Buffer(b, 3);
        tab.Append(b, 3, [.. FakeStream.Header(), .. FakeStream.Fragment(0, 94)]);
        broker.Track("bbbbbbbbbbb", StreamBroker.Purpose.Playing);
        Step("b plays");
        rig.Clock.Jump(9);
        broker.KeepLater([]);
        Step("9 s without audio");
        tab.Buffer(b, 4);
        tab.Append(b, 4, [.. FakeStream.Header(), .. FakeStream.Fragment(94, 106)]);
        rig.Clock.Jump(1);
        broker.KeepLater([]);
        Step("audio again");
        tab.End(b, 4);
        broker.ClearUpcoming();
        Step("end of b");
        Assert.Equal(Shipped, log);
    });

    [Fact]
    public void TheOtherPathsAreTheShippedOnes()
    {
        var log = new List<string>();
        void Follow(string videoId, string first, Action<CaptureRig, FakeCaptureTab, Action<string>> body, bool hasPlayer = true,
            TabPhase? phase = null) => CaptureRig.Run(rig =>
        {
            if (phase is not null) rig.Tab.Phase = phase;
            var song = rig.Broker.Track(videoId, StreamBroker.Purpose.Playing);
            void Step(string name)
            {
                log.AddRange([$"# {name}", .. rig.Asked()]);
                log.Add($"  {videoId[0]}: held {song.Track.HeldPackets}{(song.Failure is { } failure ? $", failed: {failure}" : "")}");
            }
            Step(first);
            body(rig, rig.Tab, Step);
        }, hasPlayer);
        void Fill(FakeCaptureTab tab, string videoId, int count = 94)
        {
            tab.Player(tab.Token(1), videoId, 30);
            tab.Buffer(tab.Token(1), 1);
            tab.Append(tab.Token(1), 1, [.. FakeStream.Header(), .. FakeStream.Fragment(0, count)]);
        }

        // A page without a player: the song's own page is opened, and the song claimed in it.
        Follow("aaaaaaaaaaa", "play a on a page without a player", (rig, tab, step) =>
        {
            rig.Clock.Jump(2);
            step("2 s on");
            tab.Turn(new TabPhase.SwitchingPage());
            tab.Post("""{"t":"hello","mediaSource":"managed"}""");
            step("the song's page is in");
            tab.Turn(new TabPhase.Loaded(true, rig.Clock.Now()));
            Fill(tab, "aaaaaaaaaaa", 1407);
            tab.End(tab.Token(1), 1);
            step("a arrives whole");
            // With nothing to fetch, a page that comes back without a player is warmed up on the last song.
            tab.Turn(new TabPhase.Loaded(false, rig.Clock.Now()));
            step("the page comes back without a player");
            rig.Clock.Jump(2);
            step("2 s on");
        }, hasPlayer: false);

        // The page's player never starts the song: its own page is opened once, then the song fails.
        Follow("bbbbbbbbbbb", "play b", (rig, tab, step) =>
        {
            rig.Clock.Jump(15);
            step("15 s without a buffer");
            rig.Clock.Jump(31);
            step("31 s more");
        });

        // A failed tab is loaded again once for the song; failing again, the song fails with the tab's message.
        Follow("ccccccccccc", "play c on a failed tab", (rig, tab, step) =>
        {
            tab.Turn(new TabPhase.Loading());
            step("the tab loads");
            tab.Turn(new TabPhase.Failed("still offline"));
            step("the tab fails again");
        }, phase: new TabPhase.Failed("offline"));

        // The tab reloads under a fetch: the song is asked for again once the page is back.
        Follow("ddddddddddd", "play d", (rig, tab, step) =>
        {
            Fill(tab, "ddddddddddd");
            step("2 s in");
            tab.Turn(new TabPhase.Loading());
            step("the tab reloads");
            tab.Turn(new TabPhase.Loaded(true, rig.Clock.Now()));
            step("the tab is back");
        });

        // A stream whose header never comes fails after half a minute.
        Follow("eeeeeeeeeee", "play e", (rig, tab, step) =>
        {
            tab.Player(tab.Token(1), "eeeeeeeeeee", 30);
            tab.Buffer(tab.Token(1), 1);
            tab.Append(tab.Token(1), 1, new byte[64]);
            step("bytes without a header");
            rig.Clock.Jump(31);
            step("31 s on");
        });

        // A stall: the player is asked again, then the song's page reopened, then the song given up.
        Follow("fffffffffff", "play f", (rig, tab, step) =>
        {
            Fill(tab, "fffffffffff");
            rig.Clock.Jump(0.3);
            step("2 s in");
            rig.Clock.Jump(9);
            step("9 s without audio");
            tab.Buffer(tab.Token(1), 2);
            rig.Clock.Jump(9);
            step("a new buffer, and 9 s without audio again");
            tab.Post("""{"t":"hello","mediaSource":"managed"}""");
            tab.Buffer(tab.Token(1), 3);
            step("the reopened page's buffer");
            rig.Clock.Jump(9);
            step("9 s without audio a third time");
            rig.Clock.Jump(17);
            step("17 s more");
        });

        // The page's player turns to another song by itself: the job's song is asked for again at once.
        Follow("ggggggggggg", "play g", (rig, tab, step) =>
        {
            Fill(tab, "ggggggggggg");
            step("2 s in");
            tab.Player(null, "zzzzzzzzzzz", 200);
            step("the page turns to z");
        });

        // A stream of another length than the song's (an advert) is ignored; the song's own stream is read.
        Follow("hhhhhhhhhhh", "play h", (rig, tab, step) =>
        {
            tab.Player(tab.Token(1), "hhhhhhhhhhh", 30);
            tab.Buffer(tab.Token(1), 1);
            tab.Append(tab.Token(1), 1, [.. FakeStream.Header(200), .. FakeStream.Fragment(0, 94)]);
            step("a 200 s stream");
            tab.Buffer(tab.Token(1), 2);
            tab.Append(tab.Token(1), 2, [.. FakeStream.Header(30), .. FakeStream.Fragment(0, 94)]);
            step("a 30 s stream");
        });

        // The page starts a buffer over: what was cut off is dropped, and reading picks up at the next fragment.
        Follow("iiiiiiiiiii", "play i", (rig, tab, step) =>
        {
            tab.Player(tab.Token(1), "iiiiiiiiiii", 30);
            tab.Buffer(tab.Token(1), 1);
            tab.Append(tab.Token(1), 1,
                [.. FakeStream.Header(), .. FakeStream.Fragment(0, 94), .. FakeStream.Fragment(94, 94).Take(50)]);
            step("2 s and a cut fragment");
            tab.Post($$"""{"t":"restart","token":"{{tab.Token(1)}}","id":1}""");
            tab.Append(tab.Token(1), 1, FakeStream.Fragment(188, 94));
            step("the buffer starts over");
        });

        Assert.Equal(ShippedPaths, log);
    }

    private static readonly string[] ShippedPaths =
    [
        "# play a on a page without a player",
        "held true",
        "  a: held 0",
        "# 2 s on",
        "open https://music.youtube.com/watch?v=aaaaaaaaaaa",
        "  a: held 0",
        "# the song's page is in",
        "adopt T1 aaaaaaaaaaa",
        "  a: held 0",
        "# a arrives whole",
        "  a: held 1407",
        "# the page comes back without a player",
        "held false",
        "cancel T1",
        "  a: held 1407",
        "# 2 s on",
        "open https://music.youtube.com/watch?v=aaaaaaaaaaa",
        "  a: held 1407",
        "# play b",
        "held true",
        "load T1 bbbbbbbbbbb",
        "  b: held 0",
        "# 15 s without a buffer",
        "open https://music.youtube.com/watch?v=bbbbbbbbbbb",
        "  b: held 0",
        "# 31 s more",
        "held false",
        "cancel T1",
        "  b: held 0, failed: Couldn't load this song. Check your connection.",
        "# play c on a failed tab",
        "held true",
        "reload",
        "  c: held 0",
        "# the tab loads",
        "  c: held 0",
        "# the tab fails again",
        "held false",
        "cancel T1",
        "  c: held 0, failed: still offline",
        "# play d",
        "held true",
        "load T1 ddddddddddd",
        "  d: held 0",
        "# 2 s in",
        "  d: held 94",
        "# the tab reloads",
        "  d: held 94",
        "# the tab is back",
        "load T1 ddddddddddd",
        "  d: held 94",
        "# play e",
        "held true",
        "load T1 eeeeeeeeeee",
        "  e: held 0",
        "# bytes without a header",
        "  e: held 0",
        "# 31 s on",
        "held false",
        "cancel T1",
        "  e: held 0, failed: Couldn't load this song. Check your connection.",
        "# play f",
        "held true",
        "load T1 fffffffffff",
        "  f: held 0",
        "# 2 s in",
        "  f: held 94",
        "# 9 s without audio",
        "load T1 fffffffffff",
        "  f: held 94",
        "# a new buffer, and 9 s without audio again",
        "open https://music.youtube.com/watch?v=fffffffffff",
        "  f: held 94",
        "# the reopened page's buffer",
        "adopt T1 fffffffffff",
        "  f: held 94",
        "# 9 s without audio a third time",
        "pump T1 1.605",
        "  f: held 94",
        "# 17 s more",
        "held false",
        "cancel T1",
        "  f: held 94, failed: This song stopped loading. Check your connection.",
        "# play g",
        "held true",
        "load T1 ggggggggggg",
        "  g: held 0",
        "# 2 s in",
        "  g: held 94",
        "# the page turns to z",
        "load T1 ggggggggggg",
        "  g: held 94",
        "# play h",
        "held true",
        "load T1 hhhhhhhhhhh",
        "  h: held 0",
        "# a 200 s stream",
        "  h: held 0",
        "# a 30 s stream",
        "  h: held 94",
        "# play i",
        "held true",
        "load T1 iiiiiiiiiii",
        "  i: held 0",
        "# 2 s and a cut fragment",
        "  i: held 94",
        "# the buffer starts over",
        "  i: held 188",
    ];

    private static readonly string[] Shipped =
    [
        "# play a", "held true", "load T1 aaaaaaaaaaa",
        "# audio 0-2 s and 6-30 s",
        "# listener at 10 s", "pump T1 1.605",
        // The second buffer starts the job's reading afresh: the same move of the page's playhead is not held back.
        "# second buffer, listener at 20 s", "pump T1 1.605",
        "# a whole, b next", "held true", "cancel T1", "load T2 bbbbbbbbbbb",
        "# b plays",
        "# 9 s without audio", "load T2 bbbbbbbbbbb",
        "# audio again", "pump T2 3.867",
        "# end of b", "held false", "cancel T2",
    ];
}
