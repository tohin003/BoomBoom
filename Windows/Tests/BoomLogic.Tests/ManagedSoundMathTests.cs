using BoomBoom.Logic;
using Xunit;

namespace BoomBoom.Logic.Tests;

/// <summary>Against what <c>boom_sound_response</c> of CBoomAudio gives for the same sound, compiled with cc.</summary>
public class ManagedSoundMathTests
{
    private static readonly double[] Places = [20, 100, 1000, 4000, 9000, 16000, 20000];

    private static void Gives(SoundProfile profile, double peak, params double[] expected)
    {
        var math = new ManagedSoundMath();
        var curve = math.Response(profile, Places);
        for (var i = 0; i < Places.Length; i++) Assert.Equal(expected[i], curve[i], 1e-5);
        Assert.Equal(peak, math.PeakResponse(profile), 1e-5);
    }

    [Fact]
    public void Bands() => Gives(
        new() { IsEnabled = true, BandGains = new float[] { 6, -4, 3, 0, -2, 5, 0, -6, 4, 8 } },
        8.127670, 3.431243, 0.850453, 5.000003, -5.999772, 5.105247, 8.000150, 5.914205);

    [Fact]
    public void Tone() => Gives(
        new() { IsEnabled = true, BassGain = 5, TrebleGain = -7 },
        4.991567, 4.991567, 2.500012, 0.000930, -0.177002, -2.795405, -6.101147, -6.638407);

    [Fact]
    public void Points() => Gives(
        new()
        {
            IsEnabled = true, Mode = EqualizerMode.Parametric, BassGain = 2,
            Points =
            [
                new(1, PointKind.Bell, true, 1000, -9, 2), new(2, PointKind.LowShelf, true, 90, 6, 0.7),
                new(3, PointKind.HighShelf, true, 8000, 4, 0.9), new(4, PointKind.LowCut, true, 40, 0, 0.707),
                new(5, PointKind.HighCut, true, 18000, 0, 0.707), new(6, PointKind.Notch, true, 4321, 0, 8),
            ],
        },
        5.955019, -4.331286, 3.273279, -9.015072, -2.365737, 2.908549, 2.330153, -0.299277);
}
