using System.Text.Json;
using BoomBoom.Core;
using Xunit;
using static BoomBoom.Logic.TopRecord;
using static BoomBoom.Logic.Tests.Top;

namespace BoomBoom.Logic.Tests;

/// <summary>The text of a record, reading it back, and the merge: the same on every platform (test h of the contract).</summary>
public class SharedTopTextTests
{
    private static readonly TopRecord Record = new("k3J9xQ2a", 1_766_430_000,
        [new("aaaaaaaaaa1", 12), new("-_aaaaaaaa2", 12), new("aaaaaaaaaa3", 7)], ["aaaaaaaaaa4"]);

    [Fact]
    public void H_ARecordIsReadBackAsItWasWritten()
    {
        Assert.StartsWith("device k3J9xQ2a 1766430000 0=aaaaaaaaaa4 12=aaaaaaaaaa1-_aaaaaaaa2 7=aaaaaaaaaa3 sum ", Record.Text);
        var text = SharedTopText.Write([Record]);
        Assert.True(SharedTopText.IsOurs(text));
        Assert.Equal([Record], SharedTopText.Read(text));
        Assert.Equal([Record], SharedTopText.Read(text.Replace(" ", "\n\t ")));
        Assert.False(SharedTopText.IsOurs("My songs") || SharedTopText.IsOurs(null));
        Assert.Empty(SharedTopText.Read(""));
        Assert.DoesNotContain(Record.Text, it => "@#:/.<>".Contains(it));
    }

    private sealed record Example(string Name, string Text, string[] Read);

    /// <summary>Written by the Apple app's own code, damaged and odd ones among them; the file the Android tests read.</summary>
    private static readonly Example[] Examples = JsonSerializer.Deserialize<Example[]>(
        File.ReadAllBytes(Path.Combine(AppContext.BaseDirectory, "Fixtures", "shared-top-records.json")), JsonSerializerOptions.Web)!;

    [Fact]
    public void H_TheAppleAppsTextsAreReadTheSame()
    {
        Assert.Equal(38, Examples.Length);
        Assert.All(Examples, it => Assert.Equal(it.Read, SharedTopText.Read(it.Text).Select(record => record.Text)));
    }

    [Fact]
    public void H_TheSameRecordsAreWrittenTheSame()
    {
        static string Id(int n) => $"{"-_Az"[n % 4]}{n}-----------"[..11];
        static string[] Out(int count) => [.. Enumerable.Range(100, count).Select(Id)];
        static Entry[] Hundred(Func<int, int> plays) => [.. Enumerable.Range(0, 100).Select(i => new Entry(Id(i), plays(i)))];
        string TextOf(string name) => Examples.Single(it => it.Name == name).Text;
        var noughts = long.Parse(TextOf("noughts").Split("k3J9xQ2a ")[1].Split(' ')[0]);
        var written = new Dictionary<string, TopRecord>
        {
            ["nothing"] = new("k3J9xQ2a", 1_766_430_000, [], []),
            ["one"] = new("k3J9xQ2a", 1_766_430_000, [new(Id(1), 1)], []),
            ["forty kept out"] = new("Z", 0, [new(Id(1), 2)], Out(40)),
            ["hundred"] = new("k3J9xQ2a", 1_766_430_000, Hundred(i => 34 - i / 3), []),
            ["hundred equal"] = new("k3J9xQ2a", 1_766_430_000, Hundred(_ => 7), Out(10)),
            ["hundred large and kept out"] = new("abcdefghijkmnpqr", 1_000_000_000_000, Hundred(i => 1_000_000_000 - i), Out(60)),
            ["noughts"] = new("k3J9xQ2a", noughts, [new(Id(1), 1)], []),
        }.ToDictionary(it => it.Key, it => it.Value.Cut(MaxLength));
        foreach (var (name, record) in written) Assert.Equal(TextOf(name), SharedTopText.Write([record]));
        Assert.Equal(TextOf("three devices"),
            SharedTopText.Write([written["one"], written["forty kept out"], written["hundred large and kept out"]]));
    }

    [Fact]
    public void H_NoChangedCharacterPasses()
    {
        var text = Record.Text;
        for (var i = 0; i < text.Length; i++)
        {
            Assert.Empty(SharedTopText.Read("BoomBoomTop100 1 " + text[..i]));
            if (text[i] == ' ') continue;
            // The last one is a digit to .NET's own reading of numbers, and a nought at the end is nothing to it.
            foreach (var other in "x9= \0٣".Where(it => it != text[i]))
                Assert.Empty(SharedTopText.Read($"BoomBoomTop100 1 {text[..i]}{other}{text[(i + 1)..]}"));
        }
    }

    [Fact]
    public void H_TheLongestRecordFits()
    {
        Entry[] songs = [.. Enumerable.Range(0, 150).Select(i => new Entry(Vid($"s{i}"), 90_000 - i))];
        var cut = new TopRecord("k3J9xQ2a", 1_766_430_000, songs, [.. Enumerable.Range(0, 60).Select(i => Vid($"o{i}"))]).Cut(MaxLength);
        Assert.True(cut.Text.Length <= 1600 && cut.Out.Count == 40 && cut.Songs.Count > 50);
        Assert.Equal(songs.Take(cut.Songs.Count), cut.Songs);
    }

