using BoomBoom.Core;
using Xunit;
using static BoomBoom.Logic.Tests.Top;
using Problem = BoomBoom.Logic.TopSharing.Problem;
using Status = BoomBoom.Logic.TopSharing.Status;

namespace BoomBoom.Logic.Tests;

/// <summary>
/// My Top 100 belongs to the Google account: up to six devices show one list, and one device keeps every account's own.
/// Tests a to g of the contract, with the names of TopAccountsTests.kt and .swift; h is in <see cref="SharedTopTextTests"/>.
/// The three tests of the file of versions before 1.1 are left out: none of them was ever on Windows.
/// </summary>
public class TopAccountsTests
{
    /// <summary>100 songs in the list, half of them on every device, with 30 different counts, and 10 songs kept out that others have.</summary>
    private static Device Fill(TopRig rig, int index)
    {
        var device = rig.Device();
        Listen[] listens = [.. Enumerable.Range(0, 110).Select(song => new Listen(
            Song(song % 2 == 0 ? $"all{song}" : $"d{index}s{song}"), 90 - (song * 7 + index * 11) % 30 * 3, rig.Loop.Now - song * 1000L))];
        device.Restart(listens, Enumerable.Range(0, 10).Select(i => Vid($"all{(index * 10 + i) * 2}")).Intersect(listens.Select(it => it.Id)));
        return device;
    }

    private static void AssertOneList(TopRig rig, IReadOnlyList<Device> devices)
    {
        foreach (var device in devices)
        {
            Assert.Equal(devices[0].List, device.List);
            Assert.Equal(device.List.Length, device.Kept.Length);
            Assert.Equal(device.Kept.Length, device.Kept.Distinct().Count());
        }
        Assert.True(rig.Text.Length <= 4900);
    }

    private static async Task AssertAtRestAsync(TopRig rig, IReadOnlyList<Device> devices)
    {
        rig.Service.Writes.Clear();
        await rig.LooksAsync(devices, 2);
        Assert.Empty(rig.Service.Writes);
    }

    [Fact]
    public void A_FourDevicesShowOneList() => TopRig.Run(async rig =>
    {
        Device[] devices = [.. Enumerable.Range(0, 4).Select(i => Fill(rig, i))];
        // Two looks each are not enough for full lists: the last one to join gets its share only after the others have cut.
        await rig.LooksAsync(devices, 3);
        AssertOneList(rig, devices);
        await AssertAtRestAsync(rig, devices);
        Assert.Equal(100, devices[0].List.Length);
        Assert.Equal(4, rig.Records.Count);
    });

    [Fact]
    public void B_MoreDevicesJoinLaterAndASeventhBreaksNothing() => TopRig.Run(async rig =>
    {
        List<Device> devices = [.. Enumerable.Range(0, 4).Select(i => Fill(rig, i))];
        await rig.LooksAsync(devices, 3);
        for (var count = 5; count <= 6; count++)
        {
            devices.Add(Fill(rig, count - 1));
            await devices[^1].LookAsync();
            await rig.LooksAsync(devices, 3);
            AssertOneList(rig, devices);
            Assert.Equal(100, devices[0].List.Length);
            Assert.Equal(count, rig.Records.Count);
            await AssertAtRestAsync(rig, devices);
            Assert.True(rig.Text.Length <= 4850, "no room left for another device");
        }
        var oldest = rig.Records[^1].Device;
        var seventh = Fill(rig, 6);
        await seventh.LookAsync();
        Assert.Equal(6, rig.Records.Count);
        Assert.DoesNotContain(rig.Records, it => it.Device == oldest);
        Assert.Contains(rig.Records, it => it.Device == seventh.Shared.Device);
        Assert.True(rig.Text.Length <= 4900);
        Device[] six = [.. devices.Where(it => it.Shared.Device != oldest), seventh];
        await rig.LooksAsync(six, 3);
        AssertOneList(rig, six);
    });

