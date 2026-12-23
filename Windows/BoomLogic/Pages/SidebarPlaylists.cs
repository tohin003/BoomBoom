using BoomBoom.Core;

namespace BoomBoom.Logic.Pages;

/// <summary>The listener's own playlists in the sidebar: the active account's, never another's.</summary>
public sealed class SidebarPlaylists(IMusicApi api)
{
    private readonly RequestSlot request = new();
    private int account;

    public Observable<IReadOnlyList<PlaylistItem>> State { get; } = new(ValueList.Of<PlaylistItem>([]));

    /// <param name="revision">The session's revision: another one drops the list at once.</param>
    public Task LoadAsync(bool isSignedIn, int revision)
    {
        if (revision != account || !isSignedIn) State.Value = ValueList.Of<PlaylistItem>([]);
        account = revision;
        if (!isSignedIn)
        {
            request.Cancel();
            return Task.CompletedTask;
        }
        // Not read: the list stays as it was, and the next change of the account or of a playlist asks again.
        return request.StartAsync(cancel => api.OwnPlaylistsAsync(cancel), items => State.Value = ValueList.Of(items), _ => { });
    }
}
