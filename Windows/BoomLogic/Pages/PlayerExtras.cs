using System.Runtime.CompilerServices;
using BoomBoom.Core;

namespace BoomBoom.Logic.Pages;

/// <param name="VideoId">The song this is about: an answer for an earlier song is never shown.</param>
public sealed record Extra<T>(string? VideoId, LoadState<T> Load);

/// <summary>
/// The playing song's lyrics and related music. One for each player, so the side panel and Now Playing never fetch the
/// same thing twice.
/// </summary>
public sealed class PlayerExtras
{
    private static readonly ConditionalWeakTable<PlayerStore, PlayerExtras> Known = [];
    private readonly PlayerStore player;
    private readonly RequestSlot lyricsRequest = new();
    private readonly RequestSlot relatedRequest = new();

    private PlayerExtras(PlayerStore player) => this.player = player;

    public static PlayerExtras For(PlayerStore player) => Known.GetValue(player, it => new PlayerExtras(it));

    public Observable<Extra<Lyrics?>> Lyrics { get; } = new(new(null, new LoadState<Lyrics?>.Loading()));
    public Observable<Extra<IReadOnlyList<Shelf>>> Related { get; } =
        new(new(null, new LoadState<IReadOnlyList<Shelf>>.Loading()));

    /// <summary>Asks for the current song's lyrics, unless they are there or on their way. A failure is asked again.</summary>
    public Task LoadLyricsAsync() => LoadAsync(Lyrics, lyricsRequest, player.LyricsAsync);

    public Task LoadRelatedAsync() => LoadAsync(Related, relatedRequest, player.RelatedAsync);

    private Task LoadAsync<T>(Observable<Extra<T>> state, RequestSlot slot, Func<CancellationToken, Task<T>> fetch)
    {
        if (player.Current?.VideoId is not { } song) return Task.CompletedTask;
        var shown = state.Value;
        if (shown.VideoId == song && shown.Load is not LoadState<T>.Failed && (shown.Load.IsLoaded || slot.IsBusy))
            return Task.CompletedTask;
        state.Value = new(song, new LoadState<T>.Loading());
        return slot.StartAsync(fetch, value => state.Value = new(song, new LoadState<T>.Loaded(value)),
            error => state.Value = new(song, new LoadState<T>.Failed(Loading.UserMessage(error))));
    }
}

public static class NowPlayingSide
{
    /// <summary>
    /// The side shown while the listener has picked none: the lyrics when the song has some, Up next otherwise. Until the
    /// answer is here, the side stays as it was.
    /// </summary>
    public static SidePanel Unpicked(LoadState<Lyrics?> lyrics, SidePanel last) => lyrics switch
    {
        LoadState<Lyrics?>.Loading => last,
        LoadState<Lyrics?>.Loaded { Value.Lines.Count: > 0 } => SidePanel.Lyrics,
        _ => SidePanel.UpNext,
    };
}
