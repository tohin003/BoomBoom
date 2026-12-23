using System.Globalization;
using BoomBoom.Core;

namespace BoomBoom.Logic.Pages;

/// <summary>The equaliser page's figures in words, as on the Mac.</summary>
public static class SoundWords
{
    private static readonly CultureInfo Plain = CultureInfo.InvariantCulture;

    private static double Tenth(double value) => Math.Round(value * 10, MidpointRounding.AwayFromZero) / 10;

    /// <summary>"+3.5", "0.0", "−2.0": one decimal, a true minus sign.</summary>
    public static string Gain(double value) => Tenth(value) switch
    {
        0 => "0.0",
        > 0 and var up => "+" + up.ToString("0.0", Plain),
        var down => "−" + (-down).ToString("0.0", Plain),
    };

    public static string Decibels(double value) => $"{Gain(value)} dB";

    public static string SpokenDecibels(double value)
    {
        var rounded = Tenth(value);
        var size = Math.Abs(rounded).ToString("0.#", Plain);
        return (rounded > 0 ? "plus " : rounded < 0 ? "minus " : "") + size + (size == "1" ? " decibel" : " decibels");
    }

    /// <summary>"+6", "−12", "0": the labels of the graph and the meters.</summary>
    public static string Whole(double value) => value == 0 ? "0" : (value > 0 ? "+" : "−") + ((int)Math.Abs(value)).ToString(Plain);

    /// <summary>Three digits, as an ear can tell frequencies apart: 1.23 kHz, 98 Hz.</summary>
    public static double Tidy(double hertz)
    {
        if (!(hertz > 0)) return hertz;
        var step = Math.Pow(10, Math.Floor(Math.Log10(hertz)) - 2);
        // Through a decimal text's worth of digits: 123 * 0.1 is 12.300000000000001.
        return Math.Round(Math.Round(hertz / step, MidpointRounding.AwayFromZero) * step, 6);
    }

    public static string Hertz(double value) => Frequency(value, "Hz", "kHz");
    public static string SpokenHertz(double value) => Frequency(value, "hertz", "kilohertz");

    private static string Frequency(double value, string one, string thousand)
    {
        var tidy = Tidy(value);
        return tidy < 1000
            ? $"{Math.Round(tidy, MidpointRounding.AwayFromZero).ToString("0", Plain)} {one}"
            : $"{(tidy / 1000).ToString("0.##", Plain)} {thousand}";
    }

    /// <summary>What a listener hears around that frequency.</summary>
    public static string Region(double hertz) => hertz switch
    {
        < 45 => "Deep bass",
        < 110 => "Bass",
        < 350 => "Warmth",
        < 1800 => "Voice",
        < 6000 => "Clarity",
        _ => "Sparkle",
    };

    public static readonly IReadOnlyList<PointKind> Kinds =
        [PointKind.Bell, PointKind.LowShelf, PointKind.HighShelf, PointKind.LowCut, PointKind.HighCut, PointKind.Notch];

    public static string Kind(PointKind kind) => kind switch
    {
        PointKind.LowShelf => "Low shelf",
        PointKind.HighShelf => "High shelf",
        PointKind.LowCut => "Low cut",
        PointKind.HighCut => "High cut",
        PointKind.Notch => "Notch",
        _ => "Bell",
    };

    public static bool HasGain(this PointKind kind) => kind <= PointKind.HighShelf;

    public static string PointName(EqualizerPoint point) =>
        $"{Region(point.Frequency)}, {Kind(point.Kind).ToLowerInvariant()}, {SpokenHertz(point.Frequency)}";

    public static string PointValue(EqualizerPoint point) =>
        (point.Kind.HasGain() ? SpokenDecibels(point.Gain) : "no gain of its own") + (point.IsEnabled ? "" : ", off");

    public static string Q(double q) => q.ToString(q < 9.95 ? "0.00" : "0.0", Plain);
    public static string Breadth(double q) => $"{(q > 2 ? "Narrow" : q < 0.6 ? "Wide" : "Medium")}, Q {Q(q)}";

    /// <summary>
    /// What the amplifier really gives, measured over the last three seconds: after it against before it. The preamp and the
    /// bands are not part of the figure, and the words do not claim it.
    /// </summary>
    public static string Loudness(SoundLoudness? measured)
    {
        if (measured is not { } loudness || !float.IsFinite(loudness.Gain)) return "Loudness is measured while music plays";
        var size = Math.Abs(Tenth(loudness.Gain));
        if (size == 0) return "The amplifier adds nothing";
        var figure = size.ToString("0.0", Plain);
        return loudness.Gain > 0 ? $"The amplifier adds {figure} dB" : $"{figure} dB taken off to stay clean";
    }

    /// <summary>Whole decibels: a figure that changes thirty times a second cannot be read. The bar beside it shows the rest.</summary>
    public static string HeldBack(float reduction) =>
        reduction < 0.5f ? "Nothing held back" : $"{MathF.Round(reduction, MidpointRounding.AwayFromZero).ToString("0", Plain)} dB held back";

    public static string Output(MeterState meter) =>
        $"Left {Peak(meter.Left)}, right {Peak(meter.Right)} peak" + (meter.IsClipping ? ", clipping" : "");

    private static string Peak(float level) =>
        level <= LevelMeter.Floor ? "silent" : $"{Whole(MathF.Round(level, MidpointRounding.AwayFromZero))} dB";

    /// <summary>Under the switch: what it does, or that it rests because the sound goes elsewhere.</summary>
    public static string Separation(bool isOnOwnSpeakers) => isOnOwnSpeakers
        ? "Keeps left and right apart on this PC's own speakers."
        : "Rests while headphones or other speakers play.";

    public static string AutoHeadroom(float headroom) =>
        "Auto headroom" + (headroom > 0 ? $"  −{headroom.ToString("0.0", Plain)} dB" : "");

    /// <summary>0 to 1 along a level's bar. A gentle curve gives the loud end, where it matters, more room.</summary>
    public static double MeterPlace(float decibels) =>
        Math.Pow((Math.Clamp(decibels, LevelMeter.Floor, 0) - LevelMeter.Floor) / -LevelMeter.Floor, 1.6);
}
