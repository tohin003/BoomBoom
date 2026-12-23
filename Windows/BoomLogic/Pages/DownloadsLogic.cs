using System.Globalization;
using BoomBoom.Core;

namespace BoomBoom.Logic.Pages;

/// <summary>The order of the downloaded songs. Recent is the store's own: newest first.</summary>
public enum DownloadSort { Recent, Title, Size }

/// <summary>The Downloads pages' sums and words (the Mac's DownloadsLogic.swift).</summary>
public static class DownloadsLogic
{
    public static IReadOnlyList<string> SortTitles { get; } = ["Recently added", "Title", "Size"];

    public static IReadOnlyList<DownloadItem> Sorted(IReadOnlyList<DownloadItem> items, DownloadSort sort) => sort switch
    {
        DownloadSort.Title => [.. items.OrderBy(it => it.Song.Title, StringComparer.Create(CultureInfo.CurrentCulture, ignoreCase: true))],
        // A stable sort: songs still to come weigh nothing yet and go last, newest first among themselves.
        DownloadSort.Size => [.. items.OrderByDescending(it => it.Bytes)],
        _ => items,
    };

    /// <summary>Space freed by removing these songs: what of them is here.</summary>
    public static long FreedBytes(IReadOnlySet<string> songs, DownloadsState state) =>
        state.Items.Where(it => it.IsDownloaded && songs.Contains(it.Id)).Sum(it => it.Bytes);

    /// <summary>A collection's songs, less those downloaded on their own or held by another collection, as the store keeps them.</summary>
    public static long FreedByCollection(string id, DownloadsState state)
    {
        var kept = state.Collections.Where(it => it.Id != id).SelectMany(it => it.SongIds)
            .Concat(state.Items.Where(it => it.IsStandalone).Select(it => it.Id)).ToHashSet();
        var gone = state.Collections.Where(it => it.Id == id).SelectMany(it => it.SongIds).Where(it => !kept.Contains(it));
        return FreedBytes(gone.ToHashSet(), state);
    }

    public static string Songs(int count) => count == 1 ? "1 song" : $"{count} songs";

    /// <summary>"12 songs", "12 songs · 3 albums &amp; playlists".</summary>
    public static string CountLine(DownloadsState state)
    {
        var songs = Songs(state.Items.Count(it => it.IsDownloaded));
        return state.Collections.Count switch
        {
            0 => songs,
            1 => $"{songs} · 1 album or playlist",
            var many => $"{songs} · {many} albums & playlists",
        };
    }

    /// <summary>The narrow column of a song's row: short, so that a song arriving moves nothing.</summary>
    public static string Fact(DownloadItem item) => item.State switch
    {
        DownloadItem.Status.Downloaded => TopProgress.Size(item.Bytes),
        DownloadItem.Status.Downloading it => $"{Math.Round(it.Fraction * 100)}%",
        DownloadItem.Status.Failed => "Failed",
        _ => "Waiting",
    };

    /// <summary>"Album · Juniper Vale", "Playlist".</summary>
    public static string KindLine(DownloadCollection collection)
    {
        var kind = collection.Kind == CollectionKind.Album ? "Album" : "Playlist";
        return string.IsNullOrEmpty(collection.Subtitle) ? kind : $"{kind} · {collection.Subtitle}";
    }

    /// <summary>"12 songs · 40 MB", or "9 of 12 downloaded · 30 MB" while some are to come.</summary>
    public static string Summary(int done, int total, long bytes) =>
        done < total ? $"{done} of {total} downloaded · {TopProgress.Size(bytes)}" : $"{Songs(total)} · {TopProgress.Size(bytes)}";

    public static QueueSource Source { get; } = new(QueueSourceKind.Library, "Downloads", "Downloads");

    public static QueueSource SourceOf(DownloadCollection collection) => collection.Kind == CollectionKind.Album
        ? new(QueueSourceKind.Album, "Album", collection.Title, new BrowseEndpoint(collection.Id, PageType: PageType.Album))
        // Nothing on a server stands behind a top list, whichever account's it is.
        : new(QueueSourceKind.Playlist, "Playlist", collection.Title,
            ListeningStore.IsTop(collection.Id) ? null : new BrowseEndpoint(collection.Id, PageType: PageType.Playlist));
}
