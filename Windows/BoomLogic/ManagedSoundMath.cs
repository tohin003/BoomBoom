namespace BoomBoom.Logic;

/// <summary>
/// The equaliser's curve by the arithmetic of CBoomAudio/BoomEqualizer.c, for tests, previews and a screen without the
/// native engine. Change the two together.
/// </summary>
public sealed class ManagedSoundMath : ISoundMath
{
    private const double SampleRate = 48_000;
    private const double BandQ = 0.9911464986227944;
    private const double ShelfQ = 0.7071067811865476;

    private readonly record struct Filter(PointKind Kind, bool On, double Frequency, double Gain, double Q)
    {
        public bool HasGain => Kind <= PointKind.HighShelf;
        public bool ChangesNothing => !On || (HasGain && Gain == 0);
    }

    private readonly record struct Coef(double B0, double B1, double B2, double A1, double A2);

    public double[] Response(SoundProfile profile, double[] frequencies)
    {
        var coefs = Design(Plan(profile));
        return Array.ConvertAll(frequencies, frequency => TotalAt(coefs, frequency));
    }

    public double PeakResponse(SoundProfile profile)
    {
        var plan = Plan(profile);
        var coefs = Design(plan);
        var peak = 0.0;
        for (var i = 0; i <= 120; i++) peak = Math.Max(peak, TotalAt(coefs, 20 * Math.Pow(1000, i / 120.0)));
        // A narrow point can stand between two of those. The points follow the ten bands, bass and treble.
        foreach (var point in plan.Skip(SoundProfile.BandCount + 2))
        {
            if (point.On) peak = Math.Max(peak, TotalAt(coefs, point.Frequency));
        }
        return peak;
    }

    private static List<Filter> Plan(SoundProfile profile)
    {
        var graphic = profile.Mode != EqualizerMode.Parametric;
        var wanted = new float[SoundProfile.BandCount];
        for (var i = 0; i < wanted.Length; i++)
        {
            if (profile.IsEnabled && graphic && i < profile.BandGains.Count)
            {
                wanted[i] = (float)Within(profile.BandGains[i], -24, 24, 0);
            }
        }
        var filterDb = SolveBands(wanted);
        var plan = new List<Filter>(SoundProfile.BandCount + 2 + EqualizerPoint.Limit);
        for (var i = 0; i < wanted.Length; i++) plan.Add(Band(i, filterDb[i]));
        var bass = profile.IsEnabled ? Within(profile.BassGain, -24, 24, 0) : 0;
        var treble = profile.IsEnabled ? Within(profile.TrebleGain, -24, 24, 0) : 0;
        plan.Add(new(PointKind.LowShelf, true, 100, bass, ShelfQ));
        plan.Add(new(PointKind.HighShelf, true, 10_000, treble, ShelfQ));
        if (!profile.IsEnabled || graphic) return plan;
        foreach (var point in profile.Points.Take(EqualizerPoint.Limit))
        {
            if (!double.IsFinite(point.Frequency) || !double.IsFinite(point.Gain) || !double.IsFinite(point.Q)
                || point.Kind is < PointKind.Bell or > PointKind.Notch) continue;
            plan.Add(new(
                point.Kind, point.IsEnabled, Within(point.Frequency, 20, Math.Min(20_000, 0.45 * SampleRate), 1000),
                point.Kind <= PointKind.HighShelf ? Within(point.Gain, -18, 18, 0) : 0, Within(point.Q, 0.1, 12, 1)));
        }
        return plan;
    }

    private static Coef[] Design(List<Filter> plan) => [.. plan.Where(f => !f.ChangesNothing).Select(Design)];

    private static Filter Band(int band, double gain) =>
        new(PointKind.Bell, true, SoundProfile.BandFrequencies[band], gain, BandQ);

    /// <summary>What each of the ten filters must do, so that together they give what is wanted at their centres.</summary>
    private static double[] SolveBands(float[] wanted)
    {
        var filterDb = Array.ConvertAll(wanted, value => (double)value);
        if (wanted.All(value => value == 0)) return filterDb;
        var next = new double[wanted.Length];
        for (var pass = 0; pass < 48; pass++)
        {
            var coefs = new List<Coef>(wanted.Length);
            for (var j = 0; j < wanted.Length; j++)
            {
                if (filterDb[j] != 0) coefs.Add(Design(Band(j, filterDb[j])));
            }
            var worst = 0.0;
            for (var i = 0; i < wanted.Length; i++)
            {
                var error = wanted[i] - TotalAt(coefs, SoundProfile.BandFrequencies[i]);
                worst = Math.Max(worst, Math.Abs(error));
                next[i] = Math.Clamp(filterDb[i] + 0.7 * error, -36, 36);
            }
            if (worst < 0.002) break;
            next.CopyTo(filterDb, 0);
        }
        return filterDb;
    }

