using System.Text.Json.Nodes;
using BoomBoom.Core;
using Xunit;
using static BoomBoom.Logic.Tests.Top;
using Problem = BoomBoom.Logic.TopSharing.Problem;
using Status = BoomBoom.Logic.TopSharing.Status;

namespace BoomBoom.Logic.Tests;

/// <summary>Two or more devices, one made-up account. The cases and their names are those of TopSharingTests.kt and .swift.</summary>
public class TopSharingTests
{
    /// <summary>Two devices with a×5, b×3 and b×4, c×2, after each has looked twice.</summary>
    private static async Task<(Device Phone, Device Mac)> PairAsync(TopRig rig, bool isKept = false)
    {
        var (phone, mac) = (rig.Device(isKept: isKept), rig.Device(isKept: isKept));
        phone.Play("a", 5);
        phone.Play("b", 3);
        mac.Play("b", 4);
        mac.Play("c", 2);
        await rig.LooksAsync([phone, mac], 2);
        return (phone, mac);
    }

    private static void AssertShared(int devices, Device device) =>
        Assert.Equal(devices, Assert.IsType<Status.Shared>(device.Status).Devices);

    private static Listen[] Plain(TopRig rig, int count, Func<int, int> plays, string name = "s") =>
        [.. Enumerable.Range(0, count).Select(i => new Listen(Song($"{name}{i}"), plays(i), rig.Loop.Now))];

    // 1 and 2

    [Fact]
    public void A01_BothDevicesShowAndKeepTheSameList() => TopRig.Run(async rig =>
    {
        var (phone, mac) = await PairAsync(rig);
        foreach (var device in new[] { phone, mac })
        {
            Assert.Equal(["b 7", "a 5", "c 2"], device.List);
            Assert.Equal(["b", "a", "c"], device.Kept);
            Assert.True(device.Downloads.Items.Count == 3 && device.Downloads.Items.All(it => it.IsDownloaded));
            AssertShared(2, device);
        }
        Assert.Equal(["a", "b", "c"], rig.SortedTracks);
        // The titles of the other device's songs came along, without their place in the playlist.
        var song = phone.Store.Top[^1].Song;
        Assert.True(song is { Title: "Song c", SetVideoId: null });
    });

    [Fact]
    public void A01_TheListStaysOfflineSignedOutAndAfterARestart() => TopRig.Run(async rig =>
    {
        var (phone, _) = await PairAsync(rig, isKept: true);
        phone.Backend.SignOut();
        phone.Restart();
        Assert.Equal(["b 7", "a 5", "c 2"], phone.List);
        Assert.Equal(["b", "a", "c"], phone.Kept);
        Assert.Equal(new Status.SignedOut(), phone.Status);
        phone.Play("c", 9);
        Assert.Equal(["c 11", "b 7", "a 5"], phone.List);
    });

    [Fact]
    public void A01_ADeviceThatPlayedNothingKeepsTheOthersListAfterARestart() => TopRig.Run(async rig =>
    {
        var (phone, mac) = (rig.Device(), rig.Device(isKept: true));
        phone.Play("a", 5);
        await rig.LooksAsync([phone, mac]);
        Assert.Equal(["a 5"], mac.List);
        Assert.Equal(["a"], mac.Kept);
        mac.Restart();
        // Its kept songs are the phone's, not lost counts of its own.
        Assert.Empty(mac.Store.Listens);
        Assert.Equal(["a 5"], mac.List);
        Assert.Equal(["a"], mac.Kept);
        await rig.LooksAsync([mac, phone]);
        Assert.Equal(["a 5"], phone.List);
    });

    [Fact]
    public void A02_LookingAgainWithoutAPlayWritesNothing() => TopRig.Run(async rig =>
    {
        var (phone, mac) = await PairAsync(rig);
        rig.Service.Writes.Clear();
        for (var i = 0; i < 5; i++)
        {
            await rig.LooksAsync([phone, mac]);
            rig.Pass(3600);
        }
        Assert.Empty(rig.Service.Writes);
    });

    // 3

    [Fact]
    public void A03_BothWriteAtTheSameTime() => TopRig.Run(async rig =>
    {
        var (phone, mac) = await PairAsync(rig);
        phone.Play("p", 3);
        mac.Play("m", 4);
        // The Mac reads and writes in full between the phone's read and its write.
        rig.Service.BeforeWrite = ("text", () => mac.LookAsync());
        await phone.LookAsync();
        Assert.Null(rig.Service.BeforeWrite);
        foreach (var device in new[] { phone, mac }) Assert.Superset(new HashSet<string> { "a", "b", "c" }, device.Kept.ToHashSet());
        Assert.Contains("p", phone.Kept);
        Assert.Contains("m", mac.Kept);
        await rig.LooksAsync([mac, phone], 2);
        Assert.Equal(["b 7", "a 5", "m 4", "p 3", "c 2"], phone.List);
        Assert.Equal(phone.List, mac.List);
        Assert.Equal(2, rig.Records.Count);
        Assert.Equal(["a", "b", "c", "m", "p"], rig.SortedTracks);
        Assert.True(phone.Shared.PausedUntil is null && mac.Shared.PausedUntil is null);
    });

