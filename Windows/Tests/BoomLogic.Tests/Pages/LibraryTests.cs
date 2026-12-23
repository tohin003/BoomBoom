using BoomBoom.Core;
using BoomBoom.Logic.Pages;
using Xunit;

namespace BoomBoom.Logic.Tests.Pages;

public class LibraryTests
{
    private readonly TestLoop loop = new();
    private readonly List<string> notes = [];

    private PreviewMusicApi Api(Func<string, string, bool>? fails = null, Func<string, string, TimeSpan?>? delays = null) =>
        new(loop, delayOverride: delays, failOverride: fails);

    private void Until(Func<bool> isDone) => Assert.True(loop.Eventually(isDone));

    private static LibraryContent Content(LibraryModel model) => ((LoadState<LibraryContent>.Loaded)model.State.Value).Value;

    [Fact]
    public void TheLibraryLeavesOutLikedMusicAndTheSharedList() => loop.Run(() =>
    {
        var model = new LibraryModel(LibrarySection.Playlists, Api());
        model.Sync(0);
        model.LoadIfNeeded();
        Until(() => model.State.Value.IsLoaded);
        var all = Content(model).Items;
        Assert.DoesNotContain(all, it => it.AsPlaylist?.Id == "LM");
        var first = all[0].AsPlaylist!.Id;
        Assert.DoesNotContain(Content(model).Hiding(["VL" + first]).Items, it => it.AsPlaylist?.Id == first);
    });

    [Fact]
    public void AnotherAccountStartsAgainAndAFailureCanBeRetried() => loop.Run(() =>
    {
        var fails = true;
        var model = new LibraryModel(LibrarySection.Albums, Api((_, _) => fails));
        model.Sync(0);
        model.LoadIfNeeded();
        Until(() => model.State.Value is LoadState<LibraryContent>.Failed);
        fails = false;
        model.Retry();
        Until(() => model.State.Value.IsLoaded);
        model.Sync(1);
        Assert.IsType<LoadState<LibraryContent>.Loading>(model.State.Value);
    });

    [Fact]
    public void ADayThatGoesOnJoinsTheDayShown()
    {
        static Shelf Day(string title, params string[] ids) => new(title, title, ShelfLayout.List,
            Items: [.. ids.Select(it => (MusicItem)new MusicItem.OfSong(new Song(it, it)))]);
        var days = HistoryModel.Merged([Day("Yesterday", "c"), Day("May", "d")], [Day("Today", "a"), Day("Yesterday", "b")]);
        Assert.Equal(["Today:a", "Yesterday:b,c", "May:d"],
            days.Select(it => $"{it.Title}:{string.Join(',', it.Items.Select(item => item.AsSong!.VideoId))}"));
    }

    [Fact]
    public void ARefusedSaveIsPutBackAndSaid() => loop.Run(() =>
    {
        var model = new AlbumModel("MPREb_velour", Api((call, _) => call == "libraryFeedback"), notes.Add);
        model.LoadIfNeeded();
        Until(() => model.State.Value.IsLoaded);
        model.ToggleLibrary();
        Assert.True(model.Library.Value.IsOn);
        Until(() => notes.Count == 1);
        Assert.False(model.Library.Value.IsOn);
    });

    [Fact]
    public void TwoQuickTapsAreSentOneAfterTheOther() => loop.Run(() =>
    {
        var api = Api();
        var model = new AlbumModel("MPREb_velour", api, notes.Add);
        model.LoadIfNeeded();
        Until(() => model.State.Value.IsLoaded);
        model.ToggleLibrary();
        model.ToggleLibrary();
        Until(() => model.Library.Value.Sending is null);
        Assert.False(model.Library.Value.IsOn);
        Assert.Equal(["libraryFeedback:add-MPREb_velour", "libraryFeedback:remove-MPREb_velour"],
            api.Log.Where(it => it.StartsWith("libraryFeedback:")));
    });

