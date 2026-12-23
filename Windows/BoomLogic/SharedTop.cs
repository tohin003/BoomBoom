using System.Text.Json;
using BoomBoom.Core;

namespace BoomBoom.Logic;

/// <summary>The account's playlist the list is written to.</summary>
/// <param name="WasSeen">Whether it came back with our text in it.</param>
/// <param name="Missed">How many looks in a row did not find it.</param>
public sealed record SharedTopPlaylist(string Id, bool WasSeen, int Missed = 0);

/// <summary>What this computer remembers of one account's shared list. Only <see cref="TopSharing"/> changes it.</summary>
/// <param name="Device">This computer's name in the text.</param>
/// <param name="Tried">The highest version of the own record that was sent, whether it arrived or not.</param>
/// <param name="Playlist">The playlist this computer writes to.</param>
/// <param name="Ours">Every playlist of the account that holds the shared list.</param>
/// <param name="Others">The other devices' records, the newest first.</param>
/// <param name="Songs">The songs only the other devices know.</param>
/// <param name="Adds">How often a song was sent to the playlist and is still not in it.</param>
/// <param name="Asked">How often a song's title was asked for in vain.</param>
/// <param name="Wrote">The version of each record in the last text that was sent, until a look has read it back.</param>
/// <param name="Unkept">How many texts in a row were not kept.</param>
/// <param name="PausedUntil">Nothing is written until then (milliseconds).</param>
/// <param name="LookedAt">When the last look that went well ended (milliseconds).</param>
/// <param name="Problem">Why the last look failed.</param>
/// <param name="Named">
/// The kept-out songs this computer's record named when it was last read. They stay named: the other devices cut such songs
/// first, and one that nobody names any more would come back with them.
/// </param>
public sealed record SharedTop(
    string Device = "",
    long Tried = 0,
    SharedTopPlaylist? Playlist = null,
    IReadOnlyList<string>? Ours = null,
    IReadOnlyList<TopRecord>? Others = null,
    IReadOnlyDictionary<string, Song>? Songs = null,
    IReadOnlyDictionary<string, int>? Adds = null,
    IReadOnlyDictionary<string, int>? Asked = null,
    IReadOnlyDictionary<string, long>? Wrote = null,
    int Unkept = 0,
    long? PausedUntil = null,
    long? LookedAt = null,
    TopSharing.Problem? Problem = null,
    IReadOnlyList<string>? Named = null)
{
    internal const int MaxTries = 3;
    private const long PauseMilliseconds = 6 * 3_600_000;

    public IReadOnlyList<string> Ours { get; init; } = Ours ?? [];
    public IReadOnlyList<TopRecord> Others { get; init => field = ValueList.Of(value); } = ValueList.Of(Others);
    public IReadOnlyDictionary<string, Song> Songs { get; init; } = Songs ?? new Dictionary<string, Song>();
    public IReadOnlyDictionary<string, int> Adds { get; init; } = Adds ?? new Dictionary<string, int>();
    public IReadOnlyDictionary<string, int> Asked { get; init; } = Asked ?? new Dictionary<string, int>();
    public IReadOnlyDictionary<string, long> Wrote { get; init; } = Wrote ?? new Dictionary<string, long>();
    public IReadOnlyList<string> Named { get; init; } = Named ?? [];

    /// <summary>One that no other device has yet, with nothing known.</summary>
    internal static SharedTop New() => new(NewDevice());

    internal static string NewDevice() =>
        new(Random.Shared.GetItems<char>("abcdefghijkmnpqrstuvwxyzABCDEFGHJKLMNPQRSTUVWXYZ23456789", 8));

    /// <summary>Compared as it is saved, so that a look that learnt nothing writes and tells nothing.</summary>
    public bool Equals(SharedTop? other) =>
        ReferenceEquals(this, other) || (other is not null && Device == other.Device && Saved(this) == Saved(other));

    public override int GetHashCode() => HashCode.Combine(Device, Tried);

    private static string Saved(SharedTop shared) => JsonSerializer.Serialize(shared, ListeningJson.Default.SharedTop);

    /// <summary>
    /// Takes in the records a look found. One that is missing, damaged or older never removes what is remembered.
    /// </summary>
    /// <param name="inPlaylist">The records of the playlist this device writes to, null when it was not found.</param>
    /// <param name="holdsOwn">Whether this device has a record of its own to write, beside the others.</param>
    internal SharedTop Take(IReadOnlyList<TopRecord> found, IReadOnlyList<TopRecord>? inPlaylist, bool holdsOwn, long now)
    {
        var next = this;
        if (inPlaylist is not null && Wrote.Count > 0)
        {
            var there = inPlaylist.ToDictionary(it => it.Device, it => it.Version);
            var isKept = Wrote.All(it => there.GetValueOrDefault(it.Key, -1) >= it.Value);
            // Another device that wrote over ours is not the service's doing.
            var isAnothers = there.Any(it => Wrote.GetValueOrDefault(it.Key, -1) < it.Value);
            var inARow = isKept || isAnothers ? 0 : Unkept + 1;
            next = next with { Wrote = new Dictionary<string, long>(), Unkept = inARow };
            if (inARow >= 2) next = next with { Unkept = 0, PausedUntil = now + PauseMilliseconds };
        }
        // A record of mine that I never wrote: this computer's data is a copy of another device's.
        if (found.FirstOrDefault(it => it.Device == Device) is { } mine && mine.Version > Tried)
            next = next with { Device = NewDevice() };
        var limit = holdsOwn ? SharedTopText.MaxOthers : SharedTopText.MaxOthers + 1;
        var newest = SharedTopText.Newest(found.Where(it => it.Device != next.Device).Concat(Others)).Take(limit).ToList();
        // A text can be so full that there is no room for this device: the oldest record gives way.
        var own = holdsOwn ? SharedTopText.Newcomer : 0;
        while (newest.Count > 0 && SharedTopText.Write(newest).Length + own > SharedTopText.MaxLength) newest.RemoveAt(newest.Count - 1);
        return next with { Others = newest };
    }

    /// <summary>
    /// Settles which playlist is written to. Without one of ours a new one may be made when this gives no problem and no
    /// playlist; a playlist this device made or saw may only be hidden for a while, so it is waited for.
    /// </summary>
    /// <param name="found">The smallest id of the account's playlists that are ours.</param>
    /// <param name="isReadable">Whether the remembered playlist is there, ours or not.</param>
    /// <returns>What is known now, and why nothing may be written.</returns>
    internal (SharedTop Shared, TopSharing.Problem? Problem) Settle(string? found, bool isReadable)
    {
        if (found is not null) return (this with { Playlist = new SharedTopPlaylist(found, WasSeen: true) }, null);
        if (Playlist is null) return (this, null);
        var waited = Playlist with { Missed = Playlist.Missed + 1 };
        // Ours never came back with its marker: the service does not keep it, and another one would fare no better.
        var isUseless = isReadable && !waited.WasSeen;
        if (waited.Missed >= 2 && !isUseless) return (this with { Playlist = null, Wrote = new Dictionary<string, long>() }, null);
        return (this with { Playlist = waited }, isUseless ? TopSharing.Problem.NotKept : TopSharing.Problem.Unreachable);
    }
}
