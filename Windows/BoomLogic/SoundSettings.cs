using System.Text.Json.Serialization;
using BoomBoom.Core;

namespace BoomBoom.Logic;

/// <summary>Everything the listener chose about the sound.</summary>
public sealed record SoundSettings(
    bool IsEnabled = false,
    EqualizerMode Mode = EqualizerMode.Graphic,
    IReadOnlyList<EqualizerPoint>? Points = null,
    IReadOnlyList<float>? PointsFrom = null,
    IReadOnlyList<float>? Gains = null,
    float Preamp = 0,
    float Bass = 0,
    float Treble = 0,
    float Boost = 0,
    bool IsLimiterEnabled = true,
    bool IsAutoHeadroomEnabled = false,
    bool IsLoudnessNormalizationEnabled = false,
    bool IsFullSoundEnabled = true,
    float Balance = 0,
    float Width = 1,
    float DeepBass = 0,
    float Air = 0,
    float Crossfeed = 0,
    bool IsSpatialEnabled = false)
{
    /// <summary>The parametric equaliser, always within the points' ranges.</summary>
    [JsonConverter(typeof(PointsConverter))]
    public IReadOnlyList<EqualizerPoint> Points { get; init => field = EqualizerPoints.Usable(value); } = EqualizerPoints.Usable(Points);

    /// <summary>The bands the points were worked out from. Null: the points are the listener's own.</summary>
    public IReadOnlyList<float>? PointsFrom { get; init => field = value is null ? null : ValueList.Of(value); } =
        PointsFrom is null ? null : ValueList.Of(PointsFrom);

    public IReadOnlyList<float> Gains { get; init => field = ValueList.Of(value); } =
        ValueList.Of(Gains ?? new float[SoundProfile.BandCount]);

    [JsonIgnore] public bool HasOwnPoints => Mode == EqualizerMode.Parametric && PointsFrom is null;

    /// <summary>The part of the sound that draws the curve.</summary>
    [JsonIgnore]
    public SoundProfile Curve => new()
    {
        IsEnabled = IsEnabled, Mode = Mode, Points = Points, BandGains = Gains, BassGain = Bass, TrebleGain = Treble,
    };

    /// <summary>How far the level is lowered so that the curve's highest point stays where it was.</summary>
    public float Headroom(ISoundMath math)
    {
        if (!IsEnabled || !IsAutoHeadroomEnabled) return 0;
        var peak = math.PeakResponse(Curve);
        return peak < 0.05 ? 0 : (float)(Math.Ceiling(peak * 10) / 10);
    }

    /// <summary>The whole sound as the engine takes it.</summary>
    public SoundProfile Profile(ISoundMath math) => Curve with
    {
        Preamp = Preamp, Headroom = Headroom(math), Boost = Boost, IsLimiterEnabled = IsLimiterEnabled, Balance = Balance,
        Width = Width, DeepBass = DeepBass, Air = Air, Crossfeed = Crossfeed, IsSpatial = IsSpatialEnabled,
        IsFullSound = IsFullSoundEnabled,
    };

    public double[] Response(ISoundMath math, double[] frequencies) => math.Response(Curve, frequencies);

    /// <summary>Whether the song plays exactly as it was made.</summary>
    public bool IsTransparent(ISoundMath math)
    {
        var p = Profile(math);
        if (p.IsFullSound) return false;
        if (!p.IsEnabled) return true;
        var isFlat = p.Mode == EqualizerMode.Graphic
            ? p.BandGains.All(gain => gain == 0)
            : p.Points.All(point => !point.IsEnabled || (point.Kind <= PointKind.HighShelf && point.Gain == 0));
        return isFlat && p is { Preamp: 0, Headroom: 0, BassGain: 0, TrebleGain: 0, Boost: 0, Balance: 0, Width: 1 }
            && p is { DeepBass: 0, Air: 0, Crossfeed: 0, IsSpatial: false };
    }
}

/// <summary>The ranges a point's values are kept in.</summary>
public static class EqualizerPoints
{
    public static readonly (double Min, double Max) FrequencyRange = (20, 20_000);
    public static readonly (double Min, double Max) GainRange = (-18, 18);
    public static readonly (double Min, double Max) QRange = (0.1, 12);

    /// <summary>A point with an id of its own.</summary>
    public static EqualizerPoint New(
        PointKind kind = PointKind.Bell, double frequency = 1000, double gain = 0, double q = 1, bool isEnabled = true) =>
        Clamped(new((ulong)Random.Shared.NextInt64(1, long.MaxValue), kind, isEnabled, frequency, gain, q));

    /// <summary>The point with its values brought into their ranges; what is no number becomes what a new point has.</summary>
    public static EqualizerPoint Clamped(EqualizerPoint point) => point with
    {
        Frequency = Within(point.Frequency, FrequencyRange, 1000),
        Gain = Within(point.Gain, GainRange, 0),
        Q = Within(point.Q, QRange, 1),
    };

    /// <summary>At most <see cref="EqualizerPoint.Limit"/> points, each with an id of its own.</summary>
    public static IReadOnlyList<EqualizerPoint> Usable(IEnumerable<EqualizerPoint>? points) =>
        ValueList.Of(points?.Select(Clamped).DistinctBy(point => point.Id).Take(EqualizerPoint.Limit));

    private static double Within(double value, (double Min, double Max) range, double otherwise) =>
        double.IsFinite(value) ? Math.Clamp(value, range.Min, range.Max) : otherwise;
}