    [Fact]
    public void A03_TwoDevicesThatEachMadeAPlaylistFindOneList() => TopRig.Run(async rig =>
    {
        var (phone, mac) = (rig.Device(), rig.Device());
        phone.Play("a", 5);
        mac.Play("b", 4);
        rig.Service.BeforeWrite = ("create", () => mac.LookAsync());
        await phone.LookAsync();
        Assert.Equal(2, rig.Service.Playlists().Count);
        await rig.LooksAsync([phone, mac], 3);
        Assert.Equal(["a 5", "b 4"], phone.List);
        Assert.Equal(phone.List, mac.List);
        Assert.Equal(2, rig.Service.Playlists().Count);
        rig.Service.Writes.Clear();
        await rig.LooksAsync([phone, mac]);
        Assert.Empty(rig.Service.Writes);
    });

    // 4

    public enum Damage { Cut, ChangedCharacter, Emptied, Spaces, Deleted }

    [Theory, InlineData(Damage.Cut), InlineData(Damage.ChangedCharacter), InlineData(Damage.Emptied), InlineData(Damage.Spaces),
     InlineData(Damage.Deleted)]
    public void A04_DamageInTheAccountCostsNothing(Damage damage) => TopRig.Run(async rig =>
    {
        var (phone, mac) = await PairAsync(rig);
        var before = (Phone: phone.Now, Mac: mac.Now);
        var id = rig.Service.Ours()!.Value.Id;
        rig.Change(it => damage switch
        {
            Damage.Cut => it with { Description = it.Description[..^20] },
            Damage.ChangedCharacter => it with { Description = it.Description.Replace(Vid("b"), Vid("x")) },
            Damage.Emptied => it with { Description = "" },
            Damage.Spaces => it with { Description = it.Description.Replace("\n", "   ") },
            _ => it,
        });
        if (damage == Damage.Deleted) rig.Service.Accounts["google-1"].Remove(id);
        rig.Service.Writes.Clear();
        for (var i = 0; i < 4; i++)
        {
            await phone.LookAsync();
            Assert.Equal(before.Phone, phone.Now);
            await mac.LookAsync();
            Assert.Equal(before.Mac, mac.Now);
        }
        if (damage == Damage.Spaces) Assert.Empty(rig.Service.Writes);
        // The account holds both records again, in one playlist of ours.
        Assert.Equal(2, rig.Records.Count);
        Assert.Equal(["a", "b", "c"], rig.SortedTracks);
        Assert.Single(rig.Service.Playlists().Values, it => SharedTopText.IsOurs(it.Description));
        // Without its marker the first one is not ours to write to any more.
        if (damage == Damage.Emptied) Assert.DoesNotContain(rig.Service.Writes, it => it.EndsWith(id));
        rig.Service.Writes.Clear();
        await rig.LooksAsync([phone, mac]);
        Assert.Empty(rig.Service.Writes);
    });

    // 5

    [Theory, InlineData(true), InlineData(false)]
    public void A05_TheOwnersOwnPlaylistIsNeverWritten(bool isListed) => TopRig.Run(async rig =>
    {
        var service = rig.Service;
        service.Accounts["google-1"] = new() { ["PLa"] = new("My Top 100", "Mine", Tracks: [service.Track(Vid("z"))]) };
        service.ListsNewPlaylists = isListed;
        var phone = rig.Device();
        phone.Play("a", 2);
        await phone.LookAsync(5);
        Assert.Equal(2, service.Playlists().Count);
        var own = service.Playlists()["PLa"];
        Assert.Equal("Mine", own.Description);
        Assert.Equal([Vid("z")], own.Tracks.Select(it => it.VideoId));
        Assert.DoesNotContain(service.Writes, it => it.EndsWith("PLa"));
        Assert.Single(service.Writes, it => it.Contains("create"));
        Assert.Equal(service.Playlists().Keys.Except(["PLa"]), phone.Store.State.Value.SharedPlaylists);
        Assert.Equal(["a 2"], phone.List);
    });

    [Fact]
    public void A05_APlaylistThatNeverShowsItsMarkerIsNotMadeAgain() => TopRig.Run(async rig =>
    {
        rig.Service.KeepsText = _ => "";
        var phone = rig.Device();
        phone.Play("a", 2);
        for (var i = 0; i < 10; i++)
        {
            await phone.LookAsync();
            rig.Pass(4 * 3600);
        }
        Assert.Single(rig.Service.Playlists());
        Assert.Equal(new Status.Failed(Problem.NotKept), phone.Status);
        Assert.Equal(["a 2"], phone.List);
    });

    // 6

    public static TheoryData<string> Errors => ["down", "signed out", "unauthorized"];