    [Fact]
    public void B_TwoDevicesThatJoinAtOnceBothGetIn() => TopRig.Run(async rig =>
    {
        List<Device> devices = [.. Enumerable.Range(0, 4).Select(i => Fill(rig, i))];
        await rig.LooksAsync(devices, 3);
        devices.AddRange([Fill(rig, 4), Fill(rig, 5)]);
        await rig.LooksAsync(devices[^2..]);
        await rig.LooksAsync(devices, 4);
        AssertOneList(rig, devices);
        Assert.Equal(6, rig.Records.Count);
    });

    public static TheoryData<int> Seeds => [.. Enumerable.Range(0, 12)];

    /// <summary>Whatever the devices hold, they come to rest with one list.</summary>
    [Theory, MemberData(nameof(Seeds))]
    public void B_DevicesOfAnyKindComeToRest(int seed) => TopRig.Run(async rig =>
    {
        var state = (ulong)seed + 1;
        int Next(int below)
        {
            state = unchecked(state * 6_364_136_223_846_793_005 + 1_442_695_040_888_963_407);
            return (int)((state >> 33) % (ulong)below);
        }
        var devices = new List<Device>();
        for (var i = 0; i < 2 + seed % 5; i++)
        {
            var device = rig.Device();
            var counts = 1 + Next(100);
            Listen[] listens = [.. Enumerable.Range(0, 200).Where(_ => Next(3) > 0).ToList()
                .Select(it => new Listen(Song($"s{it}"), 1 + Next(counts), rig.Loop.Now))];
            device.Restart(listens, [.. Enumerable.Range(0, Next(60)).Select(_ => Vid($"s{Next(200)}")).Distinct()]);
            devices.Add(device);
        }
        await rig.LooksAsync(devices, 8);
        await AssertAtRestAsync(rig, devices);
        Assert.True(rig.Text.Length <= 4900);
        var lists = devices.Select(it => SharedTopMerge.List([.. it.Shared.Others, it.Store.OwnRecord(it.Shared.Others)])).ToList();
        Assert.All(lists, it => Assert.Equal(lists[0], it));
    });

    [Fact]
    public void C_ANewDeviceShowsTheAccountsList() => TopRig.Run(async rig =>
    {
        var mac = Fill(rig, 0);
        await mac.LookAsync();
        rig.Service.History = [Song("h")];
        var phone = rig.Device();
        await phone.Sharing.StartFromHistoryAsync();
        Assert.Empty(phone.Store.Listens);
        await phone.LookAsync();
        // The account has a list: nothing is made up from the history.
        await phone.Sharing.StartFromHistoryAsync();
        Assert.Equal(mac.List, phone.List);
        Assert.Equal(mac.Kept, phone.Kept);
        Assert.Empty(phone.Store.Listens);
        Assert.Single(rig.Records);
        Assert.Equal(0, rig.Service.HistoryRequests);
    });

    [Fact]
    public void C_TheFirstDeviceOfAnAccountStartsFromItsHistory() => TopRig.Run(async rig =>
    {
        var phone = rig.Device();
        await phone.LookAsync();
        // Nothing in the history is nothing to share: no look follows, or its new status would start the next for ever.
        var asked = rig.Service.Requests;
        await phone.Sharing.StartFromHistoryAsync();
        Assert.Equal(asked, rig.Service.Requests);
        Assert.Empty(rig.Service.Playlists());
        rig.Service.History = [Song("h"), Song("i")];
        await phone.Sharing.StartFromHistoryAsync();
        Assert.Equal(["h 1", "i 1"], phone.List);
        Assert.Single(rig.Records);
    });

    /// <summary>The history of an account that was left while it was asked for is nobody else's.</summary>
    [Fact]
    public void C_AHistoryThatComesAfterASwitchIsDropped() => TopRig.Run(async rig =>
    {
        rig.Service.History = [Song("h")];
        rig.Service.UnknownAccounts = ["google-2"];
        var phone = rig.Device();
        await phone.LookAsync();
        rig.Service.Delay = TimeSpan.FromSeconds(1);
        var starting = phone.Sharing.StartFromHistoryAsync();
        phone.Backend.SignIn("google-2", "p1");
        await starting;
        Assert.Empty(phone.Store.Listens);
        phone.Backend.SwitchProfile("default");
        Assert.Empty(phone.Store.Listens);
    });