    private static double Within(double value, double low, double high, double otherwise) =>
        double.IsFinite(value) ? Math.Clamp(value, low, high) : otherwise;

    private static double Square(double x) => x * x;

    private static double AnalogPower(ReadOnlySpan<double> n, ReadOnlySpan<double> d, double x)
    {
        double nr = n[0] - n[2] * x * x, ni = n[1] * x, dr = d[0] - d[2] * x * x, di = d[1] * x;
        return (nr * nr + ni * ni) / (dr * dr + di * di);
    }

    private static Coef Design(Filter filter)
    {
        var (kind, _, frequency, gain, q) = filter;
        var designed = kind == PointKind.HighShelf ? -Math.Abs(gain) : Math.Abs(gain);
        var isUpsideDown = filter.HasGain && designed != gain;

        var a = Math.Pow(10, (filter.HasGain ? designed : 0) / 40);
        var root = Math.Sqrt(a);
        Span<double> n = [1, 0, 1];
        Span<double> d = [1, 1 / q, 1];
        switch (kind)
        {
            case PointKind.Bell: n[1] = a / q; d[1] = 1 / (a * q); break;
            case PointKind.LowShelf: n[0] = a * a; n[1] = a * root / q; n[2] = a; d[1] = root / q; d[2] = a; break;
            case PointKind.HighShelf: n[0] = a; n[1] = a * root / q; n[2] = a * a; d[0] = a; d[1] = root / q; break;
            case PointKind.LowCut: n[0] = 0; break;
            case PointKind.HighCut: n[2] = 0; break;
        }

        var omega = 2 * Math.PI * frequency / SampleRate;
        var poleOmega = omega * Math.Sqrt(d[0] / d[2]);
        var damping = d[1] / (2 * Math.Sqrt(d[0] * d[2]));
        var radius = Math.Exp(-damping * poleOmega);
        var a1 = damping <= 1
            ? -2 * radius * Math.Cos(poleOmega * Math.Sqrt(1 - damping * damping))
            : -2 * radius * Math.Cosh(poleOmega * Math.Sqrt(damping * damping - 1));
        var a2 = radius * radius;
        double atZero = Square(1 + a1 + a2), atHalf = Square(1 - a1 + a2), between = -4 * a2;

        if (kind == PointKind.Notch)
        {
            var level = (1 + a1 + a2) / (4 * Square(Math.Sin(omega / 2)));
            return new(level, -2 * Math.Cos(omega) * level, level, a1, a2);
        }
        if (kind == PointKind.LowCut)
        {
            double s1 = Square(Math.Sin(omega / 2)), s0 = 1 - s1;
            var here = Math.Sqrt(atZero * s0 + atHalf * s1 + between * 4 * s0 * s1) * q / (4 * s1);
            var below = (1 + a1 + a2) / (omega * omega);
            var outer = here * Math.Pow(below / here, 0.3);
            return new(outer, -2 * outer, outer, a1, a2);
        }
        var match = omega;
        if (kind == PointKind.Bell) match = Math.Min(match, Math.PI * (0.65 + 0.22 * Math.Log10(q)));
        double p1 = Square(Math.Sin(match / 2)), p0 = 1 - p1, p2 = 4 * p0 * p1;
        var zero = AnalogPower(n, d, 0) * atZero;
        var half = AnalogPower(n, d, SampleRate / 2 / frequency) * atHalf;
        var there = AnalogPower(n, d, match / omega) * (atZero * p0 + atHalf * p1 + between * p2);
        var middle = (there - zero * p0 - half * p1) / p2;
        var w = 0.5 * (Math.Sqrt(zero) + Math.Sqrt(half));
        var b0 = 0.5 * (w + Math.Sqrt(Math.Max(w * w + middle, 0)));
        var b1 = 0.5 * (Math.Sqrt(zero) - Math.Sqrt(half));
        var b2 = -middle / (4 * b0);
        return isUpsideDown ? new(1 / b0, a1 / b0, a2 / b0, b1 / b0, b2 / b0) : new(b0, b1, b2, a1, a2);
    }

    private static double TotalAt(IReadOnlyList<Coef> coefs, double frequency)
    {
        var p1 = Square(Math.Sin(Math.PI * Math.Min(frequency, SampleRate / 2) / SampleRate));
        double p0 = 1 - p1, p2 = 4 * p0 * p1, total = 0;
        for (var i = 0; i < coefs.Count; i++)
        {
            var c = coefs[i];
            var above = Square(c.B0 + c.B1 + c.B2) * p0 + Square(c.B0 - c.B1 + c.B2) * p1 - 4 * c.B0 * c.B2 * p2;
            var below = Square(1 + c.A1 + c.A2) * p0 + Square(1 - c.A1 + c.A2) * p1 - 4 * c.A2 * p2;
            var power = below > 0 && above > 0 ? above / below : 0;
            total += power > 1e-12 ? 10 * Math.Log10(power) : -120;
        }
        return total;
    }
}