    /// <summary>Every request of a look fails once, in each way; the look after it succeeds.</summary>
    [Theory, MemberData(nameof(Errors))]
    public void A06_AFailureAtAnyRequestChangesNothingHere(string kind) => TopRig.Run(async rig =>
    {
        Exception error = kind switch
        {
            "down" => new MusicApiException.Network("down"),
            "signed out" => new MusicApiException.SignedOut(),
            _ => new MusicApiException.Unauthorized(),
        };
        var number = 0;
        for (; number < 40; number++)
        {
            var service = rig.Service = new MadeUpService(rig.Loop);
            var (phone, mac) = (rig.Device(), rig.Device());
            phone.Play("a", 5);
            await phone.LookAsync();
            phone.Play("b", 6);
            phone.Play("a2");
            phone.Store.KeepOut(Vid("a"));
            await rig.LooksAsync([mac, phone]);
            mac.Play("c", 2);
            // There is news to read and to write; "a" is on its way out.
            // A second copy of a listed song makes the look end with a removal.
            rig.Change(it => it with { Tracks = [.. it.Tracks, service.Track(Vid("b"))] });
            var before = mac.Now;
            Assert.Equal(["a 5", "c 2"], before.List);
            service.Requests = 0;
            service.Failing = (number, error);
            await mac.LookAsync();
            var didFail = service.Requests > number;
            if (didFail && number <= 3)
            {
                Assert.Equal(before, mac.Now);
                Assert.Equal(new Status.Failed(Problem.Unreachable), mac.Status);
            }
            else
            {
                // The text is written: the lists are exchanged, whatever happens to the songs.
                Assert.Equal(["b 6", "c 2", "a2 1"], mac.List);
                AssertShared(2, mac);
            }
            service.Failing = null;
            await mac.LookAsync(2);
            await phone.LookAsync(2);
            await mac.LookAsync();
            Assert.Equal(["b 6", "c 2", "a2 1"], mac.List);
            Assert.Equal(mac.List, phone.List);
            Assert.Equal(mac.Kept, phone.Kept);
            Assert.Single(service.Playlists());
            Assert.Equal(["a2", "b", "c"], rig.SortedTracks);
            AssertShared(2, mac);
            if (!didFail) break;
        }
        // Two library pages, the playlist, the text, adding, removing.
        Assert.Equal(6, number);
    });

    [Theory, InlineData(0), InlineData(1), InlineData(2)]
    public void A06_AFailureWhileTheFirstPlaylistIsMade(int number) => TopRig.Run(async rig =>
    {
        var phone = rig.Device();
        phone.Play("a", 5);
        var before = phone.Now;
        rig.Service.Failing = (number, new MusicApiException.Network("down"));
        await phone.LookAsync();
        Assert.Equal(before, phone.Now);
        rig.Service.Failing = null;
        await phone.LookAsync(2);
        Assert.Single(rig.Service.Playlists());
        Assert.Equal(["a"], rig.Tracks);
        Assert.Equal(2, rig.Service.Writes.Count);
    });

    [Fact]
    public void A06_SignedOutOrSwitchedOffNothingIsAsked() => TopRig.Run(async rig =>
    {
        var service = rig.Service;
        var phone = rig.Device(null);
        phone.Sharing.Start();
        phone.Play("a", 2);
        await phone.LookAsync();
        rig.Pass(3600);
        Assert.Equal(0, service.Requests);
        Assert.Equal(["a 2"], phone.List);
        Assert.Equal(new Status.SignedOut(), phone.Status);
        var (one, two) = await PairAsync(rig, isKept: true);
        one.Store.SharesTop = false;
        Assert.Equal(["a 5", "b 3"], one.List);
        Assert.Equal(["a", "b"], one.Kept);
        service.Requests = 0;
        await one.LookAsync();
        one.Sharing.Start();
        one.Sharing.LookSoon();
        rig.Pass(3600);
        Assert.Equal(0, service.Requests);
        Assert.Equal(new Status.Off(), one.Status);
        one.Restart();
        Assert.False(one.Store.SharesTop);
        Assert.Equal(["a 5", "b 3"], one.List);
        one.Store.SharesTop = true;
        Assert.Equal(two.List, one.List);
        Assert.Equal(two.Kept, one.Kept);

        // Not even whose account it is.
        service.UnknownAccounts = ["google-3"];
        var unnamed = rig.Device("google-3");
        unnamed.Store.SharesTop = false;
        service.UnknownAccounts = [];
        await unnamed.LookAsync();
        Assert.Null(unnamed.Session.Account);
        unnamed.Store.SharesTop = true;
        await unnamed.LookAsync();
        Assert.Equal("google-3", unnamed.Session.Account?.Name);
    });

    // 7

    [Fact]
    public void A07_ASongTakenOutOnOneDeviceIsGoneOnBoth() => TopRig.Run(async rig =>
    {
        var (phone, mac) = await PairAsync(rig);
        phone.Store.KeepOut(Vid("b"));
        Assert.Equal(["a 5", "c 2"], phone.List);
        Assert.Equal(["a", "c"], phone.Kept);
        await rig.LooksAsync([phone, mac]);
        Assert.Equal(["a 5", "c 2"], mac.List);
        Assert.Equal(["a", "c"], mac.Kept);
        Assert.DoesNotContain("b", mac.OnPhone);
        Assert.Equal(["a", "c"], rig.SortedTracks);
        // Taken off a device that never played it, in the way the Downloads page does it.
        mac.Store.RemoveDownloads([Vid("a")]);
        await rig.LooksAsync([mac, phone]);
        Assert.Equal(["c 2"], phone.List);
        Assert.Equal(["c"], phone.Kept);
        Assert.Equal(phone.List, mac.List);
    });