    [Fact]
    public void D_TwoAccountsOnOneDevice() => TopRig.Run(async rig =>
    {
        var (phone, mac) = (rig.Device(isKept: true), rig.Device());
        phone.Play("a", 5);
        phone.Store.KeepOut(Vid("x"));
        mac.Play("m", 3);
        await rig.LooksAsync([mac, phone], 2);
        var first = phone.Now;
        Assert.Equal(["a 5", "m 3"], first.List);

        await phone.SignInAsync("google-2", "p1");
        Assert.Empty(phone.List);
        Assert.Empty(phone.Store.KeptOut);
        Assert.Equal(new Status.Waiting(), phone.Status);
        phone.Play("b", 2);
        phone.Play("a");
        await phone.LookAsync();
        Assert.Equal(["b 2", "a 1"], phone.List);
        Assert.Equal(["b", "a"], phone.Kept);
        var other = rig.Service.Ours("google-2")!.Value.Playlist;
        Assert.Equal([Vid("a"), Vid("b")], other.Tracks.Select(it => it.VideoId).Order(StringComparer.Ordinal));
        Assert.Equal([new(Vid("b"), 2), new(Vid("a"), 1)], Assert.Single(SharedTopText.Read(other.Description)).Songs);
        // The first account's songs stay on the phone.
        Assert.Equal(["a", "b", "m"], phone.OnPhone);

        await phone.UseAsync("default");
        Assert.Equal(first with { OnPhone = ["a", "b", "m"] }, phone.Now);
        await AssertAtRestAsync(rig, [phone]);
        Assert.Equal(first.List, phone.List);
        // It holds after the app was closed, for both.
        phone.Restart();
        Assert.Equal(first.List, phone.List);
        await phone.UseAsync("p1");
        Assert.Equal(["b 2", "a 1"], phone.List);
        Assert.Equal(["b", "a"], phone.Kept);
        Assert.Equal(2, phone.Downloads.Collections.Count);
        phone.Store.KeepsTopDownloaded = false;
        Assert.Empty(phone.Downloads.Collections);
        Assert.Empty(phone.Downloads.Items);
    });

    /// <param name="isKnown">Whether the handle of each account that signs in is known at once, or only after some plays.</param>
    [Theory, InlineData(true), InlineData(false)]
    public void E_AnotherAccountInTheSameProfileAndBack(bool isKnown) => TopRig.Run(async rig =>
    {
        var service = rig.Service;
        var (phone, mac) = (rig.Device(), rig.Device());
        phone.Play("a", 5);
        mac.Play("m", 3);
        await rig.LooksAsync([mac, phone], 2);
        async Task SignIn(string account, Action plays)
        {
            if (!isKnown) service.UnknownAccounts = [account];
            await phone.SignInAsync(account);
            plays();
            if (!isKnown)
            {
                service.Writes.Clear();
                await phone.LookAsync();
                Assert.Empty(service.Writes);
                Assert.Equal(new Status.Failed(Problem.Unreachable), phone.Status);
                service.UnknownAccounts = [];
            }
            await phone.LookAsync();
        }

        phone.Backend.SignOut();
        Assert.Equal(["a 5", "m 3"], phone.List);
        Assert.Equal(new Status.SignedOut(), phone.Status);
        // Signed out, the last account's part goes on counting.
        phone.Play("a");
        await SignIn("google-2", () => phone.Play("b", 2));
        Assert.Equal(["b 2"], phone.List);
        Assert.Equal(["b"], phone.Kept);
        Assert.Equal([Vid("b")], service.Ours("google-2")!.Value.Playlist.Tracks.Select(it => it.VideoId));

        phone.Backend.SignOut();
        await SignIn("google-1", () => phone.Play("c"));
        Assert.Equal(["a 6", "m 3", "c 1"], phone.List);
        Assert.Equal(["a", "m", "c"], phone.Kept);
        await mac.LookAsync();
        Assert.Equal(phone.List, mac.List);
        Assert.Equal(2, rig.Records.Count);
        Assert.Equal(2, phone.Downloads.Collections.Count);
    });

