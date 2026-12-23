using System.Text.Json;
using Xunit;

namespace BoomBoom.Core.Tests;

public class ArtworkTests
{
    private static Thumbnail Thumb(string url, int size) => new(url, size, size);

    [Fact]
    public void GoogleImagesAreResized()
    {
        var art = new Artwork([
            Thumb("https://lh3.googleusercontent.com/abc=w60-h60-l90-rj", 60),
            Thumb("https://lh3.googleusercontent.com/abc=w120-h120-l90-rj", 120)]);
        Assert.Equal("https://lh3.googleusercontent.com/abc=w544-h544-l90-rj", art.Url(544));
    }

    [Fact]
    public void SizeOnlyGoogleImagesAreResized()
    {
        var art = new Artwork([Thumb("https://yt3.ggpht.com/xyz=s88-c-k-c0x00ffffff-no-rj", 88)]);
        Assert.Equal("https://yt3.ggpht.com/xyz=s300-c-k-c0x00ffffff-no-rj", art.Url(300));
    }

    [Fact]
    public void VideoStillsPickTheSmallestThatFits()
    {
        var art = new Artwork([
            new Thumbnail("https://i.ytimg.com/vi/x/sddefault.jpg?sqp=a", 640, 480),
            new Thumbnail("https://i.ytimg.com/vi/x/default.jpg", 120, 90),
            new Thumbnail("https://i.ytimg.com/vi/x/hqdefault.jpg", 480, 360)]);
        static string? LastPathComponent(string? url) => url?.Split('?')[0].Split('/')[^1];
        Assert.Equal("hqdefault.jpg", LastPathComponent(art.Url(300)));
        Assert.Equal("sddefault.jpg", LastPathComponent(art.Url(2000)));
        Assert.Null(Artwork.Empty.Url(100));
    }

    [Fact]
    public void ArtistLineJoinsNames()
    {
        var song = new Song("v", "t", [new ArtistRef("A"), new ArtistRef("B"), new ArtistRef("C")]);
        Assert.Equal("A, B & C", song.ArtistLine);
    }

    // The same four, plus saving to disk and the sort order.

    [Fact]
    public void ThumbnailsAreSortedSmallestFirstWhateverTheOrder()
    {
        var art = new Artwork([Thumb("https://a/2", 200), Thumb("https://a/1", 100)]);
        Assert.Equal([100, 200], art.Thumbnails.Select(t => t.Width));
        Assert.Equal("https://a/2", art.LargestUrl);
        Assert.True(Artwork.Empty.IsEmpty);
    }

    [Fact]
    public void ASongSurvivesBeingSavedAndLoaded()
    {
        var song = new Song(
            "abc",
            "A title",
            [new ArtistRef("An artist", "UCx")],
            new AlbumRef("An album", "MPREb_x"),
            183.0,
            new Artwork([Thumb("https://a/2", 200), Thumb("https://a/1", 100)]),
            IsExplicit: true,
            Kind: SongKind.Video,
            PlaysText: "1.2M views",
            LikeStatus: LikeStatus.Like,
            SetVideoId: "SET",
            LibraryTokens: new LibraryTokens("add", null, false),
            IsAvailable: false);
        var text = JsonSerializer.Serialize(song, CoreJson.Default.Song);
        Assert.Equal(song, JsonSerializer.Deserialize(text, CoreJson.Default.Song));
        // The saved form keeps the iPhone app's spelling of the enum values.
        Assert.Contains("\"kind\":\"video\"", text);
        Assert.Contains("\"likeStatus\":\"LIKE\"", text);
    }

    [Fact]
    public void ItemsAndPagesSurviveBeingSavedAndLoaded()
    {
        MusicItem[] items =
        [
            new MusicItem.OfSong(new Song("v", "t")),
            new MusicItem.OfAlbum(new AlbumItem("MPREb_x", "a", Year: "2020")),
            new MusicItem.OfArtist(new ArtistItem("UCx", "n", DetailText: "1M monthly audience")),
            new MusicItem.OfPlaylist(new PlaylistItem("PLx", "p")),
        ];
        var page = new BrowsePage(
            "Home",
            [new Chip("Relax", new BrowseEndpoint("FEmusic_home", "ggM"), ColorHex: 0xA4C5FF)],
            [new Shelf("0:x", "x", ShelfLayout.TopResult, Items: items, MoreFilter: SearchFilter.Songs)],
            "TOKEN");
        Assert.Equal(page, JsonSerializer.Deserialize(
            JsonSerializer.Serialize(page, CoreJson.Default.BrowsePage), CoreJson.Default.BrowsePage));
        SearchSuggestion suggestion = new SearchSuggestion.Query(new SuggestedQuery("oasis"));
        Assert.Equal(suggestion, JsonSerializer.Deserialize(
            JsonSerializer.Serialize(suggestion, CoreJson.Default.SearchSuggestion), CoreJson.Default.SearchSuggestion));
    }

    [Fact]
    public void ItemSubtitlesAreWordedLikeTheService()
    {
        ArtistRef[] artists = [new("A"), new("B")];
        var song = new Song("v", "t", artists, Kind: SongKind.Video);
        Assert.Equal("Video • A & B", new MusicItem.OfSong(song).Subtitle);
        var album = new AlbumItem("MPREb_x", "a", Artists: artists, Year: "2024");
        Assert.Equal("Album • A, B • 2024", new MusicItem.OfAlbum(album).Subtitle);
        Assert.Equal("Artist", new MusicItem.OfArtist(new ArtistItem("UCx", "n")).Subtitle);
        Assert.Equal("Playlist", new MusicItem.OfPlaylist(new PlaylistItem("PLx", "p")).Subtitle);
        Assert.Equal("song:v:", new MusicItem.OfSong(new Song("v", "t")).Id);
    }
}