    [Fact]
    public void A07_ASongDownloadedByItselfStaysOnThisDevice() => TopRig.Run(async rig =>
    {
        var (phone, mac) = await PairAsync(rig);
        mac.Downloads.Download(Song("b"));
        phone.Store.KeepOut(Vid("b"));
        await rig.LooksAsync([phone, mac], 2);
        Assert.Equal(["a 5", "c 2"], phone.List);
        Assert.Contains("b 4", mac.List);
        Assert.Contains("b", mac.Kept);
        Assert.Contains("b", mac.OnPhone);
        // What this device lets in is its own affair: the account has the list of all.
        Assert.Equal(["a", "c"], rig.SortedTracks);
    });

    [Fact]
    public void A07_ASecondDeviceNeverShortensTheList() => TopRig.Run(async rig =>
    {
        foreach (var marks in new[] { 0, 10, 20, 40 })
        foreach (var spread in new[] { 30, 60, 100 })
        {
            rig.Service.Accounts.Clear();
            var (phone, mac) = (rig.Device(), rig.Device());
            phone.Restart(Plain(rig, 150, i => Math.Max(1, spread - i * spread / 100)), Enumerable.Range(0, marks).Select(i => Vid($"o{i}")));
            mac.Play("m");
            await rig.LooksAsync([phone, mac], 2);
            Assert.True(phone.Kept.Length == 100, $"{marks} marks, {spread} counts: {phone.Kept.Length}");
        }
    });

    [Fact]
    public void A07_MoreSongsTakenOutThanARecordHoldsStayOut() => TopRig.Run(async rig =>
    {
        var (phone, mac) = (rig.Device(), rig.Device());
        mac.Restart(Plain(rig, 60, i => 70 - i));
        await rig.LooksAsync([mac, phone], 2);
        Assert.Equal(60, phone.Kept.Length);
        string[] gone = [.. Enumerable.Range(0, 45).Select(i => $"s{i}")];
        foreach (var name in gone) phone.Store.RemoveDownloads([Vid(name)]);
        await rig.LooksAsync([phone, mac], 2);
        Assert.Empty(phone.Kept.Intersect(gone));
    });

    [Fact]
    public void A07_TheFirstLookThatSeesTheSongWritesTheMark() => TopRig.Run(async rig =>
    {
        var (phone, mac) = (rig.Device(), rig.Device());
        // The phone knows the account already, so what it remembers of the others is behind.
        phone.Play("a");
        await phone.LookAsync();
        mac.Play("b", 4);
        await mac.LookAsync();
        phone.Store.KeepOut(Vid("b"));
        await phone.LookAsync();
        Assert.Equal([Vid("b")], rig.Records.SelectMany(it => it.Out));
    });

    [Fact]
    public void A07_ASongNobodyElseHasIsNotNamed() => TopRig.Run(async rig =>
    {
        var (phone, mac) = await PairAsync(rig);
        phone.Store.KeepOut(Vid("z"));
        await rig.LooksAsync([phone, mac]);
        Assert.DoesNotContain(Vid("z"), rig.Text);
    });

    // 8

    /// <summary>The version before is here the first builds' file, which knew nothing of the sharing.</summary>
    [Fact]
    public void A08_AFileOfTheVersionBeforeAndOneOfThisAreRead() => TopRig.Run(async rig =>
    {
        var (phone, mac) = await PairAsync(rig, isKept: true);
        phone.Store.KeepOut(Vid("z"));
        var listens = phone.Store.Listens;
        var (before, shared) = (phone.Now, phone.Shared);
        phone.Restart();
        Assert.Equal(before, phone.Now);
        Assert.Equal(shared, phone.Shared);
        phone.Restart(listens, [Vid("y")]);
        Assert.Equal(listens, phone.Store.Listens);
        Assert.Equal([Vid("y")], phone.Store.KeptOut);
        Assert.Equal(["a 5", "b 3"], phone.List);
        Assert.Equal(8, phone.Shared.Device.Length);
        Assert.False(File.Exists(phone.FilePath + ".damaged"));
        await mac.LookAsync();
    });

