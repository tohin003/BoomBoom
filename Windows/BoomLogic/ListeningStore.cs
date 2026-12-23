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
/// Whether the list is the same on all of the listener's devices. On until the listener turns it off here.
/// </param>
/// <param name="TopCollectionId">The kept collection that holds the active account's list.</param>
public sealed record ListeningState(
    IReadOnlyList<Listen> Listens, IReadOnlySet<string> KeptOut, bool KeepsTopDownloaded, bool SharesTop, string TopCollectionId)
{
    /// <summary>
    /// The most played songs that may be in the list, given what is kept (a song the listener downloaded on its own is let
    /// back in). The other devices' records are merged in here once the list is shared.
    /// </summary>
    public IReadOnlyList<Listen> Top(DownloadsState downloads) => ListeningStore.Ranked(
        Listens, KeptOut, downloads.Items.Where(it => it.IsStandalone).Select(it => it.Id).ToHashSet());
}

/// <summary>
/// What the listener plays, counted on this computer, and their most played songs kept on it by themselves once the
/// listener switches that on.
/// <para>One store owns the listening; <see cref="DownloadStore"/> stays the only owner of what is kept. Whenever the top
/// list may have changed, this store makes one kept playlist ("My Top 100") hold exactly that list. Counts and kept-out
/// songs belong to one account; <see cref="Follow"/> changes the part in use. It lives on the thread that made it.</para>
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
            storage.GetBoolean(KeepsTopKey) ?? false, storage.GetBoolean(SharesTopKey) ?? true, book.Part.Id));
        // No counts while the top list is still kept means they were lost: count the kept songs in falling order, the
        // last with 2 plays, so that a first play of a new song cannot take a kept one off because of the loss.
        // A file that was read has lost nothing.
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

    public IReadOnlyList<Listen> Listens => State.Value.Listens;
    public IReadOnlySet<string> KeptOut => State.Value.KeptOut;

    /// <summary>The top list as it stands now.</summary>
    public IReadOnlyList<Listen> Top => State.Value.Top(downloads.State.Value);

    /// <summary>Names the active account's part of the listening, and the collection its songs are kept in.</summary>
    internal string CollectionId => book.Part.Id;

    /// <summary>Whether anything that counts for the list changed since the sharing last read the counts.</summary>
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
        State.Value = State.Value with { Listens = next.Part.Listens, KeptOut = next.Part.KeptOut, TopCollectionId = next.Part.Id };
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
            return new ListeningPart(part.Id, part.Owner, part.Listens, part.KeptOut.ToHashSet());
        }
    }

    private void Save()
    {
        if (file is null) return;
        static SavedPart Write(ListeningPart part) => new(part.Id, part.Owner, [.. part.Listens], [.. part.KeptOut]);
        var saved = new SavedListening(Write(book.Part), [.. book.Others.Select(Write)]);
        // A write that fails is made good by the next play.
        SafeFile.TryWrite(file, JsonSerializer.Serialize(saved, ListeningJson.Default.SavedListening));
    }
}

internal sealed record SavedPart(string Id, ListeningOwner Owner, List<Listen> Listens, List<string> KeptOut);

internal sealed record SavedListening(SavedPart Part, List<SavedPart> Others);

[JsonSourceGenerationOptions(PropertyNamingPolicy = JsonKnownNamingPolicy.CamelCase, UseStringEnumConverter = true,
    AllowOutOfOrderMetadataProperties = true, RespectNullableAnnotations = true, RespectRequiredConstructorParameters = true)]
[JsonSerializable(typeof(SavedListening))]
internal sealed partial class ListeningJson : JsonSerializerContext;
