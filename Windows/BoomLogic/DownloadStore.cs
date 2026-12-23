using System.Text.Json;
using System.Text.Json.Serialization;
using BoomBoom.Core;

[assembly: System.Runtime.CompilerServices.InternalsVisibleTo("BoomLogic.Tests")]

namespace BoomBoom.Logic;

/// <summary>One song the listener asked to keep on this computer.</summary>
/// <param name="Bytes">The file's size once downloaded, 0 before.</param>
/// <param name="Quality">"Opus 270 kbps", once downloaded.</param>
/// <param name="AddedAt">Milliseconds since 1970.</param>
/// <param name="IsStandalone">Downloaded by itself: it then stays when an album or playlist holding it is removed.</param>
public sealed record DownloadItem(
    Song Song, DownloadItem.Status State, long AddedAt, long Bytes = 0, string? Quality = null, bool IsStandalone = false)
{
    [JsonPolymorphic(TypeDiscriminatorPropertyName = "type")]
    [JsonDerivedType(typeof(Waiting), "waiting")]
    [JsonDerivedType(typeof(Downloading), "downloading")]
    [JsonDerivedType(typeof(Downloaded), "downloaded")]
    [JsonDerivedType(typeof(Failed), "failed")]
    public abstract record Status
    {
        public sealed record Waiting : Status;
        /// <param name="Fraction">How much of it is here, 0 to 1.</param>
        public sealed record Downloading(double Fraction) : Status;
        public sealed record Downloaded : Status;
        /// <param name="Message">For the listener.</param>
        public sealed record Failed(string Message) : Status;
    }

    [JsonIgnore] public string Id => Song.VideoId;
    [JsonIgnore] public bool IsDownloaded => State is Status.Downloaded;
}

public enum CollectionKind { Album, Playlist }

/// <summary>An album or playlist the listener downloaded as a whole.</summary>
public sealed record DownloadCollection(
    string Id,
    CollectionKind Kind,
    string Title,
    string? Subtitle = null,
    Artwork? Artwork = null,
    IReadOnlyList<string>? SongIds = null,
    long AddedAt = 0)
{
    public Artwork Artwork { get; init; } = Artwork ?? Artwork.Empty;
    public IReadOnlyList<string> SongIds { get; init => field = ValueList.Of(value); } = ValueList.Of(SongIds);
}

public sealed record CollectionProgress(int Downloaded, int Total);

public abstract record DownloadEvent(string VideoId)
{
    public sealed record Progress(string VideoId, double Fraction) : DownloadEvent(VideoId);
    public sealed record Finished(string VideoId, long Bytes, string? Quality) : DownloadEvent(VideoId);
    public sealed record Failed(string VideoId, string Message) : DownloadEvent(VideoId);
}

/// <summary>The fetching and the files behind <see cref="DownloadStore"/>. It reports on the store's thread.</summary>
public interface IDownloadBackend
{
    Action<DownloadEvent>? OnDownloadEvent { get; set; }

    /// <summary>Queues songs to be kept, in this order. Ones already here answer Finished at once.</summary>
    void StartDownloads(IReadOnlyList<string> videoIds);

    /// <summary>Removes kept songs, and stops fetching them.</summary>
    void RemoveDownloads(IReadOnlyList<string> videoIds);

    bool IsMeteredAllowed { get; set; }

    /// <summary>True while downloads are held back because the connection is metered and that is not allowed.</summary>
    bool IsWaitingForUnmetered { get; }

    Action? OnDownloadHoldChange { get; set; }
}