    [Theory]
    [InlineData("""{"device":5}"""), InlineData("5"), InlineData("null"), InlineData("""{"device":""}""")]
    [InlineData("""{"device":"abcDEF12","others":[null]}"""), InlineData("""{"device":"abcDEF12","songs":{"a":null}}""")]
    [InlineData("""{"device":"abcDEF12","problem":"SomethingLater"}""")]
    public void A08_ADamagedSharedPartNeverCostsTheCounts(string damaged) => TopRig.Run(async rig =>
    {
        var (phone, _) = await PairAsync(rig, isKept: true);
        var before = phone.Store.Listens;
        var file = JsonNode.Parse(File.ReadAllText(phone.FilePath))!;
        Assert.NotNull(file["part"]!["shared"]);
        file["part"]!["shared"] = JsonNode.Parse(damaged);
        File.WriteAllText(phone.FilePath, file.ToJsonString());
        phone.Restart();
        Assert.NotEmpty(before);
        Assert.Equal(before, phone.Store.Listens);
        Assert.Equal(8, phone.Shared.Device.Length);
        Assert.False(File.Exists(phone.FilePath + ".damaged"));
    });

    // 9

    [Fact]
    public void A09_TheLargestListsFitAndAFourthDeviceSettles() => TopRig.Run(async rig =>
    {
        Device[] devices = [rig.Device(), rig.Device(), rig.Device(), rig.Device()];
        // Every song with its own number of plays is the longest text there is.
        void Fill(int index) => devices[index].Restart(Plain(rig, 400, i => Math.Max(1, 100 - i), $"d{index}s"),
            Enumerable.Range(300, 45).Select(i => Vid($"d{index}s{i}")));
        for (var i = 0; i < 3; i++) Fill(i);
        var three = devices[..3];
        void AssertOneList() => Assert.All(three, it => Assert.Equal(three[0].List, it.List));
        await rig.LooksAsync(three, 3);
        Assert.Equal(3, rig.Records.Count);
        Assert.True(rig.Text.Length <= 4900);
        Assert.Equal(100, devices[0].List.Length);
        AssertOneList();
        Assert.True(rig.Tracks.Length == 100 && rig.Tracks.Distinct().Count() == 100);

        Fill(3);
        await devices[3].LookAsync();
        Assert.True(rig.Text.Length <= 4900);
        await rig.LooksAsync(three, 3);
        rig.Service.Writes.Clear();
        await rig.LooksAsync(three, 4);
        Assert.Empty(rig.Service.Writes);
        AssertOneList();
    });

    // 10

    [Theory, MemberData(nameof(EightRequests))]
    public void A10_TheAccountChangesInTheMiddleOfALook(int number) => TopRig.Run(async rig =>
    {
        var service = rig.Service;
        var (phone, mac) = (rig.Device(), rig.Device());
        mac.Play("m", 3);
        await rig.LooksAsync([mac, phone]);
        phone.Play("a", 5);
        // The listener switches while this request is on its way.
        service.Requests = 0;
        service.OnRequest = asked =>
        {
            if (asked == number && phone.Backend.ActiveAccount == "google-1") phone.Backend.SignIn("google-2", "p1");
            return Task.CompletedTask;
        };
        await phone.LookAsync();
        service.OnRequest = null;
        Assert.Empty(service.Playlists("google-2"));
        Assert.DoesNotContain(service.Writes, it => it.StartsWith("google-2"));
        if (phone.Backend.ActiveAccount == "google-1") return;
        // Back in the first account, it goes on.
        phone.Backend.SwitchProfile("default");
        await phone.LookAsync();
        Assert.Equal(["a 5", "m 3"], phone.List);
    });

    public static TheoryData<int> EightRequests => [.. Enumerable.Range(0, 8)];

    /// <summary>
    /// Not in the Kotlin, which has this fault: the listener switches after the look's last check and before the cookies are
    /// read, at each request of a look that makes the first playlist or writes into one.
    /// </summary>
    [Theory, MemberData(nameof(EightRequests))]
    public void A10_TheAccountChangesJustBeforeARequestIsSent(int number) => TopRig.Run(async rig =>
    {
        var service = rig.Service;
        foreach (var hasPlaylist in new[] { false, true })
        {
            service.Accounts.Clear();
            service.Writes.Clear();
            var phone = rig.Device();
            phone.Play("a", 5);
            if (hasPlaylist) await phone.LookAsync();
            phone.Play("b");
            service.Requests = 0;
            service.OnSending = asked =>
            {
                if (asked == number && phone.Backend.ActiveAccount == "google-1") phone.Backend.SignIn("google-2", "p1");
            };
            await phone.LookAsync();
            service.OnSending = null;
            var hasSwitched = phone.Backend.ActiveAccount == "google-2";
            // Two library pages, then the playlist made and filled; with one there it is read and written before that.
            Assert.Equal(number < (hasPlaylist ? 5 : 4), hasSwitched);
            Assert.DoesNotContain(service.Writes, it => it.StartsWith("google-2"));
            Assert.Empty(service.Playlists("google-2"));
            if (!hasSwitched) continue;
            await phone.UseAsync("default");
            await phone.LookAsync();
            Assert.Equal(["a 5", "b 1"], phone.List);
            Assert.Equal(["a", "b"], rig.SortedTracks);
            Assert.Single(service.Playlists());
        }
    });

