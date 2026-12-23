using BoomBoom.Core;
using BoomBoom.Logic.Pages;
using Xunit;

namespace BoomBoom.Logic.Tests.Pages;

public class DownloadsAndSettingsTests
{
    private static DownloadItem Item(string id, DownloadItem.Status? state = null, long bytes = 0, string? title = null, bool standalone = false) =>
        new(new Song(id, title ?? id), state ?? new DownloadItem.Status.Downloaded(), 0, bytes, IsStandalone: standalone);

    [Fact]
    public void SongsSortByTitleOrSizeAndThoseStillComingGoLastInTheirOwnOrder()
    {
        DownloadItem[] items = [Item("b", new DownloadItem.Status.Waiting()), Item("c", bytes: 5), Item("a", new DownloadItem.Status.Waiting()),
            Item("d", bytes: 9)];
        static string Ids(IEnumerable<DownloadItem> them) => string.Concat(them.Select(it => it.Id));
        Assert.Equal("bcad", Ids(DownloadsLogic.Sorted(items, DownloadSort.Recent)));
        Assert.Equal("abcd", Ids(DownloadsLogic.Sorted(items, DownloadSort.Title)));
        Assert.Equal("dcba", Ids(DownloadsLogic.Sorted([items[1], items[3], items[0], items[2]], DownloadSort.Size)));
    }

    [Fact]
    public void RemovingACollectionFreesOnlyWhatNothingElseHolds()
    {
        var state = new DownloadsState(
            [Item("own", bytes: 1, standalone: true), Item("shared", bytes: 2), Item("only", bytes: 4)],
            [new("one", CollectionKind.Album, "One", SongIds: ["own", "shared", "only"]),
             new("two", CollectionKind.Playlist, "Two", SongIds: ["shared"])]);
        Assert.Equal(4, DownloadsLogic.FreedByCollection("one", state));
        Assert.Equal(5, DownloadsLogic.FreedBytes(new HashSet<string> { "own", "only", "not there" }, state));
        Assert.Equal("3 songs · 2 albums & playlists", DownloadsLogic.CountLine(state));
    }

    [Fact]
    public void ARowsFactStaysShortWhileASongArrives()
    {
        Assert.Equal("42%", DownloadsLogic.Fact(Item("a", new DownloadItem.Status.Downloading(0.42))));
        Assert.Equal("Failed", DownloadsLogic.Fact(Item("a", new DownloadItem.Status.Failed("The connection dropped."))));
        Assert.Equal("Waiting", DownloadsLogic.Fact(Item("a", new DownloadItem.Status.Waiting())));
        Assert.Equal("3.4 MB", DownloadsLogic.Fact(Item("a", bytes: 3_400_000)));
        Assert.Equal("1 of 2 downloaded · 3.4 MB", DownloadsLogic.Summary(1, 2, 3_400_000));
        Assert.Equal("1 song · 3.4 MB", DownloadsLogic.Summary(1, 1, 3_400_000));
    }

    [Fact]
    public void ThemeAndCloseButtonAreKeptAndAnythingElseIsTheUsual()
    {
        var storage = new InMemoryKeyValueStore();
        Assert.Equal((ThemeChoice.System, CloseChoice.KeepPlaying), (SettingsLogic.Theme(storage), SettingsLogic.Close(storage)));
        SettingsLogic.Keep(storage, ThemeChoice.Dark);
        SettingsLogic.Keep(storage, CloseChoice.Quit);
        Assert.Equal((ThemeChoice.Dark, CloseChoice.Quit), (SettingsLogic.Theme(storage), SettingsLogic.Close(storage)));
        SettingsLogic.Keep(storage, ThemeChoice.System);
        SettingsLogic.Keep(storage, CloseChoice.KeepPlaying);
        Assert.Equal((ThemeChoice.System, CloseChoice.KeepPlaying), (SettingsLogic.Theme(storage), SettingsLogic.Close(storage)));
    }

    [Fact]
    public void EveryUpdateStateIsSaidInWordsExceptNobodyHavingAsked()
    {
        var release = new Release("1.1", 2, "2026-12-23", "u", "s", 1, "p", []);
        Assert.Null(SettingsLogic.UpdateLine(new UpdateState.Idle()));
        foreach (UpdateState state in (UpdateState[])[new UpdateState.Checking(), new UpdateState.Available(release), new UpdateState.UpToDate(),
            new UpdateState.Failed()])
            Assert.False(string.IsNullOrEmpty(SettingsLogic.UpdateLine(state)));
        Assert.Equal("23 December 2026", SettingsLogic.ReleaseDate("2026-12-23"));
        Assert.Equal("next week", SettingsLogic.ReleaseDate("next week"));
    }

    [Fact]
    public void ThePreviewHasSomethingOfEveryKindToShow()
    {
        var downloads = new PreviewDownloads();
        var api = new PreviewMusicApi();
        var services = AppServices.Preview(api, downloadBackend: downloads);
        downloads.Seed(services, api.Catalog);
        var items = services.Downloads.Items;
        Assert.Equal(2, services.Downloads.FailedCount);
        Assert.Contains(items, it => it.State is DownloadItem.Status.Downloading);
        Assert.Contains(items, it => it.State is DownloadItem.Status.Waiting);
        Assert.Contains(items, it => it.IsDownloaded);
        Assert.Equal(2, services.Downloads.Collections.Count);
        // Removing everything also stops the top list from fetching it again.
        services.RemoveAllDownloads();
        Assert.Empty(services.Downloads.Items);
    }
}
