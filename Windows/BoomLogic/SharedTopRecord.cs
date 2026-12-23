using System.Globalization;
using System.Text;
using System.Text.Json.Serialization;
using BoomBoom.Core;

namespace BoomBoom.Logic;

/// <summary>One device's own "My Top 100", as it is written into the description of the account's playlist.</summary>
/// <param name="Device">Random letters and digits; says nothing about the device or its owner.</param>
/// <param name="Version">Seconds since 1970 of the last change, always rising.</param>
/// <param name="Songs">Most played first, and among equals the most recently played first.</param>
/// <param name="Out">Songs kept out of the list on every device.</param>
public sealed record TopRecord(string Device, long Version, IReadOnlyList<TopRecord.Entry> Songs, IReadOnlyList<string> Out)
{
    public sealed record Entry(string Id, long Plays);

    internal const int MaxSongs = 100;
    internal const int MaxOut = 40;
    internal const int MaxLength = 1600;

    /// <summary>Keeps sums of plays, and the version after the newest one, far from overflowing.</summary>
    internal const long MaxPlays = 1_000_000_000;
    private const long MaxVersion = 1_000_000_000_000;
    private const int IdLength = 11;

    /// <summary>The digits of the seconds since 1970.</summary>
    private const int VersionLength = 10;

    public IReadOnlyList<Entry> Songs { get; init => field = ValueList.Of(value); } = ValueList.Of(Songs);
    public IReadOnlyList<string> Out { get; init => field = ValueList.Of(value); } = ValueList.Of(Out);

    [JsonIgnore] public bool IsEmpty => Songs.Count == 0 && Out.Count == 0;

    internal bool HasSameContent(TopRecord other) => Songs.Equals(other.Songs) && Out.Equals(other.Out);

    /// <summary>
    /// <c>device k3J9xQ2a 1766430000 0=&lt;ids&gt; 12=&lt;ids&gt; 7=&lt;id&gt; sum 9f3a01bc</c>. Ids are 11 characters each, so
    /// they need nothing between them. No character that a service turns into a link.
    /// </summary>
    internal string Text
    {
        get
        {
            List<string> words = ["device", Device, Number(Version)];
            if (Out.Count > 0) words.Add("0=" + string.Concat(Out));
            for (var index = 0; index < Songs.Count;)
            {
                var plays = Songs[index].Plays;
                var word = new StringBuilder(Number(plays)).Append('=');
                for (; index < Songs.Count && Songs[index].Plays == plays; index++) word.Append(Songs[index].Id);
                words.Add(word.ToString());
            }
            return string.Join(' ', [.. words, "sum", Checksum(words)]);
        }
    }

    /// <summary>
    /// This record in at most <paramref name="limit"/> characters. First go the songs that are not in
    /// <paramref name="list"/>, the fewest plays first, then songs from the end of <paramref name="list"/>; kept-out songs
    /// only when there is no room for one song.
    /// </summary>
    /// <param name="list">The devices' list with this record in full. Empty: songs go from the end.</param>
    internal TopRecord Cut(int limit, IReadOnlyList<Entry>? list = null)
    {
        Entry[] songs = [.. Songs.Take(MaxSongs)];
        List<string> kept = [.. Out.Take(MaxOut)];
        // Counted with the version it is written with, so that the list made from it before is the one written.
        var length = (this with { Songs = songs, Out = kept }).Text.Length + Math.Max(0, VersionLength - Number(Version).Length);
        var place = (list ?? []).Index().ToDictionary(it => it.Item.Id, it => it.Index);
        var group = songs.CountBy(it => it.Plays).ToDictionary();
        var gone = new HashSet<string>();
        foreach (var (_, song) in songs.Index()
            .OrderByDescending(it => place.GetValueOrDefault(it.Item.Id, int.MaxValue)).ThenByDescending(it => it.Index))
        {
            if (length <= limit) break;
            gone.Add(song.Id);
            length -= IdLength + (--group[song.Plays] == 0 ? $" {Number(song.Plays)}=".Length : 0);
        }
        while (length > limit && kept.Count > 0)
        {
            kept.RemoveAt(kept.Count - 1);
            length -= IdLength + (kept.Count == 0 ? " 0=".Length : 0);
        }
        return this with { Songs = [.. songs.Where(it => !gone.Contains(it.Id))], Out = kept };
    }

    /// <summary>Reads one record's words back, from "device" to its checksum. Null unless all are as they were written.</summary>
    internal static TopRecord? Read(IReadOnlyList<string> words)
    {
        if (words.Count < 5 || words[0] != "device" || words[^2] != "sum") return null;
        if (words[^1] != Checksum(words.SkipLast(2))) return null;
        if (words[1].Length is < 1 or > 16 || !words[1].All(char.IsAsciiLetterOrDigit)) return null;
        if (Number(words[2]) is not (>= 0 and <= MaxVersion and var version)) return null;
        var songs = new List<Entry>();
        var kept = new List<string>();
        var seen = new HashSet<string>();
        foreach (var word in words.Skip(3).SkipLast(2))
        {
            var equals = word.IndexOf('=');
            if (equals < 0) return null;
            if (Number(word[..equals]) is not (>= 0 and <= MaxPlays and var plays)) return null;
            var text = word[(equals + 1)..];
            if (text.Length == 0 || text.Length % IdLength != 0) return null;
            for (var at = 0; at < text.Length; at += IdLength)
            {
                var id = text.Substring(at, IdLength);
                if (!IsVideoId(id) || !seen.Add(id)) return null;
                if (plays == 0) kept.Add(id);
                else songs.Add(new Entry(id, plays));
            }
        }
        return songs.Count > MaxSongs || kept.Count > MaxOut ? null : new TopRecord(words[1], version, songs, kept);
    }