    [Fact]
    public void A10_ACopiedLibraryBecomesADeviceOfItsOwn() => TopRig.Run(async rig =>
    {
        var phone = rig.Device(isKept: true);
        phone.Play("a", 2);
        await phone.LookAsync();
        var copy = rig.Device(copyOf: phone);
        Assert.Equal(phone.Shared.Device, copy.Shared.Device);
        phone.Play("a");
        await rig.LooksAsync([phone, copy]);
        Assert.NotEqual(phone.Shared.Device, copy.Shared.Device);
        await phone.LookAsync();
        Assert.Equal(["a 5"], phone.List);
        Assert.Equal(phone.List, copy.List);
    });

    // 11

    [Fact]
    public void A11_ARefusedSongIsLeftAndTheOthersAreAdded() => TopRig.Run(async rig =>
    {
        rig.Service.RefusedSongs = [Vid("s7")];
        var phone = rig.Device();
        for (var i = 0; i < 30; i++) phone.Play($"s{i}");
        await phone.LookAsync();
        Assert.Equal(29, rig.Tracks.Length);
        Assert.DoesNotContain("s7", rig.Tracks);
        rig.Service.Writes.Clear();
        rig.Service.Requests = 0;
        await phone.LookAsync();
        // The library's two pages and the playlist: no song is sent again.
        Assert.Empty(rig.Service.Writes);
        Assert.Equal(3, rig.Service.Requests);
    });

    [Fact]
    public void A11_NeverMoreThanAHundredNorOneTwice() => TopRig.Run(async rig =>
    {
        var (phone, mac) = (rig.Device(), rig.Device());
        phone.Restart(Plain(rig, 130, _ => 1, "p"));
        mac.Restart(Plain(rig, 130, _ => 1, "m"));
        for (var round = 0; round < 10; round++)
        {
            phone.Play($"p{round * 9}", round + 1);
            mac.Play($"m{round * 7}", round + 2);
            await rig.LooksAsync([round % 2 == 0 ? phone : mac]);
        }
        Assert.True(rig.Tracks.Length == 100 && rig.Tracks.Distinct().Count() == 100);
        await rig.LooksAsync([phone, mac, phone]);
        Assert.Equal(phone.List, mac.List);
        Assert.Equal(phone.Names.Order(StringComparer.Ordinal), rig.SortedTracks);
    });

    [Fact]
    public void A11_ASongThatStandsTwiceIsTakenOutOnce() => TopRig.Run(async rig =>
    {
        var (phone, _) = await PairAsync(rig);
        rig.Change(it => it with { Tracks = [.. it.Tracks, rig.Service.Track(Vid("a"))] });
        await phone.LookAsync();
        Assert.Equal(["a", "b", "c"], rig.SortedTracks);
    });

    // 12

    [Fact]
    public void A12_ThePlaylistIsPrivate() => TopRig.Run(async rig =>
    {
        await PairAsync(rig);
        var playlist = Assert.Single(rig.Service.Playlists().Values);
        Assert.Equal(("My Top 100", PlaylistPrivacy.Private), (playlist.Title, playlist.Privacy));
    });

    [Fact]
    public void A12_ATextThatComesBackChangedCausesNoLoop() => TopRig.Run(async rig =>
    {
        rig.Service.KeepsText = it => it.Replace(" ", "  ").Trim() + "\n ";
        var (phone, mac) = await PairAsync(rig);
        Assert.Equal(["b 7", "a 5", "c 2"], phone.List);
        Assert.Equal(phone.List, mac.List);
        rig.Service.Writes.Clear();
        await rig.LooksAsync([phone, mac], 3);
        Assert.Empty(rig.Service.Writes);
    });

    [Fact]
    public void A12_ATextThatIsCutStopsTheWriting() => TopRig.Run(async rig =>
    {
        rig.Service.KeepsText = it => it[..^5];
        var phone = rig.Device();
        phone.Play("a", 2);
        await phone.LookAsync(6);
        // Made, written once more, then nothing for six hours.
        Assert.Equal(2, rig.Service.Writes.Count(it => !it.Contains("add")));
        Assert.Equal(new Status.Failed(Problem.NotKept), phone.Status);
        Assert.Equal(["a 2"], phone.List);
        rig.Service.KeepsText = it => it;
        rig.Pass(6 * 3600 + 60);
        await phone.LookAsync(2);
        AssertShared(1, phone);
    });

    // 13

    [Fact]
    public void A13_ARenamedPlaylistDoesNotSplitTheDevices() => TopRig.Run(async rig =>
    {
        var (phone, mac) = (rig.Device(), rig.Device());
        phone.Play("a", 5);
        await phone.LookAsync(2);
        rig.Change(it => it with { Title = "Favourites" });
        mac.Play("b", 2);
        await rig.LooksAsync([mac, phone], 5);
        Assert.Equal(["a 5", "b 2"], phone.List);
        Assert.Equal(phone.List, mac.List);
    });

    [Fact]
    public void A13_APlaylistThatCannotBeOpenedDoesNotStopTheSharing() => TopRig.Run(async rig =>
    {
        rig.Service.Accounts["google-1"] = new() { ["PLa"] = new("My Top 100", "") };
        rig.Service.RefusedPlaylists = ["PLa"];
        var phone = rig.Device();
        phone.Play("a");
        await phone.LookAsync(5);
        Assert.Equal(["a"], rig.Tracks);
        AssertShared(1, phone);
    });

