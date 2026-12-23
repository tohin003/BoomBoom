using System.Text.Json.Serialization;

namespace BoomBoom.Core;

/// <summary>The models in the same JSON shape as the Android app's. Combine <c>CoreJson.Default</c> with your own context.</summary>
[JsonSourceGenerationOptions(
    PropertyNamingPolicy = JsonKnownNamingPolicy.CamelCase,
    AllowOutOfOrderMetadataProperties = true,
    // A damaged file fails to read instead of leaving nulls where none are allowed.
    RespectNullableAnnotations = true,
    RespectRequiredConstructorParameters = true)]
[JsonSerializable(typeof(Song))]
[JsonSerializable(typeof(IReadOnlyList<Song>), TypeInfoPropertyName = "Songs")]
[JsonSerializable(typeof(List<Song>))]
[JsonSerializable(typeof(AlbumItem))]
[JsonSerializable(typeof(ArtistItem))]
[JsonSerializable(typeof(PlaylistItem))]
[JsonSerializable(typeof(IReadOnlyList<PlaylistItem>), TypeInfoPropertyName = "PlaylistItems")]
[JsonSerializable(typeof(List<PlaylistItem>), TypeInfoPropertyName = "PlaylistItemList")]
[JsonSerializable(typeof(MusicItem))]
[JsonSerializable(typeof(IReadOnlyList<MusicItem>), TypeInfoPropertyName = "MusicItems")]
[JsonSerializable(typeof(Artwork))]
[JsonSerializable(typeof(Account))]
[JsonSerializable(typeof(BrowsePage))]
[JsonSerializable(typeof(Shelf))]
[JsonSerializable(typeof(Chip))]
[JsonSerializable(typeof(ChipGroup))]
[JsonSerializable(typeof(SearchSuggestion))]
[JsonSerializable(typeof(SearchResults))]
[JsonSerializable(typeof(AlbumPage))]
[JsonSerializable(typeof(ArtistPage))]
[JsonSerializable(typeof(PlaylistPage))]
[JsonSerializable(typeof(SongsContinuation))]
[JsonSerializable(typeof(SongsOrItemsContinuation))]
[JsonSerializable(typeof(WatchQueue))]
[JsonSerializable(typeof(Lyrics))]
[JsonSerializable(typeof(LikeStatus))]
[JsonSerializable(typeof(SearchFilter))]
public partial class CoreJson : JsonSerializerContext;