/// <param name="Items">Every song asked for, newest first.</param>
/// <param name="Collections">Albums and playlists downloaded as a whole, newest first.</param>
public sealed record DownloadsState(
    IReadOnlyList<DownloadItem>? Items = null,
    IReadOnlyList<DownloadCollection>? Collections = null,
    bool IsWaitingForUnmetered = false,
    bool IsMeteredAllowed = false)
{
    public IReadOnlyList<DownloadItem> Items { get; init => field = ValueList.Of(value); } = ValueList.Of(Items);
    public IReadOnlyList<DownloadCollection> Collections { get; init => field = ValueList.Of(value); } =
        ValueList.Of(Collections);

    public DownloadItem.Status? StateOf(string videoId) => Items.FirstOrDefault(i => i.Id == videoId)?.State;
    public IReadOnlyList<DownloadItem> Downloaded => [.. Items.Where(i => i.IsDownloaded)];
    public long TotalBytes => Items.Sum(i => i.IsDownloaded ? i.Bytes : 0);
    public int PendingCount => Items.Count(i => i.State is DownloadItem.Status.Waiting or DownloadItem.Status.Downloading);
    public int FailedCount => Items.Count(i => i.State is DownloadItem.Status.Failed);

    public IReadOnlyList<DownloadItem> SongsOf(string collectionId) =>
        Collections.FirstOrDefault(c => c.Id == collectionId) is { } collection
            ? [.. collection.SongIds.Select(id => Items.FirstOrDefault(i => i.Id == id)).OfType<DownloadItem>()]
            : [];

    public CollectionProgress ProgressOf(string collectionId)
    {
        var songs = SongsOf(collectionId);
        return new(songs.Count(s => s.IsDownloaded), songs.Count);
    }

    public long BytesOf(string collectionId) => SongsOf(collectionId).Sum(s => s.IsDownloaded ? s.Bytes : 0);
}

internal sealed record DownloadIndex(List<DownloadItem>? Items = null, List<DownloadCollection>? Collections = null);

[JsonSourceGenerationOptions(
    PropertyNamingPolicy = JsonKnownNamingPolicy.CamelCase,
    AllowOutOfOrderMetadataProperties = true,
    UseStringEnumConverter = true,
    RespectNullableAnnotations = true,
    RespectRequiredConstructorParameters = true)]
[JsonSerializable(typeof(DownloadIndex))]
internal sealed partial class DownloadJson : JsonSerializerContext;

/// <summary>
/// The listener's downloads: songs, albums and playlists kept on this computer until the listener removes them.
/// The queue is remembered and carries on the next time the app is open.
/// </summary>
public sealed class DownloadStore
{
    private const string MeteredKey = "downloads.mobileData";

    private readonly IDownloadBackend? backend;
    private readonly IKeyValueStore storage;
    private readonly TimeProvider time;
    private readonly string? indexFile;
    private readonly HashSet<string> syncedCollections = [];
    private CancellationTokenSource? pendingSave;

    /// <param name="backend">Null for previews: songs then "download" instantly, in memory.</param>
    /// <param name="indexFile">Where the list is kept between launches. Null keeps it in memory only.</param>
    public DownloadStore(IDownloadBackend? backend, IKeyValueStore storage, string? indexFile = null, TimeProvider? time = null)
    {
        this.backend = backend;
        this.storage = storage;
        this.time = time ?? TimeProvider.System;
        this.indexFile = indexFile;
        var state = new DownloadsState(IsMeteredAllowed: storage.GetBoolean(MeteredKey) ?? false);
        if (indexFile is not null && File.Exists(indexFile))
        {
            try
            {
                var index = JsonSerializer.Deserialize(File.ReadAllBytes(indexFile), DownloadJson.Default.DownloadIndex)
                    ?? throw new JsonException("Empty.");
                state = state with
                {
                    // What was arriving when the app last closed starts over from what is in hand.
                    Items = [.. (index.Items ?? []).Where(i => i is not null).Select(i =>
                        i.State is DownloadItem.Status.Downloading ? i with { State = new DownloadItem.Status.Waiting() } : i)],
                    Collections = [.. (index.Collections ?? []).Where(c => c is not null)],
                };
            }
            catch (Exception e) when (e is JsonException or NotSupportedException or ArgumentException
                or IOException or UnauthorizedAccessException)
            {
                if (!SafeFile.PutAside(indexFile)) this.indexFile = null;
            }
        }
        State = new(state);
        if (backend is null) return;
        backend.IsMeteredAllowed = IsMeteredAllowed;
        backend.OnDownloadEvent = Handle;
        backend.OnDownloadHoldChange = RefreshHold;
        // Kept songs are confirmed against the files (one may have been lost), and the rest carries on.
        string[] known =
        [
            .. Items.Where(i => i.IsDownloaded).Select(i => i.Id),
            .. Items.Where(i => i.State is DownloadItem.Status.Waiting).Select(i => i.Id),
        ];
        if (known.Length > 0) backend.StartDownloads(known);
        RefreshHold();
    }

    public Observable<DownloadsState> State { get; }

    public IReadOnlyList<DownloadItem> Items => State.Value.Items;
    public IReadOnlyList<DownloadCollection> Collections => State.Value.Collections;
    public bool IsWaitingForUnmetered => State.Value.IsWaitingForUnmetered;
    public IReadOnlyList<DownloadItem> Downloaded => State.Value.Downloaded;
    public long TotalBytes => State.Value.TotalBytes;
    public int PendingCount => State.Value.PendingCount;
    public int FailedCount => State.Value.FailedCount;

