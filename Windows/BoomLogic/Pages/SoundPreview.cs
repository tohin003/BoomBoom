namespace BoomBoom.Logic.Pages;

/// <summary>For the made-up mode only: levels and a spectrum that move, so that the meters can be looked at without a song.</summary>
public sealed class SoundPreview(TimeProvider? timeProvider = null) : ISoundProcessing
{
    private readonly TimeProvider time = timeProvider ?? TimeProvider.System;
    private float boost;

    /// <summary>A sound with a curve, on a laptop's own loudspeakers.</summary>
    public static void Start(EqualizerStore equalizer, TimeProvider? time = null)
    {
        equalizer.Attach(new SoundPreview(time));
        equalizer.OutputChanged("Speakers", isOwnSpeaker: true);
        equalizer.Select(EqualizerPreset.BuiltIn.First(preset => preset.Id == "rock"));
    }

    private double Seconds => time.Now() % 3_600_000 / 1000.0;

    public void Apply(SoundProfile profile) => boost = profile.IsEnabled ? profile.Boost : 0;

    public SoundLevels TakeLevels()
    {
        var beat = 0.5 + 0.5 * Math.Sin(Seconds * 7);
        var (left, right) = ((float)(0.35 + 0.4 * beat), (float)(0.3 + 0.4 * beat));
        return new(left, right, left * 0.4f, right * 0.4f, (float)(boost * 0.25 * beat));
    }

    public SoundLoudness? Loudness => new(-14, -14 + boost * 0.8f);

    public float[] Spectrum(int bands) =>
        [.. Enumerable.Range(0, bands).Select(i => (float)(-22 - 38.0 * i / bands + 9 * Math.Sin(Seconds * 5 + i * 0.9)))];
}
