using System.Text.Json;
using System.Text.Json.Serialization;
using System.Text.Json.Serialization.Metadata;
using BoomBoom.Core;

namespace BoomBoom.Logic;

/// <summary>What the accounts, the playlists' index and the counts of plays are saved as.</summary>
[JsonSourceGenerationOptions(PropertyNamingPolicy = JsonKnownNamingPolicy.CamelCase)]
[JsonSerializable(typeof(Dictionary<string, Account>))]
internal sealed partial class PlayerJson : JsonSerializerContext
{
    /// <summary>What a saved text holds, or null when it cannot be read.</summary>
    public static T? Read<T>(string? text, JsonTypeInfo<T> type) where T : class
    {
        if (text is null) return null;
        try
        {
            return JsonSerializer.Deserialize(text, type);
        }
        catch (Exception error) when (error is JsonException or ArgumentException or NotSupportedException)
        {
            return null;
        }
    }
}