    /// <summary>Whether to download over a metered connection too. Off until the listener switches it on.</summary>
    public bool IsMeteredAllowed
    {
        get => State.Value.IsMeteredAllowed;
        set
        {
            if (value == IsMeteredAllowed) return;
            State.Value = State.Value with { IsMeteredAllowed = value };
            storage.Set(MeteredKey, value);
            if (backend is not null) backend.IsMeteredAllowed = value;
            RefreshHold();
        }
    }

    public DownloadItem.Status? StateOf(string videoId) => State.Value.StateOf(videoId);
    public IReadOnlyList<DownloadItem> SongsOf(string collectionId) => State.Value.SongsOf(collectionId);
    public CollectionProgress ProgressOf(string collectionId) => State.Value.ProgressOf(collectionId);
    public long BytesOf(string collectionId) => State.Value.BytesOf(collectionId);
    public bool IsStandalone(string videoId) => Items.FirstOrDefault(i => i.Id == videoId)?.IsStandalone ?? false;

    public void Download(Song song) => Add([song], standalone: true);

    /// <summary>Keeps an album or a playlist. Downloading it again adds songs that have joined it since.</summary>
    public void Download(IReadOnlyList<Song> songs, DownloadCollection collection)
    {
        List<Song> playable = [.. songs.Where(s => s.IsAvailable)];
        Hold(playable, collection);
        Add(playable, standalone: false);
    }

    /// <summary>
    /// Makes a kept album or playlist hold exactly these songs. Songs new to it are fetched; songs that left it are
    /// removed, unless kept on their own or elsewhere. A failed song is tried again only by the first sync after the
    /// start, or a list that changes with every play would fetch it after every song.
    /// </summary>
    public void Sync(IReadOnlyList<Song> songs, DownloadCollection collection)
    {
        List<Song> playable = [.. songs.Where(s => s.IsAvailable)];
        var isFirst = syncedCollections.Add(collection.Id);
        if (playable.Count == 0)
        {
            RemoveCollection(collection.Id);
            return;
        }
        string[] wanted = [.. playable.Select(s => s.VideoId)];
        var before = Collections.FirstOrDefault(c => c.Id == collection.Id)?.SongIds;
        if (!isFirst && before is not null && before.SequenceEqual(wanted)) return;
        Hold(playable, collection);
        Add(isFirst ? playable : [.. playable.Where(s => before?.Contains(s.VideoId) != true)], standalone: false);
        Remove([.. (before ?? []).Except(wanted).Except(HeldBesides(collection.Id))]);
    }

    public void RetryFailed()
    {
        string[] again = [.. Items.Where(i => i.State is DownloadItem.Status.Failed).Select(i => i.Id)];
        if (again.Length == 0) return;
        State.Value = State.Value with
        {
            Items = [.. Items.Select(i =>
                i.State is DownloadItem.Status.Failed ? i with { State = new DownloadItem.Status.Waiting() } : i)],
        };
        Save();
        backend?.StartDownloads(again);
        RefreshHold();
    }

    /// <summary>Screens call ListeningStore instead, which also keeps a removed top song from coming back.</summary>
    internal void Remove(IReadOnlyCollection<string> videoIds)
    {
        if (videoIds.Count == 0) return;
        var gone = videoIds.ToHashSet();
        State.Value = State.Value with
        {
            Items = [.. Items.Where(i => !gone.Contains(i.Id))],
            Collections = [.. Collections
                .Select(c => c with { SongIds = [.. c.SongIds.Where(id => !gone.Contains(id))] })
                .Where(c => c.SongIds.Count > 0)],
        };
        backend?.RemoveDownloads([.. gone]);
        Save();
        RefreshHold();
    }

    /// <summary>Its songs go too, except ones also downloaded on their own or in another album or playlist.</summary>
    public void RemoveCollection(string collectionId)
    {
        if (Collections.FirstOrDefault(c => c.Id == collectionId) is not { } gone) return;
        string[] orphans = [.. gone.SongIds.Except(HeldBesides(collectionId))];
        State.Value = State.Value with { Collections = [.. Collections.Where(c => c.Id != collectionId)] };
        if (orphans.Length == 0) Save();
        else Remove(orphans);
    }

