using System.Globalization;
using System.Text;

namespace BoomBoom.Logic;

/// <summary>Why a text was not taken as an equaliser setting. The message is for the listener.</summary>
public sealed class EqualizerTextException(EqualizerTextException.Problem problem) : Exception(Sentence(problem))
{
    public enum Problem { TooLarge, NotText, Empty, Graphic, PerChannel, NoFilters }

    public Problem Kind { get; } = problem;

    private static string Sentence(Problem problem) => problem switch
    {
        Problem.TooLarge => "This file is too large to be an equaliser setting.",
        Problem.NotText => "This file is not a text file.",
        Problem.Empty => "There is nothing in this file.",
        Problem.Graphic => "This is a GraphicEQ file. Choose the one called ParametricEQ instead.",
        Problem.PerChannel => "This file sets the left and the right side apart, which BoomBoom cannot do.",
        _ => "No equaliser filters were found in this text.",
    };
}

/// <summary>A correction as read: the preamp, the points, and what could not be taken as it was.</summary>
public sealed record EqualizerFile(
    float Preamp, IReadOnlyList<EqualizerPoint> Points, int FiltersLeftOut, int LinesLeftOut, bool WasAdjusted)
{
    public string? Note(bool clampedPreamp = false)
    {
        var notes = new List<string>();
        if (FiltersLeftOut > 0) notes.Add($"It has {Points.Count + FiltersLeftOut} filters; the first {Points.Count} are used.");
        if (LinesLeftOut > 0) notes.Add(LinesLeftOut == 1 ? "One line could not be used." : $"{LinesLeftOut} lines could not be used.");
        if (WasAdjusted || clampedPreamp) notes.Add("Some values were beyond the equaliser's range and were brought into it.");
        return notes.Count == 0 ? null : string.Join(" ", notes);
    }
}

/// <summary>Reads and writes the filter lines of Equalizer APO, which AutoEq publishes corrections in.</summary>
public static class EqualizerText
{
    public const int LargestBytes = 256 * 1024;

    private static readonly (string Name, PointKind Kind)[] Names =
    [
        ("PK", PointKind.Bell), ("PEQ", PointKind.Bell), ("LSC", PointKind.LowShelf), ("LS", PointKind.LowShelf),
        ("HSC", PointKind.HighShelf), ("HS", PointKind.HighShelf), ("HPQ", PointKind.LowCut), ("HP", PointKind.LowCut),
        ("LPQ", PointKind.HighCut), ("LP", PointKind.HighCut), ("NO", PointKind.Notch),
    ];

    public static EqualizerFile Read(byte[] data)
    {
        if (data.Length > LargestBytes) throw Failed(EqualizerTextException.Problem.TooLarge);
        return Read(Decoded(data));
    }

    private static EqualizerFile Read(string text)
    {
        float preamp = 0;
        var points = new List<EqualizerPoint>();
        int filtersLeftOut = 0, linesLeftOut = 0;
        var wasAdjusted = false;
        foreach (var whole in text.ReplaceLineEndings("\n").Split('\n'))
        {
            var line = whole.Split('#')[0].Trim();
            if (line.Length == 0) continue;
            var parts = line.Split(':', 2, StringSplitOptions.RemoveEmptyEntries);
            var command = parts.Length > 0 ? parts[0].Trim().ToLowerInvariant() : "";
            string[] words = parts.Length > 1
                ? parts[1].ToLowerInvariant().Split((char[]?)null, StringSplitOptions.RemoveEmptyEntries)
                : [];
            if (command == "graphiceq") throw Failed(EqualizerTextException.Problem.Graphic);
            if (command == "channel")
            {
                if (words is not ["all"]) throw Failed(EqualizerTextException.Problem.PerChannel);
            }
            else if (command == "preamp" && words.Length > 0 && Number(words[0]) is { } decibels)
            {
                preamp += (float)decibels;
            }
            else if (command.StartsWith("filter", StringComparison.Ordinal) && words.Length > 1 && words[1] == "none")
            {
            }
            else if (command.StartsWith("filter", StringComparison.Ordinal) && Point(words) is { } read)
            {
                if (points.Count < EqualizerPoint.Limit)
                {
                    points.Add(read.Point);
                    wasAdjusted |= read.WasAdjusted;
                }
                else
                {
                    filtersLeftOut++;
                }
            }
            else
            {
                linesLeftOut++;
            }
        }
        if (string.IsNullOrWhiteSpace(text)) throw Failed(EqualizerTextException.Problem.Empty);
        if (points.Count == 0) throw Failed(EqualizerTextException.Problem.NoFilters);

        return new(preamp, points, filtersLeftOut, linesLeftOut, wasAdjusted);
    }

