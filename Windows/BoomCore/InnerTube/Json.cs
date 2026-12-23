using System.Globalization;
using System.Text.Json;
using System.Text.Json.Nodes;
using System.Text.RegularExpressions;

namespace BoomBoom.Core;

// InnerTube answers are deep, loosely typed trees whose shape shifts between experiments, so the parsers walk a
// JsonElement tree with paths (json.At("contents", 0, "musicShelfRenderer")) instead of decoding fixed classes.
// Reading is safe: a missing key or index gives default(JsonElement), never an exception.
internal static partial class Json
{
    /// One step of a path is a key into an object (a string) or an index into an array (an int, negative from the end).
    public static JsonElement At(this JsonElement node, params ReadOnlySpan<object> path)
    {
        foreach (var step in path)
        {
            if (step is string key && node.ValueKind == JsonValueKind.Object)
            {
                if (!node.TryGetProperty(key, out node)) return default;
            }
            else if (step is int index && node.ValueKind == JsonValueKind.Array)
            {
                int length = node.GetArrayLength();
                int resolved = index < 0 ? length + index : index;
                if (resolved < 0 || resolved >= length) return default;
                node = node[resolved];
            }
            else return default;
        }
        return node;
    }

    public static bool Exists(this JsonElement node) => node.ValueKind is not (JsonValueKind.Undefined or JsonValueKind.Null);

    [GeneratedRegex(@"^[+-]?([0-9]+\.?[0-9]*|\.[0-9]+)([eE][+-]?[0-9]+)?\z")]
    private static partial Regex StrictNumber();

    /// A decimal number in plain notation, or null: stricter than double.TryParse (which takes "NaN", " 1").
    public static double? ParseDecimal(string text) =>
        StrictNumber().IsMatch(text) && double.TryParse(text, NumberStyles.Float, CultureInfo.InvariantCulture, out var value)
            ? value : null;

    private static double? NumberValue(JsonElement node) =>
        node.ValueKind == JsonValueKind.Number && node.TryGetDouble(out var value) ? value : null;

    private static string NumberText(double value) =>
        value == Math.Floor(value) && Math.Abs(value) < 9.2e18
            ? ((long)value).ToString(CultureInfo.InvariantCulture)
            : value.ToString(CultureInfo.InvariantCulture);

    public static string? Str(this JsonElement node) => node.ValueKind switch
    {
        JsonValueKind.String => StringValue(node),
        JsonValueKind.Number => NumberValue(node) is { } number ? NumberText(number) : null,
        _ => null,
    };

    /// GetString throws on an unpaired surrogate escape, which valid JSON may carry.
    private static string? StringValue(JsonElement node)
    {
        try { return node.GetString(); }
        catch (InvalidOperationException) { return null; }
    }

    /// A non-empty string, or null.
    public static string? Text(this JsonElement node) => node.Str() is { Length: > 0 } text ? text : null;

    public static int? Int(this JsonElement node)
    {
        if (node.ValueKind == JsonValueKind.String)
        {
            return int.TryParse(StringValue(node), NumberStyles.AllowLeadingSign, CultureInfo.InvariantCulture, out var parsed)
                ? parsed : null;
        }
        if (NumberValue(node) is not { } value) return null;
        double whole = Math.Truncate(value);
        return whole >= int.MinValue && whole <= int.MaxValue ? (int)whole : null;
    }

    public static double? Double(this JsonElement node) => node.ValueKind == JsonValueKind.String
        ? StringValue(node) is { } text ? ParseDecimal(text) : null
        : NumberValue(node);

    public static bool? Bool(this JsonElement node) => node.ValueKind switch
    {
        JsonValueKind.True => true,
        JsonValueKind.False => false,
        JsonValueKind.String => StringValue(node) switch { "true" => true, "false" => false, _ => null },
        _ => null,
    };

    /// The elements, or an empty list for anything that is not an array.
    public static IReadOnlyList<JsonElement> Array(this JsonElement node)
    {
        if (node.ValueKind != JsonValueKind.Array) return [];
        var items = new JsonElement[node.GetArrayLength()];
        int index = 0;
        foreach (var item in node.EnumerateArray()) items[index++] = item;
        return items;
    }

    /// For a single-key wrapper such as {"musicShelfRenderer": {...}}: the key and its value.
    public static (string Key, JsonElement Value)? SoleEntry(this JsonElement node)
    {
        if (node.ValueKind != JsonValueKind.Object) return null;
        foreach (var property in node.EnumerateObject())
        {
            if (property.Name != "trackingParams") return (property.Name, property.Value);
        }
        return null;
    }

    /// The text of a {"runs": [...]} or {"simpleText": ...} node, or a plain string.
    public static string? RunsText(this JsonElement node)
    {
        if (node.ValueKind == JsonValueKind.String) return node.Text();
        var runs = node.Runs();
        if (runs.Count > 0)
        {
            var joined = string.Concat(runs.Select(run => run.At("text").Str()));
            return joined.Length > 0 ? joined : null;
        }
        return node.At("simpleText").Text() ?? node.At("content").Text();
    }

    public static IReadOnlyList<JsonElement> Runs(this JsonElement node) => node.At("runs").Array();

    /// Throws JsonException when the text is not JSON.
    public static JsonElement Parse(ReadOnlyMemory<byte> bytes)
    {
        // The answers nest deeper than the default 64.
        using var document = JsonDocument.Parse(bytes, new JsonDocumentOptions { MaxDepth = 256 });
        return document.RootElement.Clone();
    }

    public static JsonElement Parse(string text) => Parse(System.Text.Encoding.UTF8.GetBytes(text));

    /// Compact JSON with sorted keys, so equal trees give equal bytes.
    public static string Sorted(JsonNode node) => SortedCopy(node)!.ToJsonString();

    private static JsonNode? SortedCopy(JsonNode? node) => node switch
    {
        JsonObject map => new JsonObject(map.OrderBy(entry => entry.Key, StringComparer.Ordinal)
            .Select(entry => KeyValuePair.Create(entry.Key, SortedCopy(entry.Value)))),
        JsonArray list => new JsonArray(list.Select(SortedCopy).ToArray()),
        _ => node?.DeepClone(),
    };

    public static JsonArray StringArray(IEnumerable<string> items) =>
        new(items.Select(item => (JsonNode?)JsonValue.Create(item)).ToArray());
}
