using System.Text.Json.Serialization;
using BoomBoom.Core;

namespace BoomBoom.Logic;

public sealed record EqualizerBand(int Id, double Frequency, string Label);

/// <summary>What a saved preset keeps beyond the curve: the tone controls and the amplifier.</summary>
public sealed record PresetSound(
    float Preamp = 0,
    float Bass = 0,
    float Treble = 0,
    float Boost = 0,
    bool IsLimiterEnabled = true,
    bool IsAutoHeadroomEnabled = false,
    float DeepBass = 0,
    float Air = 0,
    float Balance = 0,
    float Width = 1,
    float Crossfeed = 0,
    bool IsSpatialEnabled = false)
{
    public static PresetSound Of(SoundSettings s) => new(
        s.Preamp, s.Bass, s.Treble, s.Boost, s.IsLimiterEnabled, s.IsAutoHeadroomEnabled, s.DeepBass, s.Air, s.Balance,
        s.Width, s.Crossfeed, s.IsSpatialEnabled);

    public SoundSettings Apply(SoundSettings s) => s with
    {
        Preamp = Preamp, Bass = Bass, Treble = Treble, Boost = Boost, IsLimiterEnabled = IsLimiterEnabled,
        IsAutoHeadroomEnabled = IsAutoHeadroomEnabled, DeepBass = DeepBass, Air = Air, Balance = Balance, Width = Width,
        Crossfeed = Crossfeed, IsSpatialEnabled = IsSpatialEnabled,
    };
}

/// <summary>A sound kept under a name. The built-in ones hold the ten bands only.</summary>
public sealed record EqualizerPreset(
    string Id,
    string Name,
    IReadOnlyList<float>? Gains = null,
    bool IsBuiltIn = false,
    PresetSound? Sound = null,
    EqualizerMode Mode = EqualizerMode.Graphic,
    IReadOnlyList<EqualizerPoint>? Points = null)
{
    public IReadOnlyList<float> Gains { get; init => field = ValueList.Of(value); } = ValueList.Of(Gains);

    [JsonConverter(typeof(PointsConverter))]
    public IReadOnlyList<EqualizerPoint> Points { get; init => field = EqualizerPoints.Usable(value); } =
        EqualizerPoints.Usable(Points);

    public bool Matches(SoundSettings settings)
    {
        var isCurve = Mode == EqualizerMode.Graphic
            ? settings.Gains.SequenceEqual(Gains)
                && (settings.Mode == EqualizerMode.Graphic || (settings.PointsFrom?.SequenceEqual(Gains) ?? false))
            : settings.Mode == EqualizerMode.Parametric && settings.Points.SequenceEqual(Points);
        return isCurve && (Sound is null || Sound == PresetSound.Of(settings));
    }

    public static IReadOnlyList<EqualizerPreset> BuiltIn { get; } =
    [
        Fixed("flat", "Flat", 0, 0, 0, 0, 0, 0, 0, 0, 0, 0),
        Fixed("bass-boost", "Bass boost", 6, 5, 4, 2.5f, 1, 0, 0, 0, 0, 0),
        Fixed("bass-cut", "Bass reducer", -6, -5, -4, -2.5f, -1, 0, 0, 0, 0, 0),
        Fixed("treble-boost", "Treble boost", 0, 0, 0, 0, 0, 1, 2.5f, 4, 5, 6),
        Fixed("treble-cut", "Treble reducer", 0, 0, 0, 0, 0, -1, -2.5f, -4, -5, -6),
        Fixed("vocal", "Vocal boost", -2, -3, -3, 1, 3.5f, 3.5f, 3, 1.5f, 0, -1.5f),
        Fixed("loudness", "Loudness", 6, 4, 0, 0, -2, 0, -1, -4, 4.5f, 1.5f),
        Fixed("rock", "Rock", 5, 4, 3, 1.5f, -0.5f, -1, 0.5f, 2.5f, 3.5f, 4.5f),
        Fixed("pop", "Pop", -1.5f, -1, 0, 2, 4, 4, 2, 0, -1, -1.5f),
        Fixed("hip-hop", "Hip-hop", 5, 4, 1.5f, 3, -1, -1, 1.5f, -0.5f, 2, 3),
        Fixed("electronic", "Electronic", 4, 3.5f, 1, 0, -2, 2, 1, 1.5f, 4, 4.5f),
        Fixed("dance", "Dance", 3.5f, 6.5f, 5, 0, 2, 3.5f, 5, 4.5f, 3.5f, 0),
        Fixed("rnb", "R&B", 2.5f, 7, 5.5f, 1.5f, -2, -1.5f, 2.5f, 2.5f, 3, 3.5f),
        Fixed("jazz", "Jazz", 4, 3, 1.5f, 2, -1.5f, -1.5f, 0, 1.5f, 3, 3.5f),
        Fixed("classical", "Classical", 4.5f, 3.5f, 3, 2.5f, -1.5f, -1.5f, 0, 2, 3, 3.5f),
        Fixed("acoustic", "Acoustic", 5, 5, 4, 1, 2, 2, 3.5f, 4, 3.5f, 2),
        Fixed("piano", "Piano", 3, 2, 0, 2.5f, 3, 1.5f, 3.5f, 4.5f, 3, 3.5f),
        Fixed("deep", "Deep", 5, 3.5f, 1.5f, 1, 3, 2.5f, 1.5f, -2, -3.5f, -4.5f),
        Fixed("late-night", "Late night", -2, -1, 0, 1.5f, 3, 3, 2, 1, 0, -1),
        Fixed("small-speakers", "Small speakers", 5.5f, 4.5f, 3.5f, 2.5f, 1.5f, 0.5f, -0.5f, -1.5f, -2.5f, -3.5f),
        Fixed("spoken", "Spoken word", -3.5f, -0.5f, 0, 0.5f, 3.5f, 4.5f, 5, 4.5f, 2.5f, 0),
    ];

    private static EqualizerPreset Fixed(string id, string name, params float[] gains) => new(id, name, gains, IsBuiltIn: true);
}