    [Fact]
    public void H_TheMergeIsTheSameInAnyOrder()
    {
        var one = new TopRecord("one", 1, [new("x", 5), new("y", 3)], []);
        var two = new TopRecord("two", 2, [new("z", 5), new("y", 2)], []);
        var three = new TopRecord("three", 3, [new("w", 9)], ["x"]);
        static IEnumerable<string> Ids(TopRecord[] records, params string[] letIn) =>
            SharedTopMerge.List(records, letIn.ToHashSet()).Select(it => it.Id);
        // Equal plays: the best place in any record, then the id.
        Assert.Equal(["x", "z", "y"], Ids([one, two]));
        Assert.Equal(SharedTopMerge.List([one, two]), SharedTopMerge.List([two, one]));
        Assert.Equal(["w", "z", "y"], Ids([one, two, three]));
        Assert.Equal(["w", "x", "z", "y"], Ids([one, two, three], "x"));
    }

    [Fact]
    public void ACutTakesSongsOutsideTheListFirstAndFromTheEndThen()
    {
        var whole = new TopRecord("k3J9xQ2a", 1_766_430_000,
            [.. new[] { "a", "b", "c", "d" }.Select((name, i) => new Entry(Vid(name), 9 - i))], [Vid("o")]);
        string Left(int limit)
        {
            var cut = whole.Cut(limit, [new(Vid("b"), 8), new(Vid("d"), 6)]);
            Assert.True(cut.Text.Length <= limit);
            return string.Concat(cut.Songs.Select(it => it.Id.TrimEnd('-'))) + cut.Out.Count;
        }
        var length = whole.Text.Length;
        Assert.Equal(["abcd1", "abd1", "bd1", "b1", "0"],
            new[] { length, length - 1, length - 15, length - 29, 39 }.Select(Left));
    }

    [Fact]
    public void H_TheSameTextOnEveryPlatform()
    {
        var other = new TopRecord("Zz9", 1_766_430_001, [], []);
        const string text = "BoomBoom keeps this list the same on your devices. Please leave the lines below as they are.\n\n"
            + "BoomBoomTop100 1\n"
            + "device Zz9 1766430001 sum 2cf933a2\n"
            + "device k3J9xQ2a 1766430000 0=aaaaaaaaaa4 12=aaaaaaaaaa1-_aaaaaaaa2 7=aaaaaaaaaa3 sum 3e7ae62e";
        Assert.Equal(text, SharedTopText.Write([Record, other]));
        Assert.Equal([other, Record], SharedTopText.Read(text));
    }

    [Fact]
    public void H_WhatIsCutFirst()
    {
        Entry[] songs = [.. Enumerable.Range(0, 10).Select(i => new Entry(Vid($"s{i}"), 20 - i))];
        var record = new TopRecord("k3J9xQ2a", 0, songs, []);
        Entry[] list = [.. new[] { 9, 0, 8, 1, 2, 3, 4 }.Select(i => songs[i])];
        IEnumerable<string> Left(int limit) => record.Cut(limit, list).Songs.Select(it => it.Id.TrimEnd('-'));
        var bare = "device k3J9xQ2a 1800000000 sum 12345678".Length;
        Assert.Equal(Enumerable.Range(0, 10).Select(i => $"s{i}"), Left(MaxLength));
        Assert.Equal(Enumerable.Range(0, 10).Where(i => i != 7).Select(i => $"s{i}"), Left(bare + 9 * 15));
        Assert.Equal(["s0", "s8", "s9"], Left(bare + 3 * 15));
        Assert.Equal([Vid("x")], (record with { Out = [Vid("x"), Vid("y")] }).Cut(bare + 14, list).Out);
        Assert.True((record with { Out = [Vid("x")] }).Cut(0, list).IsEmpty);
    }

    [Fact]
    public void TheOthersLeaveAnEvenShareOrWhatIsFree()
    {
        static TopRecord Full(char name, int room) => new TopRecord(new string(name, 8), 1_766_430_000,
            [.. Enumerable.Range(0, 100).Select(i => new Entry(Vid($"{name}{i}"), 500 - i))], []).Cut(room);
        Assert.Equal(MaxLength, SharedTopText.Room([]));
        var all = SharedTopText.MaxLength - SharedTopText.Newcomer - SharedTopText.Write([]).Length;
        Assert.Equal(all / 4 - 1, SharedTopText.Room([Full('a', 700), Full('b', 700), Full('c', 700)]));
        TopRecord[] large = [Full('a', 1600), Full('b', 1600), Full('c', 900)];
        var text = SharedTopText.Write([.. large, Full('d', SharedTopText.Room(large))]);
        Assert.InRange(text.Length, 4800, SharedTopText.MaxLength - SharedTopText.Newcomer);
    }
}