    [Fact]
    public void APlaylistGrowsAsItIsScrolled() => loop.Run(() =>
    {
        var model = new PlaylistModel("PLbb_anything", Api(), notes.Add);
        model.LoadIfNeeded();
        Until(() => model.State.Value.IsLoaded);
        int Count() => ((LoadState<Paged<PlaylistPage>>.Loaded)model.State.Value).Value.Content.Tracks.Count;
        var first = Count();
        model.LoadMore();
        model.LoadMore();
        Until(() => Count() > first);
        loop.Advance(2000);
        Assert.Equal(first + 25, Count());
    });

    private static PlaylistEditing Editing(PreviewMusicApi api) => PlaylistEditing.Of(AppServices.Preview(api, PreviewMusicApi.Account));

    [Fact]
    public void ARefusedDeleteBringsThePlaylistBack() => loop.Run(async () =>
    {
        var editing = Editing(Api((call, _) => call == "deletePlaylist"));
        var done = editing.DeleteAsync(new PlaylistItem("VLPLone", "One"), notes.Add);
        Assert.True(editing.IsDeleted("PLone"));
        await done;
        Assert.False(editing.IsDeleted("PLone"));
        Assert.Single(notes);
    });

    [Fact]
    public void TwoRenamesKeepTheirOrderAndARefusedOneIsTakenBack() => loop.Run(async () =>
    {
        var calls = 0;
        var editing = Editing(Api((call, _) => call == "editPlaylist" && ++calls == 2));
        var list = new PlaylistItem("PLone", "One");
        var first = editing.EditAsync(list, "Two", null, null, notes.Add);
        var second = editing.EditAsync(list, "Three", null, null, notes.Add);
        Assert.Equal("Three", editing.Title(list));
        await first;
        await second;
        Assert.Equal("Two", editing.Title(list));
        Assert.Single(notes);
    });

    [Fact]
    public void ASongTheServiceKeepsComesBack() => loop.Run(async () =>
    {
        var editing = Editing(Api((call, _) => call == "removeFromPlaylist"));
        var song = new Song("abc", "Abc", SetVideoId: "s1");
        var done = editing.RemoveAsync("PLone", [song], notes.Add);
        Assert.Contains(PlaylistEditing.KeyOf("PLone", song), editing.State.Value.Removed);
        await done;
        Assert.Empty(editing.State.Value.Removed);
        Assert.Single(notes);
    });

    [Fact]
    public void SavingSendsOnlyWhatIsMissing() => loop.Run(async () =>
    {
        var api = Api();
        var editing = Editing(api);
        var held = (await api.PlaylistAsync("PLbb_one")).Tracks[0];
        var added = await editing.SaveAsync("PLbb_one", [held, new Song("brandnew001", "New"), new Song("brandnew001", "New")]);
        Assert.Equal(1, added);
        Assert.Contains("addToPlaylist:PLbb_one|brandnew001", api.Log);
        Assert.Equal(1, editing.State.Value.Saved);
        // The open page of another playlist has nothing to read again.
        Assert.Equal(1, editing.SavedIn("VLPLbb_one"));
        Assert.Equal(0, editing.SavedIn("PLbb_tenthousand"));
    });

    [Fact]
    public void TheTopListsWords()
    {
        Assert.Equal("1 play", TopSongsText.Plays(1));
        Assert.EndsWith("let it back in.", TopSongsText.Footer(null, 0));
        Assert.EndsWith("Shared by 2 devices, last checked 5 minutes ago.",
            TopSongsText.Footer(new TopSharing.Status.Shared(2, 0), 5 * 60_000));
        Assert.Equal("Not kept on this PC", new TopProgress(0, 3, 0).Line(false));
        Assert.Equal("2 of 3 downloaded · 1.5 MB", new TopProgress(2, 3, 1_500_000).Line(true));
        Assert.Null(new TopProgress(0, 0, 0).Line(true));
    }

    [Fact]
    public void RemovingTheTopListsDownloadsSwitchesKeepingOff() => loop.Run(() =>
    {
        var services = AppServices.Preview(Api(), PreviewMusicApi.Account, time: loop);
        services.Listening.KeepsTopDownloaded = true;
        services.RemoveDownloadedCollection(services.Listening.State.Value.TopCollectionId);
        Assert.False(services.Listening.KeepsTopDownloaded);
    });
}