    // 14, what the real service does

    [Fact]
    public void A14_OfficialVideosDoNotHoldTheListsUp() => TopRig.Run(async rig =>
    {
        var (phone, mac) = (rig.Device(), rig.Device());
        rig.Service.OtherIds = Enumerable.Range(0, 11).ToDictionary(i => Vid($"v{i}"), i => Vid($"w{i}"));
        string[] videos = [.. Enumerable.Range(0, 14).Select(i => $"v{i}")];
        foreach (var name in videos) mac.Play(name, 9);
        for (var i = 0; i < 68; i++) mac.Play($"s{i}", 3);
        for (var i = 0; i < 120; i++) phone.Play($"p{i}", 2);
        foreach (var name in new[] { "s0", "s1", "v0", "v12" }) phone.Play(name);
        await rig.LooksAsync([mac, phone, mac]);
        Assert.Equal(100, mac.List.Length);
        Assert.Equal(phone.List, mac.List);
        AssertShared(2, phone);
        AssertShared(2, mac);
        await rig.LooksAsync([phone, mac], 8);
        rig.Service.Writes.Clear();
        await rig.LooksAsync([phone, mac]);
        Assert.Empty(rig.Service.Writes);
        Assert.Equal(rig.Tracks.Length, rig.Tracks.Distinct().Count());
        Assert.Empty(videos.Except(mac.Names));
        for (var i = 0; i < 11; i++) Assert.Contains($"w{i}", rig.Tracks);
    });

    [Fact]
    public void A14_ALookThatBreaksOffInTheSongsHasExchangedTheLists() => TopRig.Run(async rig =>
    {
        var broken = 0;
        for (var number = 0; number < 10; number++)
        {
            var service = rig.Service = new MadeUpService(rig.Loop);
            var (phone, mac) = (rig.Device(), rig.Device());
            mac.Play("c", 2);
            await mac.LookAsync();
            rig.Change(it => it with { Tracks = [.. it.Tracks, service.Track(Vid("c"))] });
            phone.Play("a", 5);
            phone.Play("b", 3);
            service.Requests = 0;
            service.Writes.Clear();
            service.Failing = (number, new MusicApiException.Network("down"));
            await phone.LookAsync();
            if (service.Requests <= number || !service.Writes.Any(it => it.Contains(" text "))) continue;
            broken++;
            AssertShared(2, phone);
            service.Failing = null;
            await mac.LookAsync();
            Assert.Equal(["a 5", "b 3", "c 2"], mac.List);
            await phone.LookAsync(2);
            await mac.LookAsync();
            Assert.Equal(["a", "b", "c"], rig.SortedTracks);
        }
        // Adding and removing.
        Assert.Equal(2, broken);
    });

    [Fact]
    public void A14_ATrackNoDeviceKnowsStays() => TopRig.Run(async rig =>
    {
        var (phone, mac) = await PairAsync(rig);
        rig.Change(it => it with { Tracks = [.. it.Tracks, rig.Service.Track(Vid("hand"))] });
        phone.Store.KeepOut(Vid("b"));
        await rig.LooksAsync([phone, mac], 3);
        Assert.Equal(["a", "c", "hand"], rig.SortedTracks);
    });

    // The rest of the shape

    [Fact]
    public void ASongThePlaylistDoesNotHaveIsAskedFor() => TopRig.Run(async rig =>
    {
        rig.Service.RefusedSongs = [Vid("a"), Vid("x")];
        rig.Service.UnknownSongs = [Vid("x")];
        var (phone, mac) = (rig.Device(), rig.Device());
        phone.Play("x", 9);
        phone.Play("a", 5);
        phone.Play("b", 3);
        await rig.LooksAsync([phone, mac]);
        Assert.Equal(["b"], rig.Tracks);
        Assert.Equal(["a 5", "b 3"], mac.List);
        Assert.Equal(["a", "b"], mac.Kept);
    });

    [Fact]
    public void ATextOfALaterVersionStaysAsItIs() => TopRig.Run(async rig =>
    {
        var (phone, _) = await PairAsync(rig);
        rig.Change(it => it with { Description = it.Description.Replace("BoomBoomTop100 1", "BoomBoomTop100 2") });
        var before = phone.Kept;
        rig.Service.Writes.Clear();
        phone.Play("a");
        await phone.LookAsync();
        Assert.Empty(rig.Service.Writes);
        Assert.Equal(new Status.Failed(Problem.NewerApp), phone.Status);
        Assert.Equal(before, phone.Kept);
    });

    [Fact]
    public void ThePlaylistIndexLeavesTheSharedListOut() => TopRig.Run(async rig =>
    {
        var (phone, _) = await PairAsync(rig);
        rig.Service.Accounts["google-1"]["PLmine"] = new("Mine", "", Tracks: [rig.Service.Track(Vid("c"))]);
        var index = new PlaylistIndex(new DeviceApi(rig.Service, phone.Backend));
        await index.RefreshAsync();
        Assert.False(index.IsSaved(Vid("a")));
        Assert.Equal(["PLmine"], index.PlaylistsHolding(Vid("c")));
    });

