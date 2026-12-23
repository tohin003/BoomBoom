using System.Text.Json;
using System.Text.Json.Serialization;
using BoomBoom.Core;

namespace BoomBoom.Logic;

/// <summary>One song the listener has played, and how much.</summary>
/// <param name="LastPlayed">Milliseconds since 1970.</param>
public sealed record Listen(Song Song, int Plays, long LastPlayed)
{
    [JsonIgnore] public string Id => Song.VideoId;
}

/// <summary>What a screen shows of the listening.</summary>
/// <param name="Listens">Every song counted, most recently played first. (This is also the "recently played" list.)</param>
/// <param name="KeptOut">Songs the listener took out of the top list themselves.</param>
/// <param name="KeepsTopDownloaded">Whether the top songs are kept on this computer. Off until the listener turns it on.</param>
/// <param name="SharesTop">
/// Whether the list is the same on all of the listener's devices. On until the listener turns it off here; then only this
/// computer's plays count.
/// </param>
/// <param name="Shared">What is known of the list in the listener's account. Only <see cref="TopSharing"/> changes it.</param>
/// <param name="TopCollectionId">The kept collection that holds the active account's list.</param>
public sealed record ListeningState(
    IReadOnlyList<Listen> Listens, IReadOnlySet<string> KeptOut, bool KeepsTopDownloaded, bool SharesTop, SharedTop Shared,
    string TopCollectionId)
{
    /// <summary>The playlists in the account that hold the shared list. The app's own lists leave them out.</summary>
    public IReadOnlyList<string> SharedPlaylists => Shared.Ours;

    /// <summary>
    /// The most played songs that may be in the list, given what is kept (a song the listener downloaded on its own is let
    /// back in): most plays first, ties broken by most recently played, at most <see cref="ListeningStore.TopLimit"/>. With
    /// other devices' records, the list all of them show.
    /// </summary>
    public IReadOnlyList<Listen> Top(DownloadsState downloads)
    {
        var standalone = Standalone(downloads);
        var own = ListeningStore.Ranked(Listens, KeptOut, standalone);
        if (!SharesTop || Shared.Others.Count == 0) return own;
        // Every song this computer keeps out stays out here, also the ones its record has no room for.
        var mine = OwnRecord(Shared.Others, downloads) with { Out = [.. KeptOut.Except(standalone)] };
        TopRecord[] records = [mine, .. Shared.Others];
        var entries = SharedTopMerge.List(records, letIn: standalone);
        var counted = Listens.ToDictionary(it => it.Id);
        var list = new List<Listen>();
        foreach (var entry in entries)
        {
            var listen = counted.GetValueOrDefault(entry.Id);
            var song = listen?.Song is { IsAvailable: true } known ? known : Shared.Songs.GetValueOrDefault(entry.Id);
            if (song is { IsAvailable: true })
                list.Add(new Listen(song, (int)Math.Min(entry.Plays, int.MaxValue), listen?.LastPlayed ?? 0));
        }
        // A short list is filled up with this computer's songs that its record has no room for.
        var excluded = records.SelectMany(it => it.Out).Except(standalone).Concat(entries.Select(it => it.Id)).ToHashSet();
        return [.. list, .. own.Where(it => !excluded.Contains(it.Id)).Take(ListeningStore.TopLimit - entries.Count)];
    }

    /// <summary>This computer's record as it is written beside <paramref name="others"/>, from the live counts, cut to the
    /// room it has there.</summary>
    internal TopRecord OwnRecord(IReadOnlyList<TopRecord> others, DownloadsState downloads)
    {
        var whole = WholeRecord(others, downloads);
        return whole.Cut(SharedTopText.Room(others), SharedTopMerge.List([whole, .. others]));
    }

    /// <summary>What this computer would write if there were room for everything.</summary>
    internal TopRecord WholeRecord(IReadOnlyList<TopRecord> others, DownloadsState downloads)
    {
        var standalone = Standalone(downloads);
        var songs = ListeningStore.Ranked(Listens, KeptOut, standalone).Where(it => TopRecord.IsVideoId(it.Id))
            .Select(it => new TopRecord.Entry(it.Id, Math.Min(it.Plays, TopRecord.MaxPlays)));
        // Only a song another device has, or had when it was marked, needs a mark. With more of them than a record holds,
        // the ones marked already stay, and those that would stand highest in the list go in.
        TopRecord.Entry[] theirs = [.. others.SelectMany(it => it.Songs)];
        string[] kept = [.. KeptOut.Except(standalone).Intersect(theirs.Select(it => it.Id).Concat(Shared.Named))];
        if (kept.Length > TopRecord.MaxOut)
        {
            var plays = Listens.ToDictionary(it => it.Id, it => (long)it.Plays);
            foreach (var song in theirs) plays[song.Id] = plays.GetValueOrDefault(song.Id) + song.Plays;
            foreach (var id in Shared.Named) plays[id] = long.MaxValue;
            kept = [.. kept.OrderByDescending(it => plays.GetValueOrDefault(it)).ThenBy(it => it, StringComparer.Ordinal)
                .Take(TopRecord.MaxOut)];
        }
        return new TopRecord(Shared.Device, 0, [.. songs], [.. kept.Order(StringComparer.Ordinal)]);
    }

    private static HashSet<string> Standalone(DownloadsState downloads) =>
        [.. downloads.Items.Where(it => it.IsStandalone).Select(it => it.Id)];
}

