using System.Globalization;
using BoomBoom.Core;

namespace BoomBoom.Logic.Pages;

// What the listener's own listening puts on screen.

/// <summary>How far the top list has come onto this computer. A failed song is not pending, so it never keeps a ring turning.</summary>
public sealed record TopProgress(int Downloaded, int Total, long Bytes, int Pending = 0)
{
    /// <summary>The page's progress line, or null when there is nothing to report.</summary>
    public string? Line(bool keeps) => Total == 0 ? null
        : !keeps && Downloaded == 0 ? "Not kept on this PC"
        : $"{Downloaded} of {Total} downloaded · {Size(Bytes)}";

    public static TopProgress Of(IReadOnlyList<Listen> top, DownloadsState downloads)
    {
        var items = downloads.Items.DistinctBy(it => it.Id).ToDictionary(it => it.Id);
        var result = new TopProgress(0, top.Count, 0);
        foreach (var listen in top)
        {
            if (items.GetValueOrDefault(listen.Id) is not { } item) continue;
            result = item.State switch
            {
                DownloadItem.Status.Downloaded => result with { Downloaded = result.Downloaded + 1, Bytes = result.Bytes + item.Bytes },
                DownloadItem.Status.Waiting or DownloadItem.Status.Downloading => result with { Pending = result.Pending + 1 },
                _ => result,
            };
        }
        return result;
    }

    /// <summary>"3.4 MB": thousands, as Windows' listeners read a download.</summary>
    private static string Size(long bytes)
    {
        if (bytes < 1000) return bytes == 1 ? "1 byte" : $"{bytes} bytes";
        (string Unit, int Places)[] units = [("KB", 0), ("MB", 1), ("GB", 2), ("TB", 2)];
        var value = bytes / 1000.0;
        var unit = 0;
        for (; value >= 1000 && unit < units.Length - 1; unit++) value /= 1000;
        return string.Create(CultureInfo.InvariantCulture, $"{Math.Round(value, units[unit].Places)} {units[unit].Unit}");
    }
}

public static class TopSongsText
{
    private const string Own = "Songs you remove stay out of this list. Download one yourself to let it back in.";

    /// <summary>"1 play", "12 plays".</summary>
    public static string Plays(int count) => count == 1 ? "1 play" : $"{count} plays";

    /// <summary>What stands under the list. Null sharing: nothing can be shared here.</summary>
    public static string Footer(TopSharing.Status? sharing, long now) => sharing switch
    {
        null or TopSharing.Status.Off => Own,
        TopSharing.Status.SignedOut => Own + " Sign in to share it with your other devices.",
        TopSharing.Status.Waiting => Shared("Not checked yet."),
        TopSharing.Status.Shared it => Shared(
            $"{(it.Devices == 1 ? "No other device has joined yet" : $"Shared by {it.Devices} devices")}, last checked {Ago(now - it.Checked)}."),
        TopSharing.Status.Failed it => Shared(it.Problem switch
        {
            TopSharing.Problem.Unreachable => "The playlist could not be reached. BoomBoom will try again.",
            TopSharing.Problem.NotKept => "YouTube Music did not keep the list as it was written. BoomBoom will try again later.",
            _ => "Another device has a newer BoomBoom. Update this one to share the list again.",
        }),
        _ => Own,
    };

    private static string Shared(string stand) =>
        $"{Own}\n\nThe plays of all your devices count. BoomBoom keeps the list as a private playlist in your YouTube Music account. {stand}";

    private static string Ago(long millis)
    {
        var minutes = millis / 60_000;
        return minutes < 1 ? "just now"
            : minutes < 60 ? Count(minutes, "minute")
            : minutes < 24 * 60 ? Count(minutes / 60, "hour")
            : Count(minutes / (24 * 60), "day");
    }

    private static string Count(long number, string unit) => $"{number} {unit}{(number == 1 ? "" : "s")} ago";
}

/// <summary>Removing downloads without the top list fetching them again at the next play.</summary>
public static class DownloadRemoval
{
    /// <summary>A downloaded album or playlist. The active account's top list is switched off instead.</summary>
    public static void RemoveDownloadedCollection(this AppServices services, string id)
    {
        if (id == services.Listening.State.Value.TopCollectionId) services.Listening.KeepsTopDownloaded = false;
        else services.Downloads.RemoveCollection(id);
    }

    /// <summary>Every download. The top list would come back with the next play, so it is switched off first.</summary>
    public static void RemoveAllDownloads(this AppServices services)
    {
        services.Listening.KeepsTopDownloaded = false;
        services.Downloads.RemoveAll();
    }
}