    internal static bool IsVideoId(string id) =>
        id.Length == IdLength && id.All(it => char.IsAsciiLetterOrDigit(it) || it is '-' or '_');

    /// <summary>Digits of the Latin script only, with a sign or without: .NET's own reading takes more, the other apps' not.</summary>
    internal static long? Number(string text) =>
        text.All(it => char.IsAsciiDigit(it) || it is '-' or '+')
        && long.TryParse(text, NumberStyles.AllowLeadingSign, CultureInfo.InvariantCulture, out var number) ? number : null;

    private static string Number(long number) => number.ToString(CultureInfo.InvariantCulture);

    /// <summary>FNV-1a: it finds damage, it does not keep anybody out.</summary>
    private static string Checksum(IEnumerable<string> words) =>
        Encoding.UTF8.GetBytes(string.Join(' ', words))
            .Aggregate(2_166_136_261u, (hash, value) => unchecked((hash ^ value) * 16_777_619u))
            .ToString("x8", CultureInfo.InvariantCulture);
}

/// <summary>
/// The description of the account's playlist: a sentence for a person, the marker that says the playlist is ours, and one
/// record per device.
/// </summary>
internal static class SharedTopText
{
    private const string Intro = "BoomBoom keeps this list the same on your devices. Please leave the lines below as they are.";
    private const string Marker = "BoomBoomTop100";
    private const int Format = 1;

    /// <summary>The most a text may hold; the service takes 5,000 characters.</summary>
    public const int MaxLength = 4900;

    /// <summary>The text holds six devices: the writer and the five newest others.</summary>
    public const int MaxOthers = 5;

    /// <summary>
    /// Room every device leaves free, enough for the record of a new one without songs. Seeing its name there, the others
    /// make room at their next look.
    /// </summary>
    public const int Newcomer = 50;

    public static string Write(IEnumerable<TopRecord> records) => string.Join('\n',
        [Intro, "", $"{Marker} {Format}", .. records.OrderBy(it => it.Device, StringComparer.Ordinal).Select(it => it.Text)]);

    /// <summary>The most characters this device's record may have beside <paramref name="others"/>: an even share, and never
    /// more than they leave.</summary>
    public static int Room(IReadOnlyList<TopRecord> others)
    {
        var all = MaxLength - Newcomer - Write([]).Length;
        var free = all - others.Sum(it => it.Text.Length + 1) - 1;
        return Math.Min(TopRecord.MaxLength, Math.Min(all / (others.Count + 1) - 1, free));
    }

    /// <summary>Whether a playlist with this description is the one the app keeps.</summary>
    public static bool IsOurs(string? description) => Words(description).Contains(Marker);

    /// <summary>True for a text a later version of the app wrote in a way this one does not know: it must stay as it is.</summary>
    public static bool IsNewer(string? description)
    {
        var words = Words(description);
        var index = Array.IndexOf(words, Marker);
        return index >= 0 && index + 1 < words.Length && TopRecord.Number(words[index + 1]) > Format;
    }

    /// <summary>The records that are whole, the newest of each device. Any white space may stand between the words.</summary>
    public static IReadOnlyList<TopRecord> Read(string? description)
    {
        var words = Words(description);
        var start = Array.IndexOf(words, Marker);
        if (start < 0) return [];
        var records = new List<TopRecord>();
        var current = new List<string>();
        foreach (var word in words.Skip(start + 1))
        {
            if (word == "device") current.Clear();
            current.Add(word);
            if (current.Count < 2 || current[^2] != "sum") continue;
            if (TopRecord.Read(current) is { } record) records.Add(record);
            current.Clear();
        }
        return Newest(records);
    }

    /// <summary>The newest record of each device, newest first.</summary>
    public static IReadOnlyList<TopRecord> Newest(IEnumerable<TopRecord> records) =>
        [.. records.GroupBy(it => it.Device).Select(same => same.MaxBy(it => it.Version)!)
            .OrderByDescending(it => it.Version).ThenBy(it => it.Device, StringComparer.Ordinal)];

    /// <summary>.NET's white space is that of Unicode, as on the other platforms.</summary>
    private static string[] Words(string? description) =>
        (description ?? "").Split((char[]?)null, StringSplitOptions.RemoveEmptyEntries);
}

/// <summary>The shared list, from the records and nothing else, so that every device with the same records has the same list.</summary>
internal static class SharedTopMerge
{
    /// <summary>
    /// Plays summed over the records, without the songs any record keeps out; most plays first, then the best place in any
    /// record, then the id.
    /// </summary>
    /// <param name="letIn">Songs that stay although a record keeps them out: the ones the listener downloaded by themselves
    /// on this device. None for everything that is written into the account.</param>
    public static IReadOnlyList<TopRecord.Entry> List(IReadOnlyList<TopRecord> records, IReadOnlySet<string>? letIn = null)
    {
        var kept = records.SelectMany(it => it.Out).ToHashSet();
        if (letIn is not null) kept.ExceptWith(letIn);
        return [.. records.SelectMany(it => it.Songs.Index())
            .Where(it => !kept.Contains(it.Item.Id))
            .GroupBy(it => it.Item.Id)
            .Select(same => (Entry: new TopRecord.Entry(same.Key, same.Sum(it => it.Item.Plays)), Place: same.Min(it => it.Index)))
            .OrderByDescending(it => it.Entry.Plays).ThenBy(it => it.Place).ThenBy(it => it.Entry.Id, StringComparer.Ordinal)
            .Take(TopRecord.MaxSongs).Select(it => it.Entry)];
    }
}