/// <summary>
/// What the listener plays, counted on this computer, and their most played songs kept on it by themselves once the
/// listener switches that on.
/// <para>One store owns the listening; <see cref="DownloadStore"/> stays the only owner of what is kept. Whenever the top
/// list may have changed, this store makes one kept playlist ("My Top 100") hold exactly that list. Counts, kept-out songs
/// and what is remembered of sharing belong to one account; <see cref="Follow"/> changes the part in use. It lives on the
/// thread that made it.</para>
/// <para>Observe <see cref="State"/> together with the downloads' state for the top list.</para>
/// </summary>
public sealed class ListeningStore
{
    public const int TopLimit = 100;
    public const string TopCollectionId = "boom.top100";
    public const string TopTitle = "My Top 100";

    private const string KeepsTopKey = "listening.keepsTopDownloaded";
    private const string SharesTopKey = "listening.sharesTop";

    private readonly DownloadStore downloads;
    private readonly IKeyValueStore storage;
    private readonly TimeProvider time;
    private string? file;
    private ListeningBook book = new(ListeningPart.Empty(TopCollectionId), []);

    /// <summary>The browser profiles signed in when the accounts last changed. Empty at launch: only a sign-out that was
    /// seen counts as one.</summary>
    private HashSet<string> signedIn = [];

    /// <param name="file">Where the counts are kept between launches. Null keeps them in memory only.</param>
    public ListeningStore(DownloadStore downloads, IKeyValueStore storage, string? file = null, TimeProvider? time = null)
    {
        this.downloads = downloads;
        this.storage = storage;
        this.file = file;
        this.time = time ?? TimeProvider.System;
        var saved = Load();
        book = saved ?? book;
        State = new(new ListeningState(book.Part.Listens, book.Part.KeptOut,
            KeptSoFar(), storage.GetBoolean(SharesTopKey) ?? true, book.Part.Shared, book.Part.Id));
        // No counts while the top list is still kept means they were lost: count the kept songs in falling order, the
        // last with 2 plays, so that a first play of a new song cannot take a kept one off because of the loss.
        // A file that was read has lost nothing: without counts, its kept songs are other devices'.
        if (saved is null)
        {
            var now = this.time.Now();
            var kept = downloads.SongsOf(TopCollectionId);
            Change(part => part with { Listens = [.. kept.Select((item, i) => new Listen(item.Song, kept.Count - i + 1, now - i * 1000L))] });
        }
        // At start an empty list must never remove what is kept.
        if (!(KeepsTopDownloaded && Top.Count == 0)) KeepTopOnPhone();
    }

    public Observable<ListeningState> State { get; }

    /// <summary>Switching it off writes "off": a kept list without a word about it means that the settings were lost.</summary>
    private bool KeptSoFar() => storage.GetBoolean(KeepsTopKey) ?? downloads.Collections.Any(it => IsTop(it.Id));

    public IReadOnlyList<Listen> Listens => State.Value.Listens;
    public IReadOnlySet<string> KeptOut => State.Value.KeptOut;

    /// <summary>The top list as it stands now.</summary>
    public IReadOnlyList<Listen> Top => State.Value.Top(downloads.State.Value);

    /// <summary>Names the active account's part of the listening, and the collection its songs are kept in.</summary>
    internal string CollectionId => book.Part.Id;

    /// <summary>Whether anything that counts for the list changed since <see cref="TopSharing"/> last read the counts.</summary>
    internal bool HasNewsForAccount { get; set; }

    /// <summary>Off until the listener turns it on, so that a new install downloads nothing by itself. Remembered.</summary>
    public bool KeepsTopDownloaded
    {
        get => State.Value.KeepsTopDownloaded;
        set
        {
            if (value == KeepsTopDownloaded) return;
            State.Value = State.Value with { KeepsTopDownloaded = value };
            storage.Set(KeepsTopKey, value);
            KeepTopOnPhone();
            // Switched off for every account.
            if (!value) foreach (var part in book.Others) downloads.RemoveCollection(part.Id);
        }
    }

