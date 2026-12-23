using System.Text.Json;
using System.Text.Json.Serialization;
using BoomBoom.Core;

namespace BoomBoom.Logic;

/// <summary>A sound as it is kept for one output.</summary>
public sealed record KeptSound(SoundSettings? Settings = null, string? PresetId = null);

/// <summary>A file holding a number too large for its field must not make the next save throw.</summary>
[JsonSourceGenerationOptions(
    PropertyNamingPolicy = JsonKnownNamingPolicy.CamelCase,
    NumberHandling = JsonNumberHandling.AllowNamedFloatingPointLiterals,
    Converters = [typeof(ModeConverter), typeof(PointKindConverter)])]
[JsonSerializable(typeof(SoundSettings))]
[JsonSerializable(typeof(List<EqualizerPreset>))]
[JsonSerializable(typeof(EqualizerPoint))]
[JsonSerializable(typeof(KeptSound))]
[JsonSerializable(typeof(List<string>))]
internal sealed partial class SoundJson : JsonSerializerContext;

internal sealed class PointKindConverter() : JsonStringEnumConverter<PointKind>(JsonNamingPolicy.CamelCase);

/// <summary>A mode from a newer version reads as the ten bands.</summary>
internal sealed class ModeConverter : JsonConverter<EqualizerMode>
{
    public override EqualizerMode Read(ref Utf8JsonReader reader, Type typeToConvert, JsonSerializerOptions options)
    {
        if (reader.TokenType == JsonTokenType.String) return reader.ValueTextEquals("parametric") ? EqualizerMode.Parametric : default;
        reader.Skip();
        return EqualizerMode.Graphic;
    }

    public override void Write(Utf8JsonWriter writer, EqualizerMode value, JsonSerializerOptions options) =>
        writer.WriteStringValue(value == EqualizerMode.Parametric ? "parametric" : "graphic");
}

/// <summary>One point that cannot be read is dropped alone, not with every other setting.</summary>
internal sealed class PointsConverter : JsonConverter<IReadOnlyList<EqualizerPoint>>
{
    public override IReadOnlyList<EqualizerPoint> Read(ref Utf8JsonReader reader, Type typeToConvert, JsonSerializerOptions options)
    {
        using var document = JsonDocument.ParseValue(ref reader);
        var points = new List<EqualizerPoint>();
        if (document.RootElement.ValueKind != JsonValueKind.Array) return points;
        foreach (var element in document.RootElement.EnumerateArray())
        {
            if (element.ValueKind != JsonValueKind.Object) continue;
            try
            {
                if (element.Deserialize(SoundJson.Default.EqualizerPoint) is { } point) points.Add(point);
            }
            catch (JsonException)
            {
            }
        }
        return points;
    }

    public override void Write(Utf8JsonWriter writer, IReadOnlyList<EqualizerPoint> value, JsonSerializerOptions options)
    {
        writer.WriteStartArray();
        foreach (var point in value) JsonSerializer.Serialize(writer, point, SoundJson.Default.EqualizerPoint);
        writer.WriteEndArray();
    }
}