    public void RemoveAll()
    {
        string[] all = [.. Items.Select(i => i.Id)];
        State.Value = State.Value with { Collections = [] };
        Remove(all);
        Save();
    }

    /// <summary>Writes the list now. Before the app goes away.</summary>
    public void SaveNow()
    {
        pendingSave?.Cancel();
        if (indexFile is null) return;
        var index = new DownloadIndex([.. Items], [.. Collections]);
        // A write that fails is made good by the next change.
        SafeFile.TryWrite(indexFile, JsonSerializer.Serialize(index, DownloadJson.Default.DownloadIndex));
    }

    private IEnumerable<string> HeldBesides(string collectionId) =>
        Collections.Where(c => c.Id != collectionId).SelectMany(c => c.SongIds)
            .Concat(Items.Where(i => i.IsStandalone).Select(i => i.Id));

    private void Hold(List<Song> playable, DownloadCollection collection)
    {
        var existing = Collections.FirstOrDefault(c => c.Id == collection.Id);
        var entry = collection with
        {
            SongIds = [.. playable.Select(s => s.VideoId)],
            AddedAt = existing?.AddedAt ?? (collection.AddedAt != 0 ? collection.AddedAt : time.Now()),
        };
        State.Value = State.Value with
        {
            Collections = existing is null
                ? [entry, .. Collections]
                : [.. Collections.Select(c => c.Id == entry.Id ? entry : c)],
        };
    }

    private void Add(IReadOnlyList<Song> songs, bool standalone)
    {
        var started = new List<string>();
        // Newest first in the list, while the songs of one request keep their own order.
        var fresh = new List<DownloadItem>();
        List<DownloadItem> list = [.. Items];
        foreach (var song in songs.Where(s => s.IsAvailable))
        {
            var index = list.FindIndex(i => i.Id == song.VideoId);
            if (index >= 0)
            {
                if (standalone) list[index] = list[index] with { IsStandalone = true };
                if (list[index].State is not DownloadItem.Status.Failed) continue;
                list[index] = list[index] with { State = new DownloadItem.Status.Waiting() };
                started.Add(song.VideoId);
            }
            else if (fresh.All(i => i.Id != song.VideoId))
            {
                fresh.Add(new DownloadItem(song, new DownloadItem.Status.Waiting(), time.Now(), IsStandalone: standalone));
                started.Add(song.VideoId);
            }
        }
        State.Value = State.Value with { Items = [.. fresh, .. list] };
        Save();
        if (started.Count == 0) return;
        if (backend is not null) backend.StartDownloads(started);
        else foreach (var id in started) Handle(new DownloadEvent.Finished(id, 6_400_000, "Opus 256 kbps"));
        RefreshHold();
    }

    private void Handle(DownloadEvent happened)
    {
        List<DownloadItem> list = [.. Items];
        var index = list.FindIndex(i => i.Id == happened.VideoId);
        if (index < 0) return;
        var item = list[index];
        switch (happened)
        {
            case DownloadEvent.Progress progress:
                if (item.IsDownloaded) return;
                list[index] = item with { State = new DownloadItem.Status.Downloading(progress.Fraction) };
                break;
            case DownloadEvent.Finished done:
                list[index] = item with
                {
                    State = new DownloadItem.Status.Downloaded(), Bytes = done.Bytes, Quality = done.Quality ?? item.Quality,
                };
                break;
            case DownloadEvent.Failed failed:
                list[index] = item with { State = new DownloadItem.Status.Failed(failed.Message), Bytes = 0 };
                break;
        }
        State.Value = State.Value with { Items = list };
        if (happened is not DownloadEvent.Progress) Save();
        RefreshHold();
    }

    private void RefreshHold() => State.Value = State.Value with
    {
        IsWaitingForUnmetered = backend?.IsWaitingForUnmetered == true && PendingCount > 0,
    };

    /// <summary>Writes the list a moment from now: events come in bursts.</summary>
    private void Save()
    {
        if (indexFile is null) return;
        pendingSave?.Cancel();
        pendingSave = new CancellationTokenSource();
        _ = SaveLaterAsync(pendingSave.Token);
    }

    private async Task SaveLaterAsync(CancellationToken cancel)
    {
        try
        {
            await Task.Delay(TimeSpan.FromMilliseconds(300), time, cancel);
        }
        catch (OperationCanceledException)
        {
            return;
        }
        SaveNow();
    }
}