    /// <summary>Whether the list is the same on all of the listener's devices. Remembered.</summary>
    public bool SharesTop
    {
        get => State.Value.SharesTop;
        set
        {
            if (value == SharesTop) return;
            State.Value = State.Value with { SharesTop = value };
            storage.Set(SharesTopKey, value);
            KeepTopOnPhone();
        }
    }

    /// <summary>Whether a kept collection is the top list of any of the accounts used on this device.</summary>
    public static bool IsTop(string collectionId) =>
        collectionId == TopCollectionId || collectionId.StartsWith(TopCollectionId + ".", StringComparison.Ordinal);

    /// <summary>The top list from the counts: what may be in it, most plays first, then most recently played.</summary>
    public static IReadOnlyList<Listen> Ranked(
        IReadOnlyList<Listen> listens, IReadOnlySet<string> keptOut, IReadOnlySet<string> standalone) =>
        [.. listens.Where(it => it.Song.IsAvailable && (standalone.Contains(it.Id) || !keptOut.Contains(it.Id)))
            .OrderByDescending(it => it.Plays).ThenByDescending(it => it.LastPlayed).Take(TopLimit)];

    /// <summary>
    /// Uses the part of the account that is signed in and active, from every change of the accounts on. Without one, the
    /// last account's part stays and goes on counting.
    /// </summary>
    internal void Follow(IReadOnlyList<SessionAccount> accounts)
    {
        var now = accounts.Select(it => it.Id).ToHashSet();
        var (next, added) = book.Follow(accounts, signedIn.Except(now).ToHashSet());
        signedIn = now;
        if (next.IsSameAs(book)) return;
        var isAnother = next.Part.Id != CollectionId || added.Count > 0;
        Use(next);
        if (!isAnother)
        {
            Save();
            return;
        }
        DidChange();
        foreach (var id in added) downloads.RemoveCollection(id);
    }

    /// <summary>This computer's record as it is written beside <paramref name="others"/>.</summary>
    internal TopRecord OwnRecord(IReadOnlyList<TopRecord> others) => State.Value.OwnRecord(others, downloads.State.Value);

    /// <summary>Whether this computer has anything to write, even when there is no room for it now.</summary>
    internal bool HasOwnRecord(IReadOnlyList<TopRecord> others) => !State.Value.WholeRecord(others, downloads.State.Value).IsEmpty;

    /// <summary>Changes what is known of the list in one account, writes it down, and brings the downloads in line.</summary>
    /// <param name="id">The part of the account it was read from, which may not be the active one any more.</param>
    internal void UpdateShared(string id, Func<SharedTop, SharedTop> change)
    {
        var before = book.Part.Shared;
        var next = book.Change(id, part => part with { Shared = change(part.Shared) });
        if (next.IsSameAs(book)) return;
        Use(next);
        Save();
        var now = book.Part.Shared;
        if (!before.Others.Equals(now.Others) || before.Songs.Count != now.Songs.Count || before.Songs.Except(now.Songs).Any())
            KeepTopOnPhone();
    }

    /// <summary>Counts one play.</summary>
    public void Record(Song song, long? atMillis = null)
    {
        if (song.Kind == SongKind.Episode) return;
        List<Listen> list = [.. Listens];
        var index = list.FindIndex(it => it.Id == song.VideoId);
        var plays = 0;
        if (index >= 0)
        {
            plays = list[index].Plays;
            list.RemoveAt(index);
        }
        list.Insert(0, new Listen(song, plays + 1, atMillis ?? time.Now()));
        Change(part => (part with { Listens = list }).Bounded());
        DidChange();
    }

    /// <summary>
    /// Fills an empty store from songs the listener played before (most recent first): one play each, order kept. Does
    /// nothing once anything has been counted.
    /// </summary>
    public void Seed(IReadOnlyList<Song> songs, long? nowMillis = null)
    {
        if (Listens.Count > 0) return;
        Song[] fresh = [.. songs.Where(it => it.Kind != SongKind.Episode).DistinctBy(it => it.VideoId).Take(ListeningPart.MostListens)];
        if (fresh.Length == 0) return;
        var now = nowMillis ?? time.Now();
        // A second apart, so that the order of the list is the order of the ties.
        Change(part => part with { Listens = [.. fresh.Select((song, i) => new Listen(song, 1, now - i * 1000L))] });
        DidChange();
    }

    /// <summary>Takes a song out of the top list (and so off this computer, unless kept otherwise). It stays counted.</summary>
    public void KeepOut(string videoId)
    {
        if (KeptOut.Contains(videoId)) return;
        Change(part => part with { KeptOut = part.KeptOut.Append(videoId).ToHashSet() });
        DidChange();
    }

