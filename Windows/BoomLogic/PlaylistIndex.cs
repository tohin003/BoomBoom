using System.Text.Json;
using System.Text.Json.Serialization;
using BoomBoom.Core;

namespace BoomBoom.Logic;

/// <summary>
/// Which of the listener's own playlists hold which songs, so that a song already saved can be marked and a second add
/// refused. <see cref="State"/> maps a song id to the ids of the playlists that hold it. It lives on the thread that made it.
/// </summary>
public sealed class PlaylistIndex
{
    private static readonly IReadOnlySet<string> None = new HashSet<string>();

    private readonly IMusicApi api;
    private readonly string? file;

    /// <summary>Goes up with every refresh and every clear: a refresh applies its result only if nothing came after it.</summary>
    private int generation;

    /// <summary>What <see cref="NoteAdded"/> marked since the latest refresh began, which its reads may have missed.</summary>
    private List<(string VideoId, string PlaylistId)> noted = [];

    /// <param name="file">Where what is known is kept between launches. Null keeps it in memory only.</param>
    public PlaylistIndex(IMusicApi api, string? file = null)
    {
        this.api = api;
        this.file = file;
        State = new(Load());
    }

    public Observable<IReadOnlyDictionary<string, IReadOnlySet<string>>> State { get; }

    /// <summary>True when at least one of the listener's own playlists holds the song.</summary>
    public bool IsSaved(string videoId) => PlaylistsHolding(videoId).Count > 0;

    /// <summary>The ids of the listener's own playlists that hold the song.</summary>
    public IReadOnlySet<string> PlaylistsHolding(string videoId) => State.Value.GetValueOrDefault(videoId) ?? None;

    /// <summary>A playlist id without the "VL" that browse ids put in front of it.</summary>
    public static string Plain(string id) => id.StartsWith("VL", StringComparison.Ordinal) ? id[2..] : id;

    /// <summary>Reads the listener's own playlists again.</summary>
    public async Task RefreshAsync(CancellationToken cancel = default)
    {
        var mine = ++generation;
        noted = [];
        var holders = new Dictionary<string, HashSet<string>>();
        var unread = new HashSet<string>();
        try
        {
            foreach (var id in (await api.OwnPlaylistsAsync(cancel)).Select(it => Plain(it.Id)))
            {
                PlaylistContents contents;
                try
                {
                    contents = await api.PlaylistContentsAsync(id, cancel);
                }
                // Signed out is the whole account, not this playlist.
                catch (Exception e) when (e is not (OperationCanceledException or MusicApiException.SignedOut))
                {
                    unread.Add(id);
                    continue;
                }
                // The app's own playlist of My Top 100 is nobody's choice: a song in it is not saved.
                if (!contents.Page.IsEditable || SharedTopText.IsOurs(contents.Page.Description)) continue;
                foreach (var videoId in contents.VideoIds) Mark(holders, videoId, id);
            }
        }
        catch (MusicApiException.SignedOut)
        {
            if (mine == generation) Replace([]);
            return;
        }
        catch (Exception e) when (e is not OperationCanceledException)
        {
            // The list of playlists could not be read in full: what was known stays.
            return;
        }
        if (mine != generation) return;
        // A playlist whose songs could not be read this time keeps what was known of it.
        foreach (var (videoId, playlists) in State.Value)
        {
            foreach (var id in playlists.Where(unread.Contains)) Mark(holders, videoId, id);
        }
        foreach (var (videoId, id) in noted) Mark(holders, videoId, id);
        Replace(holders);
    }

    /// <summary>The app itself just added these songs to a playlist: mark them at once, without waiting for a refresh.</summary>
    public void NoteAdded(IReadOnlyList<string> videoIds, string playlistId)
    {
        var id = Plain(playlistId);
        var holders = State.Value.ToDictionary(it => it.Key, it => it.Value.ToHashSet());
        foreach (var videoId in videoIds)
        {
            Mark(holders, videoId, id);
            noted.Add((videoId, id));
        }
        Replace(holders);
    }

    /// <summary>Forgets everything (the account changed).</summary>
    public void Clear()
    {
        generation += 1;
        noted = [];
        Replace([]);
    }

    private static void Mark(Dictionary<string, HashSet<string>> holders, string videoId, string playlistId)
    {
        if (!holders.TryGetValue(videoId, out var set)) holders[videoId] = set = [];
        set.Add(playlistId);
    }

    private static Dictionary<string, IReadOnlySet<string>> Frozen(Dictionary<string, HashSet<string>> holders) =>
        holders.ToDictionary(it => it.Key, it => (IReadOnlySet<string>)it.Value);

    private Dictionary<string, IReadOnlySet<string>> Load()
    {
        try
        {
            if (file is null || !File.Exists(file)) return [];
            var saved = JsonSerializer.Deserialize(File.ReadAllBytes(file), PlaylistIndexJson.Default.DictionaryStringHashSetString);
            return saved is null || saved.Values.Any(it => it is null) ? [] : Frozen(saved);
        }
        catch (Exception e) when (e is JsonException or IOException or UnauthorizedAccessException)
        {
            // It is read again from the account.
            return [];
        }
    }

    private void Replace(Dictionary<string, HashSet<string>> holders)
    {
        State.Value = Frozen(holders);
        if (file is not null) SafeFile.TryWrite(file, JsonSerializer.Serialize(holders, PlaylistIndexJson.Default.DictionaryStringHashSetString));
    }
}

internal static class OwnPlaylists
{
    private const int MostLibraryPages = 1000;

    /// <summary>
    /// The listener's own playlists (not "Liked music" and the like), each once. Throws unless every page of the list was
    /// read, so that nobody decides on a part of it.
    /// </summary>
    public static async Task<IReadOnlyList<PlaylistItem>> OwnPlaylistsAsync(this IMusicApi api, CancellationToken cancel = default)
    {
        var page = await api.LibraryAsync(LibrarySection.Playlists, cancel);
        List<MusicItem> items = [.. page.Shelves.SelectMany(it => it.Items)];
        var tokens = new HashSet<string>();
        while (page.Continuation is { } token)
        {
            if (!tokens.Add(token) || tokens.Count > MostLibraryPages)
                throw new MusicApiException.Unreadable("library continuation does not end");
            page = await api.BrowseContinuationAsync(token, cancel);
            items.AddRange(page.Shelves.SelectMany(it => it.Items));
        }
        return [.. items.OfType<MusicItem.OfPlaylist>().Select(it => it.Playlist)
            .Where(it => PlaylistIndex.Plain(it.Id).StartsWith("PL", StringComparison.Ordinal))
            .DistinctBy(it => PlaylistIndex.Plain(it.Id))];
    }
}

/// <summary>The text of the playlist the app keeps for My Top 100. Its writing and reading join here with the sharing.</summary>
internal static partial class SharedTopText
{
    private const string Marker = "BoomBoomTop100";

    /// <summary>Whether a playlist with this description is the one the app keeps.</summary>
    public static bool IsOurs(string? description) =>
        description?.Split((char[]?)null, StringSplitOptions.RemoveEmptyEntries).Contains(Marker) == true;
}

[JsonSerializable(typeof(Dictionary<string, HashSet<string>>))]
internal sealed partial class PlaylistIndexJson : JsonSerializerContext;