    [Fact]
    public void ItIsTimeAfterAPlayAFailureOrHalfAnHour() => TopRig.Run(async rig =>
    {
        var phone = rig.Device();
        Assert.True(phone.Sharing.IsDue);
        phone.Play("a");
        await phone.LookAsync();
        Assert.False(phone.Sharing.IsDue);
        phone.Play("a");
        Assert.True(phone.Sharing.IsDue);
        await phone.LookAsync();
        rig.Pass(30 * 60);
        Assert.True(phone.Sharing.IsDue);
        rig.Service.Failing = (rig.Service.Requests, new MusicApiException.Network("down"));
        await phone.LookAsync();
        Assert.True(phone.Sharing.IsDue);
    });

    /// <summary>The app's own part: once started, no page has to ask for a look.</summary>
    [Fact]
    public void OnceStartedItLooksByItself() => TopRig.Run(async rig =>
    {
        var phone = rig.Device(null);
        phone.Sharing.Start();
        phone.Play("a", 2);
        phone.Backend.SignIn("google-1", "default");
        rig.Loop.RunPending();
        Assert.Equal(["a"], rig.Tracks);
        // Nothing more is asked until the clock turns, and then only when there is a reason.
        var asked = rig.Service.Requests;
        phone.Sharing.LookSoon();
        rig.Pass(9 * 60);
        Assert.Equal(asked, rig.Service.Requests);
        phone.Play("b");
        rig.Pass(2 * 60);
        Assert.Equal(["a", "b"], rig.SortedTracks);
        // Another account without a list and without a history: one look, and no more of them.
        phone.Backend.SignIn("google-2", "p1");
        rig.Loop.RunPending();
        var other = rig.Service.Requests;
        rig.Pass(60);
        Assert.Equal(other, rig.Service.Requests);
        Assert.Empty(rig.Service.Playlists("google-2"));
        // The window is shown again, more than two minutes later.
        rig.Pass(2 * 60);
        phone.Sharing.LookSoon();
        rig.Loop.RunPending();
        Assert.Equal(other + 2, rig.Service.Requests);
        // Closed, it asks for nothing any more.
        phone.Sharing.Dispose();
        var last = rig.Service.Requests;
        phone.Play("c");
        phone.Backend.SwitchProfile("default");
        rig.Pass(3600);
        Assert.Equal(last, rig.Service.Requests);
        await Task.CompletedTask;
    });

    // A day at rest: a look that changes nothing must never start the next one.

    private const int Day = 24 * 3600;

    /// <summary>Every answer takes a second, so that looks that follow each other for ever are counted and do not hang the test.</summary>
    private static async Task<(int Requests, int Writes, int History)> DayAsync(TopRig rig, Func<Task>? atNoon = null)
    {
        rig.Service.Delay = TimeSpan.FromSeconds(1);
        rig.Service.Requests = rig.Service.HistoryRequests = 0;
        rig.Service.Writes.Clear();
        rig.Pass(Day / 2);
        if (atNoon is not null) await atNoon();
        rig.Pass(Day / 2);
        return (rig.Service.Requests, rig.Service.Writes.Count, rig.Service.HistoryRequests);
    }

    [Fact]
    public void ADayAtRestAsksThreeThingsEveryHalfHourAndWritesNothing() => TopRig.Run(async rig =>
    {
        var (phone, _) = await PairAsync(rig);
        phone.Sharing.Start();
        rig.Loop.RunPending();
        // The library's two pages and the playlist, 47 times: the looks' own seconds put the 48th past midnight.
        Assert.Equal((141, 0, 0), await DayAsync(rig));
        AssertShared(2, phone);
    });

    [Fact]
    public void ADayInWhichAnotherDeviceWritesOnceAsksNoMoreThanThat() => TopRig.Run(async rig =>
    {
        var (phone, mac) = await PairAsync(rig);
        phone.Sharing.Start();
        rig.Loop.RunPending();
        var asked = 0;
        var day = await DayAsync(rig, async () =>
        {
            // One song more, known here already: nothing but its count is new.
            mac.Play("b");
            asked = rig.Service.Requests;
            await mac.Sharing.LookAsync();
            asked = rig.Service.Requests - asked;
        });
        Assert.Equal((141 + asked, 1, 0), day);
        Assert.Equal(["b 8", "a 5", "c 2"], phone.List);
    });

    /// <summary>An account with nothing played and no history, the sharing on, and off.</summary>
    [Theory, InlineData(true, 94), InlineData(false, 0)]
    public void ADayAtRestOfAnEmptyAccountAsksNoMore(bool shares, int requests) => TopRig.Run(async rig =>
    {
        var phone = rig.Device();
        phone.Store.SharesTop = shares;
        phone.Sharing.Start();
        rig.Loop.RunPending();
        Assert.Equal((requests, 0, 47), await DayAsync(rig));
    });
}