    [Fact]
    public void E_AnAccountWithoutAHandleNeverHandsItsSongsOn() => TopRig.Run(async rig =>
    {
        rig.Service.AccountsWithoutHandle = ["google-1", "google-2"];
        var phone = rig.Device(isKept: true);
        phone.Play("a", 5);
        await phone.LookAsync();
        phone.Restart();
        Assert.Equal(["a 5"], phone.List);
        phone.Backend.SignOut();
        Assert.Equal(["a 5"], phone.List);
        await phone.SignInAsync("google-2");
        await phone.LookAsync();
        Assert.Empty(phone.List);
        Assert.Empty(rig.Service.Playlists("google-2"));
    });

    [Fact]
    public void E_TheAccountChangesWhileARequestHangs() => TopRig.Run(async rig =>
    {
        var changed = 0;
        for (var number = 0; number < 8; number++)
        {
            var service = rig.Service = new MadeUpService(rig.Loop);
            var (phone, mac) = (rig.Device(), rig.Device());
            mac.Play("m", 4);
            await mac.LookAsync();
            phone.Play("a", 5);
            service.Requests = 0;
            var hanging = number;
            service.OnRequest = async asked =>
            {
                if (asked != hanging) return;
                phone.Backend.SignOut();
                // What the app does at every change of account; the look that hangs is still running.
                await phone.Sharing.LookAsync();
                phone.Backend.SignIn("google-2", "default");
            };
            await phone.LookAsync();
            service.OnRequest = null;
            if (phone.Backend.ActiveAccount != "google-2") continue;
            changed++;
            await phone.LookAsync(2);
            Assert.Empty(phone.List);
            Assert.Empty(service.Playlists("google-2"));
            phone.Backend.SignOut();
            await phone.SignInAsync("google-1");
            await phone.LookAsync();
            Assert.Equal(["a 5", "m 4"], phone.List);
        }
        Assert.True(changed >= 5, $"{changed}");
    });

    /// <summary>
    /// The app as it runs, with answers that take their time: the listener goes to and fro between two accounts at every
    /// moment of a look, and each account ends with its own songs alone.
    /// </summary>
    [Fact]
    public void E_AccountsThatChangeAtAnyMomentStayApart() => TopRig.Run(async rig =>
    {
        for (var moment = 0; moment < 24; moment++)
        {
            var service = rig.Service = new MadeUpService(rig.Loop) { Delay = TimeSpan.FromSeconds(1) };
            var phone = rig.Device();
            phone.Sharing.Start();
            phone.Play("a", 2);
            rig.Loop.Advance(moment * 500);
            await phone.SignInAsync("google-2", "p1");
            phone.Play("b", 3);
            rig.Loop.Advance(moment * 500);
            await phone.UseAsync("default");
            rig.Pass(3600);
            await phone.UseAsync("p1");
            rig.Pass(3600);
            Assert.Equal(["b 3"], phone.List);
            Assert.Equal([Vid("b")], service.Ours("google-2")!.Value.Playlist.Tracks.Select(it => it.VideoId));
            Assert.Equal(["a"], rig.Tracks);
            Assert.All(new[] { "google-1", "google-2" }, it => Assert.Single(service.Playlists(it)));
            await phone.UseAsync("default");
            Assert.Equal(["a 2"], phone.List);
            phone.Sharing.Dispose();
        }
    });

    [Fact]
    public void E_WhatWasCountedBeforeAnySignInGoesToTheFirstAccount() => TopRig.Run(async rig =>
    {
        var phone = rig.Device(null, isKept: true);
        phone.Play("a", 2);
        phone.Restart();
        await phone.SignInAsync("google-1");
        Assert.Equal(["a 2"], phone.List);
        await phone.SignInAsync("google-2", "p1");
        Assert.Empty(phone.List);
    });

