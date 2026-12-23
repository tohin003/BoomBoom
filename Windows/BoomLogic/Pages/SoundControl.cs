using System.Globalization;

namespace BoomBoom.Logic.Pages;

/// <summary>A slider of the equaliser page: its range, resting value, words and how it reaches the store.</summary>
public sealed class SoundControl
{
    private readonly Func<SoundSettings, float> read;
    private readonly Action<EqualizerStore, float> write;
    private readonly Func<double, string> words;

    private SoundControl(string id, string title, string detail, (float Min, float Max) range, double rest, bool isDecibels,
        Func<double, string> words, Func<SoundSettings, float> read, Action<EqualizerStore, float> write)
    {
        (Id, Title, Detail, Min, Max, Rest) = ($"sound.{id}", title, detail, range.Min, range.Max, rest);
        (Step, SmallStep, LargeStep) = isDecibels ? (0.1, 0.5, 3) : (0.01, 0.05, 0.25);
        (this.words, this.read, this.write) = (words, read, write);
    }

    public string Id { get; }
    public string Title { get; }
    /// <summary>What it does: the tooltip, and what a screen reader adds.</summary>
    public string Detail { get; }
    public double Min { get; }
    public double Max { get; }
    /// <summary>Where the slider changes nothing, and where Reset puts it.</summary>
    public double Rest { get; }
    /// <summary>The finest step: a tenth of a decibel, or a percent.</summary>
    public double Step { get; }
    /// <summary>One press of an arrow key, and of Page Up.</summary>
    public double SmallStep { get; }
    public double LargeStep { get; }

    public float ValueIn(SoundSettings settings) => read(settings);
    public string Words(double value) => words(value);

    /// <summary>Moving a control means wanting to hear it: with the equaliser off nothing would change.</summary>
    public void Apply(double value, EqualizerStore equalizer)
    {
        if (!equalizer.Settings.IsEnabled) equalizer.SetEnabled(true);
        write(equalizer, (float)value);
    }

    /// <summary>The value a slider takes: on its steps, and held lightly at its resting place.</summary>
    public static double Settled(double raw, double min, double max, double rest, double step) =>
        Math.Abs(raw - rest) < (max - min) * 0.015
            ? rest
            : Math.Clamp(Math.Round(Math.Round(raw / step, MidpointRounding.AwayFromZero) * step, 6), min, max);

    private static string Percent(double value) =>
        Math.Round(Math.Abs(value) * 100, MidpointRounding.AwayFromZero).ToString("0", CultureInfo.InvariantCulture) + "%";

    private static string Amount(double value) => value < 0.005 ? "Off" : Percent(value);

    public static readonly SoundControl Boost = new("boost", "Boost",
        "Louder than full volume. Quiet recordings gain nearly all of it, loud ones less.",
        EqualizerStore.BoostRange, 0, true, SoundWords.Decibels, s => s.Boost, (e, v) => e.SetBoost(v));

    public static readonly SoundControl Preamp = new("preamp", "Preamp",
        "The level going into the equaliser. Lower it if a large boost of a band sounds strained.",
        EqualizerStore.GainRange, 0, true, SoundWords.Decibels, s => s.Preamp, (e, v) => e.SetPreamp(v));

    public static readonly SoundControl Bass = new("bass", "Bass", "Everything below about 100 Hz.",
        EqualizerStore.ToneRange, 0, true, SoundWords.Decibels, s => s.Bass, (e, v) => e.SetBass(v));

    public static readonly SoundControl Treble = new("treble", "Treble", "Everything above about 10 kHz.",
        EqualizerStore.ToneRange, 0, true, SoundWords.Decibels, s => s.Treble, (e, v) => e.SetTreble(v));

    public static readonly SoundControl DeepBass = new("deepBass", "Deep bass",
        "Adds harmonics of the lowest notes, so small speakers and earphones carry them.",
        EqualizerStore.AmountRange, 0, false, Amount, s => s.DeepBass, (e, v) => e.SetDeepBass(v));

    public static readonly SoundControl Air = new("air", "Air", "Adds a little sparkle to the top octave.",
        EqualizerStore.AmountRange, 0, false, Amount, s => s.Air, (e, v) => e.SetAir(v));

    public static readonly SoundControl Width = new("width", "Width", "From mono to wider than the recording.",
        EqualizerStore.WidthRange, 1, false, value => value < 0.005 ? "Mono" : Percent(value), s => s.Width, (e, v) => e.SetWidth(v));

    public static readonly SoundControl Balance = new("balance", "Balance", "Towards the left or the right side.",
        EqualizerStore.BalanceRange, 0, false,
        value => Math.Abs(value) < 0.005 ? "Centre" : $"{(value < 0 ? "L" : "R")} {Percent(value)}", s => s.Balance, (e, v) => e.SetBalance(v));

    public static readonly SoundControl Crossfeed = new("crossfeed", "Crossfeed",
        "For headphones: a little of each side reaches the other ear, as in front of loudspeakers.",
        EqualizerStore.AmountRange, 0, false, Amount, s => s.Crossfeed, (e, v) => e.SetCrossfeed(v));

    public static readonly IReadOnlyList<SoundControl> All = [Boost, Preamp, Bass, Treble, DeepBass, Air, Width, Balance, Crossfeed];
}
