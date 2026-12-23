using System.Runtime.CompilerServices;
using BoomBoom.Core;

namespace BoomBoom.Logic.Pages;

/// <summary>What was changed in the listener's own playlists since the lists on screen were loaded.</summary>
/// <param name="Deleted">Playlists (plain ids) gone, or on their way out.</param>
/// <param name="Titles">New names by plain id, shown at once.</param>
/// <param name="Removed">Songs taken out of a playlist, as <see cref="PlaylistEditing.KeyOf"/>.</param>
/// <param name="Saved">Goes up when the service holds something new (a new playlist, more songs): lists read again.</param>
public sealed record PlaylistEdits(
    IReadOnlySet<string> Deleted, IReadOnlyDictionary<string, string> Titles, IReadOnlySet<string> Removed, int Saved);

/// <summary>
/// The one place the listener's own playlists are changed, shared by the dialogs, the pages and the sidebar. A change is
/// shown at once, sent in the order it was made, and taken back (with a note) when the service refuses it.
/// </summary>
public sealed class PlaylistEditing
{
    private static readonly ConditionalWeakTable<AppServices, PlaylistEditing> All = [];

    private readonly AppServices services;
    /// <summary>The last request of each playlist, so that two quick changes keep their order.</summary>
    private readonly Dictionary<string, Task> last = [];
    /// <summary>The newest rename of each playlist: only its refusal changes the name on screen.</summary>
    private readonly Dictionary<string, object> newestTitle = [];
    private readonly Dictionary<string, int> savedIn = [];

    private PlaylistEditing(AppServices services) => this.services = services;

    public static PlaylistEditing Of(AppServices services) => All.GetValue(services, it => new PlaylistEditing(it));

    public Observable<PlaylistEdits> State { get; } =
        new(new PlaylistEdits(new HashSet<string>(), new Dictionary<string, string>(), new HashSet<string>(), 0));

    public static string KeyOf(string playlistId, Song song) =>
        $"{PlaylistIndex.Plain(playlistId)}|{song.VideoId}|{song.SetVideoId}";

    /// <summary>The playlist's name as it should read now.</summary>
    public string Title(PlaylistItem playlist) =>
        State.Value.Titles.GetValueOrDefault(PlaylistIndex.Plain(playlist.Id), playlist.Title);

    public bool IsDeleted(string id) => State.Value.Deleted.Contains(PlaylistIndex.Plain(id));

    /// <summary>The listener's own playlists, every page of them.</summary>
    public Task<IReadOnlyList<PlaylistItem>> OwnAsync() => services.Api.OwnPlaylistsAsync();

    /// <summary>Throws what the service threw: the dialog keeps what was typed and says it.</summary>
    public async Task<string> CreateAsync(string title, string description, PlaylistPrivacy privacy, IReadOnlyList<string> videoIds)
    {
        var id = await services.Api.CreatePlaylistAsync(title, description, privacy, videoIds);
        if (videoIds.Count > 0) services.Playlists.NoteAdded(videoIds, id);
        Saved(id);
        return id;
    }

    /// <summary>Adds the songs the playlist does not hold yet; returns how many. Throws what the service threw.</summary>
    public async Task<int> SaveAsync(string playlistId, IReadOnlyList<Song> songs)
    {
        var id = PlaylistIndex.Plain(playlistId);
        var sent = await InOrderAsync(id, () => services.Api.AddMissingAsync([.. songs.Select(it => it.VideoId)], id));
        services.Playlists.NoteAdded(sent, id);
        if (sent.Count > 0) Saved(id);
        return sent.Count;
    }

    /// <summary>Null leaves that part as it is.</summary>
    public Task EditAsync(PlaylistItem playlist, string? title, string? description, PlaylistPrivacy? privacy, Action<string> notify)
    {
        var id = PlaylistIndex.Plain(playlist.Id);
        var before = State.Value.Titles.GetValueOrDefault(id);
        var mine = new object();
        if (title is not null)
        {
            newestTitle[id] = mine;
            Name(id, title);
        }
        return SendAsync(id, () => services.Api.EditPlaylistAsync(id, title, description, privacy), () => Saved(id), () =>
        {
            if (title is not null && newestTitle[id] == mine) Name(id, before);
            notify($"Couldn't save your changes to “{before ?? playlist.Title}”.");
        });
    }

    public Task DeleteAsync(PlaylistItem playlist, Action<string> notify)
    {
        var id = PlaylistIndex.Plain(playlist.Id);
        if (State.Value.Deleted.Contains(id)) return Task.CompletedTask;
        State.Value = State.Value with { Deleted = State.Value.Deleted.Append(id).ToHashSet() };
        return SendAsync(id, () => services.Api.DeletePlaylistAsync(id), () => _ = services.Playlists.RefreshAsync(), () =>
        {
            State.Value = State.Value with { Deleted = State.Value.Deleted.Where(it => it != id).ToHashSet() };
            notify($"Couldn't delete “{Title(playlist)}”. The playlist is still in your library.");
        });
    }

    /// <summary>The songs need their SetVideoId, which only the listener's own playlists give.</summary>
    public Task RemoveAsync(string playlistId, IReadOnlyList<Song> songs, Action<string> notify)
    {
        var id = PlaylistIndex.Plain(playlistId);
        IReadOnlyList<Song> going = [.. songs.Where(it => it.SetVideoId is not null && !State.Value.Removed.Contains(KeyOf(id, it)))];
        if (going.Count == 0) return Task.CompletedTask;
        var keys = going.Select(it => KeyOf(id, it)).ToHashSet();
        State.Value = State.Value with { Removed = State.Value.Removed.Concat(keys).ToHashSet() };
        return SendAsync(id, () => services.Api.RemoveFromPlaylistAsync(id, going), () => _ = services.Playlists.RefreshAsync(), () =>
        {
            State.Value = State.Value with { Removed = State.Value.Removed.Where(it => !keys.Contains(it)).ToHashSet() };
            notify(going.Count == 1 ? $"“{going[0].Title}” is still in the playlist." : $"{going.Count} songs are still in the playlist.");
        });
    }

    /// <summary>Goes up when the service holds something new in this playlist: its own page reads it again, no other does.</summary>
    public int SavedIn(string id) => savedIn.GetValueOrDefault(PlaylistIndex.Plain(id));

    private void Saved(string id)
    {
        savedIn[PlaylistIndex.Plain(id)] = SavedIn(id) + 1;
        Saved();
    }

    private void Saved() => State.Value = State.Value with { Saved = State.Value.Saved + 1 };

    private void Name(string id, string? title)
    {
        var titles = State.Value.Titles.ToDictionary();
        if (title is null) titles.Remove(id);
        else titles[id] = title;
        State.Value = State.Value with { Titles = titles };
    }

    private Task SendAsync(string id, Func<Task> request, Action done, Action refused) => InOrderAsync(id, async () =>
    {
        try
        {
            await request();
            done();
        }
        catch (Exception)
        {
            refused();
        }
        return true;
    });

    private Task<T> InOrderAsync<T>(string id, Func<Task<T>> request)
    {
        var before = last.GetValueOrDefault(id);
        var mine = RunAsync();
        last[id] = mine;
        return mine;

        async Task<T> RunAsync()
        {
            // What came before has had its say already, whether it failed or not.
            if (before is not null)
            {
                try
                {
                    await before;
                }
                catch (Exception)
                {
                }
            }
            return await request();
        }
    }
}