    /// <summary>
    /// Takes songs the listener chose off this computer. The ones in the top list are kept out of it too, or the next play
    /// would download them again: they stay off until the listener downloads them themselves. Every screen removes a
    /// song's download through here.
    /// </summary>
    public void RemoveDownloads(IReadOnlyCollection<string> videoIds)
    {
        // With keeping off nothing downloads by itself, so the song stays in the list.
        string[] inTop = KeepsTopDownloaded ? [.. Top.Select(it => it.Id).Where(videoIds.Contains)] : [];
        downloads.Remove(videoIds);
        if (inTop.Length == 0) return;
        Change(part => part with { KeptOut = part.KeptOut.Concat(inTop).ToHashSet() });
        DidChange();
    }

    /// <summary>The one place the counts change.</summary>
    private void Use(ListeningBook next)
    {
        book = next;
        State.Value = State.Value with
        {
            Listens = next.Part.Listens, KeptOut = next.Part.KeptOut, Shared = next.Part.Shared, TopCollectionId = next.Part.Id,
        };
    }

    private void Change(Func<ListeningPart, ListeningPart> change) => Use(book with { Part = change(book.Part) });

    private void DidChange()
    {
        HasNewsForAccount = true;
        Save();
        KeepTopOnPhone();
    }

    /// <summary>Makes the downloads hold exactly the top list, or not hold it when keeping is off.</summary>
    private void KeepTopOnPhone()
    {
        // On the Downloads page a second account's list has to be told from the first one's.
        var handle = CollectionId == TopCollectionId ? null : book.Part.Owner.Handle;
        var title = handle is null ? TopTitle : $"{TopTitle} · {handle}";
        downloads.Sync(KeepsTopDownloaded ? [.. Top.Select(it => it.Song)] : [],
            new DownloadCollection(CollectionId, CollectionKind.Playlist, title));
    }

    /// <summary>A file that cannot be read is put aside and counts as lost.</summary>
    private ListeningBook? Load()
    {
        if (file is null || !File.Exists(file)) return null;
        try
        {
            var saved = JsonSerializer.Deserialize(File.ReadAllBytes(file), ListeningJson.Default.SavedListening)
                ?? throw new JsonException("Empty.");
            return new ListeningBook(Read(saved.Part), [.. saved.Others.Select(Read)]);
        }
        catch (Exception e) when (e is JsonException or NotSupportedException or ArgumentException
            or IOException or UnauthorizedAccessException)
        {
            // It could not be moved: then it must not be written over.
            if (!SafeFile.PutAside(file)) file = null;
            return null;
        }

        static ListeningPart Read(SavedPart? part)
        {
            if (part is null || part.Listens.Any(it => it is null) || part.KeptOut.Any(it => it is null))
                throw new JsonException("A part is incomplete.");
            return new ListeningPart(part.Id, part.Owner, part.Listens, part.KeptOut.ToHashSet(), ReadShared(part.Shared));
        }
    }

    /// <summary>What cannot be read here is read from the account again; it must never cost the counts.</summary>
    private static SharedTop ReadShared(JsonElement? saved)
    {
        try
        {
            if (saved?.Deserialize(ListeningJson.Default.SharedTop) is { Device.Length: > 0 } shared
                && !shared.Ours.Contains(null!) && !shared.Named.Contains(null!) && !shared.Songs.Values.Contains(null!)
                && shared.Others.All(it => it is not null && !it.Songs.Contains(null!) && !it.Out.Contains(null!))) return shared;
        }
        catch (Exception e) when (e is JsonException or NotSupportedException or ArgumentException or InvalidOperationException)
        {
            // Damaged, or written by a later version.
        }
        return SharedTop.New();
    }

    private void Save()
    {
        if (file is null) return;
        static SavedPart Write(ListeningPart part) => new(part.Id, part.Owner, [.. part.Listens], [.. part.KeptOut],
            JsonSerializer.SerializeToElement(part.Shared, ListeningJson.Default.SharedTop));
        var saved = new SavedListening(Write(book.Part), [.. book.Others.Select(Write)]);
        // A write that fails is made good by the next play.
        SafeFile.TryWrite(file, JsonSerializer.Serialize(saved, ListeningJson.Default.SavedListening));
    }
}

internal sealed record SavedPart(
    string Id, ListeningOwner Owner, List<Listen> Listens, List<string> KeptOut, JsonElement? Shared = null);

internal sealed record SavedListening(SavedPart Part, List<SavedPart> Others);

[JsonSourceGenerationOptions(PropertyNamingPolicy = JsonKnownNamingPolicy.CamelCase, UseStringEnumConverter = true,
    AllowOutOfOrderMetadataProperties = true, RespectNullableAnnotations = true, RespectRequiredConstructorParameters = true)]
[JsonSerializable(typeof(SavedListening))]
[JsonSerializable(typeof(SharedTop))]
internal sealed partial class ListeningJson : JsonSerializerContext;