    public static string Write(float preamp, IReadOnlyList<EqualizerPoint> points)
    {
        var invariant = CultureInfo.InvariantCulture;
        var text = new StringBuilder(string.Create(invariant, $"Preamp: {preamp} dB\n"));
        for (var i = 0; i < points.Count; i++)
        {
            var point = points[i];
            var name = Names.First(n => n.Kind == point.Kind).Name;
            var gain = point.Kind <= PointKind.HighShelf ? string.Create(invariant, $" Gain {point.Gain} dB") : "";
            text.Append(invariant, $"Filter {i + 1}: {(point.IsEnabled ? "ON" : "OFF")} {name} Fc {point.Frequency} Hz{gain} Q {point.Q}\n");
        }
        return text.ToString();
    }

    private static EqualizerTextException Failed(EqualizerTextException.Problem problem) => new(problem);

    private static string Decoded(byte[] data)
    {
        if (data.Length == 0) return "";
        if (data is [0xFF, 0xFE, ..]) return Encoding.Unicode.GetString(data, 2, data.Length - 2);
        if (data is [0xFE, 0xFF, ..]) return Encoding.BigEndianUnicode.GetString(data, 2, data.Length - 2);
        if (data.Any(b => b < 9 || b is >= 14 and <= 31)) throw Failed(EqualizerTextException.Problem.NotText);
        var bytes = data.AsSpan();
        if (data is [0xEF, 0xBB, 0xBF, ..]) bytes = bytes[3..];
        try
        {
            return new UTF8Encoding(false, throwOnInvalidBytes: true).GetString(bytes);
        }
        catch (DecoderFallbackException)
        {
            // Latin-1 differs from Windows-1252 only in characters that no filter line uses.
            return Encoding.Latin1.GetString(bytes);
        }
    }

    private static (EqualizerPoint Point, bool WasAdjusted)? Point(string[] words)
    {
        if (words.Length <= 3 || words[0] is not ("on" or "off")) return null;
        var at = Array.FindIndex(Names, n => n.Name.Equals(words[1], StringComparison.OrdinalIgnoreCase));
        if (at < 0) return null;
        var kind = Names[at].Kind;

        double? After(string word, bool isFrequency = false)
        {
            var at = Array.IndexOf(words, word);
            return at >= 0 && at + 1 < words.Length ? Number(words[at + 1], isFrequency) : null;
        }

        if (After("fc", isFrequency: true) is not { } frequency || frequency <= 0) return null;
        double gain = 0;
        if (kind <= PointKind.HighShelf)
        {
            if (After("gain") is not { } decibels) return null;
            gain = decibels;
        }
        double q;
        if (words.Contains("q"))
        {
            if (After("q") is not { } value || value <= 0) return null;
            q = value;
        }
        else if (After("oct") is { } octaves && octaves > 0)
        {
            q = Math.Pow(2, octaves / 2) / (Math.Pow(2, octaves) - 1);
        }
        else
        {
            q = kind == PointKind.Notch ? 12 : kind == PointKind.Bell ? 1 : Math.Sqrt(0.5);
        }
        var asRead = EqualizerPoints.New(kind, frequency, gain, q, words[0] == "on");
        return (asRead, asRead.Frequency != frequency || asRead.Gain != gain || asRead.Q != q);
    }

    /// <summary>A number as files write them, with either a point or a comma.</summary>
    private static double? Number(string word, bool isFrequency = false)
    {
        if (word.EndsWith("hz", StringComparison.Ordinal)) word = word[..^2];
        if (word.EndsWith("db", StringComparison.Ordinal)) word = word[..^2];
        var comma = word.LastIndexOf(',');
        if (comma >= 0)
        {
            var thousands = word.Contains('.') || (isFrequency && word.Length - comma == 4);
            word = word.Replace(",", thousands ? "" : ".");
        }
        return double.TryParse(word, NumberStyles.Float, CultureInfo.InvariantCulture, out var value) && double.IsFinite(value)
            ? value
            : null;
    }
}
