using BoomBoom.Core;

namespace BoomBoom.Logic.Pages;

/// <summary>
/// What the listener liked or put into the library from a row or a menu since the lists on screen were loaded. Shown at
/// once, sent in the order of the clicks; when the newest change of a song is refused, what was there before shows again.
/// </summary>
public sealed class SongChanges(AppServices services)
{
    /// <param name="Session">The session's revision: another account has its own likes and library.</param>
    private sealed record Key(string VideoId, int Session);

    private readonly Dictionary<Key, LikeStatus> likes = [];
    private readonly Dictionary<Key, bool> library = [];
    private readonly Dictionary<object, Task> newest = [];

    private Key KeyOf(Song song) => new(song.VideoId, services.Session.Revision);

    public LikeStatus LikeOf(Song song) => services.Player.Current?.VideoId == song.VideoId
        ? services.Player.LikeStatus
        : likes.TryGetValue(KeyOf(song), out var changed) ? changed : song.LikeStatus ?? LikeStatus.Indifferent;

    public void SetLike(Song song, LikeStatus status)
    {
        var key = KeyOf(song);
        var before = LikeOf(song);
        likes[key] = status;
        if (services.Player.Current?.VideoId == song.VideoId) services.Player.SetLike(status);
        else Send(("like", key), () => services.Api.RateAsync(song.VideoId, status), () => likes[key] = before);
    }

    /// <summary>Null when the song's listing did not say how to switch it, or nobody is signed in.</summary>
    public bool? IsInLibrary(Song song)
    {
        if (song.LibraryTokens is not { } tokens || !services.Session.IsSignedIn) return null;
        var isIn = library.TryGetValue(KeyOf(song), out var changed) ? changed : tokens.IsInLibrary;
        return (isIn ? tokens.Remove : tokens.Add) is null ? null : isIn;
    }

    public void SwitchLibrary(Song song)
    {
        if (IsInLibrary(song) is not { } isIn) return;
        var key = KeyOf(song);
        var token = isIn ? song.LibraryTokens!.Remove! : song.LibraryTokens!.Add!;
        library[key] = !isIn;
        Send(("library", key), () => services.Api.SendLibraryFeedbackAsync(token), () => library[key] = isIn);
    }

    private void Send(object key, Func<Task> request, Action undo)
    {
        var before = newest.GetValueOrDefault(key);
        Task? own = null;
        own = SendAsync();
        if (!own.IsCompleted) newest[key] = own;

        async Task SendAsync()
        {
            // Lets the line above note this request before it can be done.
            await Task.Yield();
            if (before is not null) await before;
            try
            {
                await request();
            }
            catch (Exception)
            {
                if (newest.GetValueOrDefault(key) == own) undo();
            }
            if (newest.GetValueOrDefault(key) == own) newest.Remove(key);
        }
    }
}
