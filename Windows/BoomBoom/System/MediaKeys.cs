using BoomBoom.Core;
using BoomBoom.Logic;
using BoomBoom.UI;
using Microsoft.UI.Dispatching;
using Windows.Media;
using Windows.Storage.Streams;

namespace BoomBoom;

/// <summary>
/// The song in Windows' own media controls (above the volume, on the lock screen), and the media keys of keyboards and
/// headphones. It is the player's one <c>OnChange</c> listener.
/// </summary>
internal sealed class MediaKeys : IDisposable
{
    private sealed record Shown(string VideoId, string Title, string Artist, string Album, string? Cover);

    private const int CoverPixels = 544;

    /// <summary>Windows counts on by itself for a while, and wants to be put right about this often.</summary>
    private static readonly TimeSpan BetweenPositions = TimeSpan.FromSeconds(5);

    private readonly DispatcherQueue ui = DispatcherQueue.GetForCurrentThread();
    private readonly SystemMediaTransportControls controls;
    private readonly PlayerStore player;
    private readonly DispatcherQueueTimer timer;
    private Shown? shown;
    private bool isEnded;

    public MediaKeys(nint window, PlayerStore player)
    {
        this.player = player;
        controls = SystemMediaTransportControlsInterop.GetForWindow(window);
        controls.IsPlayEnabled = controls.IsPauseEnabled = controls.IsStopEnabled = true;
        controls.ButtonPressed += Pressed;
        controls.PlaybackPositionChangeRequested += PlaceAsked;
        timer = ui.CreateTimer();
        timer.Interval = BetweenPositions;
        timer.Tick += (_, _) => Guarded(ShowPosition);
        player.OnChange = _ => Guarded(Show);
        Show();
    }

    public void Dispose()
    {
        isEnded = true;
        player.OnChange = null;
        timer.Stop();
        controls.ButtonPressed -= Pressed;
        controls.PlaybackPositionChangeRequested -= PlaceAsked;
        controls.IsEnabled = false;
    }

    // Both come on a thread of Windows' own.
    private void Pressed(SystemMediaTransportControls sender, SystemMediaTransportControlsButtonPressedEventArgs press)
    {
        var button = press.Button;
        ui.TryEnqueue(() => Guarded(() => Do(button)));
    }

    private void PlaceAsked(SystemMediaTransportControls sender, PlaybackPositionChangeRequestedEventArgs asked)
    {
        var seconds = asked.RequestedPlaybackPosition.TotalSeconds;
        ui.TryEnqueue(() => Guarded(() => player.Seek(seconds)));
    }

    private void Do(SystemMediaTransportControlsButton button)
    {
        Trace.Write($"media key {button}");
        switch (button)
        {
            case SystemMediaTransportControlsButton.Play when !player.IsPlayingOrAboutTo:
            case SystemMediaTransportControlsButton.Pause or SystemMediaTransportControlsButton.Stop when player.IsPlayingOrAboutTo:
                player.TogglePlayPause();
                break;
            case SystemMediaTransportControlsButton.Next:
                player.Next();
                break;
            case SystemMediaTransportControlsButton.Previous:
                player.Previous();
                break;
        }
    }

    private void Show()
    {
        var song = player.Current;
        controls.IsEnabled = song is not null;
        controls.IsNextEnabled = player.HasNext;
        controls.IsPreviousEnabled = song is not null;
        if (song is null) shown = null;
        else Show(song);
        controls.PlaybackStatus = song is null ? MediaPlaybackStatus.Closed
            : player.IsPlayingOrAboutTo ? MediaPlaybackStatus.Playing : MediaPlaybackStatus.Paused;
        ShowPosition();
        if (player.Status is PlaybackStatus.Playing) timer.Start();
        else timer.Stop();
    }

    private void Show(Song song)
    {
        var next = new Shown(song.VideoId, song.Title, song.ArtistLine, song.Album?.Name ?? "", song.Artwork.Url(CoverPixels));
        if (next == shown) return;
        shown = next;
        var display = controls.DisplayUpdater;
        display.ClearAll();
        display.Type = MediaPlaybackType.Music;
        display.MusicProperties.Title = next.Title;
        display.MusicProperties.Artist = next.Artist;
        display.MusicProperties.AlbumTitle = next.Album;
        if (Uri.TryCreate(next.Cover, UriKind.Absolute, out var cover) && cover.Scheme == Uri.UriSchemeHttps)
            display.Thumbnail = RandomAccessStreamReference.CreateFromUri(cover);
        display.Update();
    }

    private void ShowPosition()
    {
        if (player.Current is null) return;
        var clock = player.Clock.State.Value;
        var end = TimeSpan.FromSeconds(Math.Max(0, clock.Duration));
        controls.UpdateTimelineProperties(new SystemMediaTransportControlsTimelineProperties
        {
            StartTime = TimeSpan.Zero,
            MinSeekTime = TimeSpan.Zero,
            Position = TimeSpan.FromSeconds(Math.Clamp(clock.Position, 0, end.TotalSeconds)),
            MaxSeekTime = end,
            EndTime = end,
        });
    }

    /// <summary>Windows' controls may refuse a call (their service was started again): never a reason for the music to stop.</summary>
    private void Guarded(Action work)
    {
        if (isEnded) return;
        try
        {
            work();
        }
        catch (Exception error)
        {
            Trace.Fault("the media controls", error);
        }
    }
}