    /// <summary>A field this version cannot do without would make it a new device, and its own old record would count twice.</summary>
    [Fact]
    public void F_TheDeviceStaysTheSameOne() => TopRig.Run(async rig =>
    {
        var phone = rig.Device();
        phone.Restart([new Listen(Song("a"), 5, rig.Loop.Now)], [Vid("x")], """
            {"device":"abcDEF12","tried":1766430000,"playlist":{"id":"PLold","wasSeen":true},
            "ours":["PLold"],"wrote":{"abcDEF12":1766430000},"somethingLater":{}}
            """);
        Assert.Equal("abcDEF12", phone.Shared.Device);
        Assert.Equal("PLold", phone.Shared.Playlist?.Id);
        var written = SharedTopText.Write([new TopRecord("abcDEF12", 1_766_430_000, [new(Vid("a"), 5)], [])]);
        rig.Service.Accounts["google-1"] = new() { ["PLold"] = new("My Top 100", written) };
        await phone.LookAsync();
        Assert.Equal(["a 5"], phone.List);
        Assert.Equal([Vid("x")], phone.Store.KeptOut);
        Assert.Equal(written, rig.Text);
    });

    [Fact]
    public void G_TheFortyFirstSongStaysOutAndAFailedLookChangesNothing() => TopRig.Run(async rig =>
    {
        var (phone, mac) = (rig.Device(), rig.Device());
        mac.Restart([.. Enumerable.Range(0, 100).Select(i => new Listen(Song($"s{i}"), 52 - i / 2, rig.Loop.Now))]);
        await rig.LooksAsync([mac, phone]);
        Assert.Equal(100, phone.Kept.Length);
        string[] gone = [.. Enumerable.Range(0, 41).Select(i => $"s{i}")];
        phone.Store.RemoveDownloads([.. gone.Select(Vid)]);
        await rig.LooksAsync([phone, mac], 2);
        Assert.Empty(phone.Kept.Intersect(gone));
        Assert.Equal(59, phone.Kept.Length);
        Assert.Equal(40, rig.Records.Single(it => it.Device == phone.Shared.Device).Out.Count);

        var broken = 0;
        for (var number = 0; number < 6; number++)
        {
            mac.Play($"n{number}", 60);
            await mac.LookAsync();
            var before = phone.Now;
            rig.Service.Failing = (rig.Service.Requests + number, new MusicApiException.Network("down"));
            await phone.LookAsync();
            rig.Service.Failing = null;
            // Up to and including the writing of the text a failure changes nothing.
            if (phone.Shared.Problem is not null)
            {
                broken++;
                Assert.Equal(before, phone.Now);
            }
            await phone.LookAsync();
            Assert.Contains($"n{number} 60", phone.List);
        }
        Assert.True(broken >= 4, $"{broken}");
    });

    /// <summary>A song that is kept out is cut from the others' records first. Its mark stays all the same, or it would come back.</summary>
    [Fact]
    public void G_ASongKeptOutStaysOutWhenTheOthersCutIt() => TopRig.Run(async rig =>
    {
        var (phone, mac) = (rig.Device(), rig.Device());
        // Too long for one record, so that the other has to cut three songs.
        mac.Restart([.. Enumerable.Range(0, 100).Select(i => new Listen(Song($"s{i}"), 300 - i, rig.Loop.Now))]);
        await rig.LooksAsync([mac, phone]);
        phone.Store.RemoveDownloads([.. Enumerable.Range(0, 10).Select(i => Vid($"s{i}"))]);
        await rig.LooksAsync([phone, mac], 2);
        await AssertAtRestAsync(rig, [phone, mac]);
        Assert.Equal(phone.List, mac.List);
        Assert.Equal((90, "s10 290"), (mac.List.Length, mac.List[0]));
        // Let in again here, it is in again on both.
        phone.Downloads.Download(Song("s9"));
        await rig.LooksAsync([phone, mac], 3);
        Assert.Equal("s9 291", mac.List[0]);
        Assert.Equal(mac.List, phone.List);
    });
}
