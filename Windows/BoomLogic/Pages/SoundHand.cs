namespace BoomBoom.Logic.Pages;

/// <summary>What a press or a key on the graph is about.</summary>
public abstract record SoundTarget
{
    public sealed record Band(int Index) : SoundTarget;
    public sealed record Point(ulong Id) : SoundTarget;
}

/// <summary>A finger or the pointer on the graph.</summary>
public abstract record SoundTouch
{
    public sealed record Idle : SoundTouch;
    /// <summary>Down, and not yet moved far enough to be more than a tap. No target: an empty place among the points.</summary>
    public sealed record Pressed(SoundTarget? Target, GraphPlace Start, long Time) : SoundTouch;
    /// <summary>Moving one band. <paramref name="Gain"/> is where the hand has taken it, before it is rounded and held at zero.</summary>
    public sealed record Adjusting(int Band, double Y, double Gain) : SoundTouch;
    /// <summary>Drawing a curve: each band the hand reaches takes the level under it.</summary>
    public sealed record Drawing(int Band, double Gain) : SoundTouch;
    /// <summary>Moving a point. Frequency and gain are where the hand has taken it, before they are rounded.</summary>
    public sealed record Moving(ulong Point, GraphPlace At, double Frequency, double Gain) : SoundTouch;
}

public enum SoundKey { Up, Down, PageUp, PageDown, Left, Right, Add, Remove, Zero }

/// <summary>What came of a key: whether it meant anything here, and which dot has the keyboard next.</summary>
public readonly record struct SoundKeyAnswer(bool IsHandled, SoundTarget? Next);

/// <summary>
/// The hand on the equaliser's graph. Bands: a drag that starts upward or downward moves the band under it from where it is;
/// one that starts sideways draws a curve across the bands it passes; a double click sets a band to zero. Points: a drag moves
/// a point, a double click on an empty place adds one and on a point sets its gain to zero.
/// </summary>
public sealed class SoundHand(EqualizerStore equalizer, TimeProvider? timeProvider = null)
{
    /// <summary>How far from a dot's middle a press still takes it.</summary>
    public const double PointerReach = 16, FingerReach = 26;
    private const double BandLimit = 12, PointLimit = 18;

    private readonly TimeProvider time = timeProvider ?? TimeProvider.System;
    private (SoundTarget? Target, GraphPlace Place, long Time)? lastTap;

    public Observable<SoundTouch> Touch { get; } = new(new SoundTouch.Idle());
    /// <summary>The point whose figures are shown. Only one that exists.</summary>
    public Observable<ulong?> Chosen { get; } = new(null);

    public EqualizerPoint? ChosenPoint => Point(Chosen.Value);
    private EqualizerPoint? Point(ulong? id) => equalizer.Settings.Points.FirstOrDefault(point => point.Id == id);

    /// <summary>The band under the hand.</summary>
    public int? ActiveBand => Touch.Value switch
    {
        SoundTouch.Pressed { Target: SoundTarget.Band band } => band.Index,
        SoundTouch.Adjusting it => it.Band,
        SoundTouch.Drawing it => it.Band,
        _ => null,
    };

    /// <summary>After any change of the settings: a point that is gone is no longer chosen or held, nor a band without bands.</summary>
    public void Settle()
    {
        var isGraphic = equalizer.Settings.Mode == EqualizerMode.Graphic;
        if (isGraphic || ChosenPoint is null) Chosen.Value = null;
        var isLost = Touch.Value switch
        {
            SoundTouch.Pressed { Target: SoundTarget.Band } or SoundTouch.Adjusting or SoundTouch.Drawing => !isGraphic,
            SoundTouch.Pressed { Target: SoundTarget.Point point } => isGraphic || Point(point.Id) is null,
            SoundTouch.Moving moving => isGraphic || Point(moving.Point) is null,
            _ => false,
        };
        if (isLost) Touch.Value = new SoundTouch.Idle();
    }

    // The pointer

    public SoundTarget? TargetAt(GraphPlace place, GraphScale scale, double reach) =>
        equalizer.Settings.Mode == EqualizerMode.Graphic ? new SoundTarget.Band(scale.BandAt(place.X))
        : scale.PointAt(place, equalizer.Settings.Points, reach) is { } point ? new SoundTarget.Point(point.Id)
        : null;

    /// <summary>What was pressed, for the keyboard to follow.</summary>
    public SoundTarget? Press(GraphPlace place, GraphScale scale, double reach = PointerReach)
    {
        var target = TargetAt(place, scale, reach);
        if (target is SoundTarget.Point point) Chosen.Value = point.Id;
        Touch.Value = new SoundTouch.Pressed(target, place, time.Now());
        return target;
    }

    public void Move(GraphPlace place, GraphScale scale)
    {
        switch (Touch.Value)
        {
            case SoundTouch.Pressed { Start: var start } pressed:
                var (dx, dy) = (place.X - start.X, place.Y - start.Y);
                if (dx * dx + dy * dy < 16) return;
                if (pressed.Target is SoundTarget.Point { Id: var id } && Point(id) is { } point)
                {
                    MovePoint(point, start, point.Frequency, point.Gain, place, scale);
                }
                else if (pressed.Target is SoundTarget.Band { Index: var band })
                {
                    if (Math.Abs(dy) >= Math.Abs(dx))
                    {
                        Adjust(band, start.Y, equalizer.Settings.Gains[band], place.Y, scale);
                    }
                    else
                    {
                        var gain = LevelUnder(start.Y, band, scale);
                        SetGain(gain, band);
                        Draw(band, gain, place, scale);
                    }
                }
                break;
            case SoundTouch.Adjusting it:
                Adjust(it.Band, it.Y, it.Gain, place.Y, scale);
                break;
            case SoundTouch.Drawing it:
                Draw(it.Band, it.Gain, place, scale);
                break;
            case SoundTouch.Moving it when Point(it.Point) is { } moved:
                MovePoint(moved, it.At, it.Frequency, it.Gain, place, scale);
                break;
        }
    }

    /// <summary>Let go. The dot a double click added, for the keyboard to follow.</summary>
    public SoundTarget? Release(GraphPlace place, GraphScale scale)
    {
        var added = Touch.Value is SoundTouch.Pressed pressed && time.Now() - pressed.Time < 350 ? Tap(pressed.Target, place, scale) : null;
        Touch.Value = new SoundTouch.Idle();
        return added;
    }

    /// <summary>The system took the pointer away.</summary>
    public void Cancel() => Touch.Value = new SoundTouch.Idle();

    private SoundTarget? Tap(SoundTarget? target, GraphPlace place, GraphScale scale)
    {
        var now = time.Now();
        var isSecond = lastTap is { } last && last.Target == target && now - last.Time < 400
            && Math.Abs(last.Place.X - place.X) < 24 && Math.Abs(last.Place.Y - place.Y) < 24;
        if (!isSecond)
        {
            lastTap = (target, place, now);
            if (target is null) Chosen.Value = null;
            return null;
        }
        lastTap = null;
        if (target is not null)
        {
            SetToZero(target);
            return null;
        }
        var point = EqualizerPoints.New(frequency: SoundWords.Tidy(scale.Frequency(place.X)), gain: Snapped(scale.Decibels(place.Y), PointLimit));
        return Added(equalizer.AddPoint(point));
    }

    private SoundTarget? Added(EqualizerPoint? point)
    {
        if (point is null) return null;
        Chosen.Value = point.Id;
        return new SoundTarget.Point(point.Id);
    }

    // Bands

    private void Adjust(int band, double last, double gain, double y, GraphScale scale)
    {
        var next = Math.Clamp(gain + (last - y) / scale.PerDecibel, -BandLimit, BandLimit);
        SetGain(Snapped(next, BandLimit), band);
        Touch.Value = new SoundTouch.Adjusting(band, y, next);
    }

    private void Draw(int last, double lastGain, GraphPlace place, GraphScale scale)
    {
        var band = scale.BandAt(place.X);
        var target = LevelUnder(place.Y, band, scale);
        // A fast hand skips bands: filled in, the stroke draws a continuous curve.
        var step = Math.Sign(band - last);
        for (var skipped = last + step; step != 0 && skipped != band; skipped += step)
        {
            SetGain(Snapped(lastGain + (target - lastGain) * (skipped - last) / (band - last), BandLimit), skipped);
        }
        SetGain(target, band);
        Touch.Value = new SoundTouch.Drawing(band, target);
    }

    /// <summary>The gain that brings the band's dot under the hand: what bass and treble add there is not the band's.</summary>
    private double LevelUnder(double y, int band, GraphScale scale)
    {
        var tone = equalizer.Settings with { IsEnabled = true, Mode = EqualizerMode.Graphic, Gains = new float[SoundProfile.BandCount] };
        return Snapped(scale.Decibels(y) - equalizer.Response(tone, [EqualizerStore.Bands[band].Frequency])[0], BandLimit);
    }

    public void SetGain(double gain, int band)
    {
        if (equalizer.Settings.Gains[band] != (float)gain) equalizer.SetGain((float)gain, band);
    }

    /// <summary>Steps of 0.1 dB, with a gentle pull to 0.</summary>
    public static double Snapped(double gain, double limit) =>
        Math.Abs(gain) < 0.25 ? 0 : Math.Round(Math.Clamp(gain, -limit, limit) * 10, MidpointRounding.AwayFromZero) / 10;

    // Points

    private void MovePoint(EqualizerPoint point, GraphPlace last, double frequency, double gain, GraphPlace place, GraphScale scale)
    {
        var moved = scale.Frequency(scale.X(frequency) + place.X - last.X);
        var raw = Math.Clamp(gain + (last.Y - place.Y) / scale.PerDecibel, -PointLimit, PointLimit);
        SetPoint(point with { Frequency = SoundWords.Tidy(moved), Gain = point.Kind.HasGain() ? Snapped(raw, PointLimit) : point.Gain });
        Touch.Value = new SoundTouch.Moving(point.Id, place, moved, raw);
    }

    /// <summary>Only a real change: a field that loses the keyboard writes its value again, which must not turn the sound on.</summary>
    public void SetPoint(EqualizerPoint point)
    {
        if (Point(point.Id) is { } old && old != EqualizerPoints.Clamped(point)) equalizer.SetPoint(point);
    }

    /// <summary>The wheel over a point: narrower with a factor above 1, wider below.</summary>
    public void Sharpen(ulong id, double factor)
    {
        if (Point(id) is not { } point) return;
        Chosen.Value = id;
        SetPoint(point with { Q = Math.Round(point.Q * factor, 3) });
    }

    /// <summary>In the widest gap between the points there are, so a new one never hides another.</summary>
    public SoundTarget? AddPoint()
    {
        double[] places = [20, .. equalizer.Settings.Points.Select(point => point.Frequency).Order(), 20_000];
        var gap = places.Zip(places.Skip(1)).MaxBy(pair => pair.Second / pair.First);
        var place = equalizer.Settings.Points.Count == 0 ? 1000 : Math.Sqrt(gap.First * gap.Second);
        return Added(equalizer.AddPoint(EqualizerPoints.New(frequency: SoundWords.Tidy(place))));
    }

    /// <summary>The point nearest to the one that went, for the keyboard to go to.</summary>
    public SoundTarget? RemovePoint(ulong id)
    {
        if (Point(id) is not { } point) return null;
        equalizer.RemovePoint(id);
        var next = equalizer.Settings.Points.MinBy(other => Math.Abs(Math.Log(other.Frequency / point.Frequency)));
        if (Chosen.Value == id) Chosen.Value = null;
        return next is null ? null : new SoundTarget.Point(next.Id);
    }

    public void SetToZero(SoundTarget target)
    {
        if (target is SoundTarget.Band band) SetGain(0, band.Index);
        else if (target is SoundTarget.Point { Id: var id } && Point(id) is { } point && point.Kind.HasGain()) SetPoint(point with { Gain = 0 });
    }

    /// <summary>A gain given by a screen reader.</summary>
    public void SetGain(double gain, SoundTarget target)
    {
        if (target is SoundTarget.Band band) SetGain(Snapped(gain, BandLimit), band.Index);
        else if (target is SoundTarget.Point { Id: var id } && Point(id) is { } point && point.Kind.HasGain())
            SetPoint(point with { Gain = Snapped(gain, PointLimit) });
    }

    // The keyboard

    /// <summary>
    /// A key on a dot. A band: left and right go to the next one, up and down move it. A point: the arrows move it, with
    /// Ctrl left and right go to the next one; Page Up and Page Down make it narrower and wider, Enter adds one, Delete removes it.
    /// </summary>
    public SoundKeyAnswer Key(SoundTarget target, SoundKey key, bool isControl = false)
    {
        switch (target)
        {
            case SoundTarget.Band { Index: var band }:
                switch (key)
                {
                    case SoundKey.Left or SoundKey.Right:
                        return new(true, new SoundTarget.Band(Math.Clamp(band + (key == SoundKey.Right ? 1 : -1), 0, SoundProfile.BandCount - 1)));
                    case SoundKey.Zero or SoundKey.Remove:
                        SetGain(0, band);
                        break;
                    case SoundKey.Add:
                        return default;
                    default:
                        SetGain(Nudged(equalizer.Settings.Gains[band], key, BandLimit), band);
                        break;
                }
                return new(true, target);
            case SoundTarget.Point { Id: var id } when Point(id) is { } point:
                switch (key)
                {
                    case SoundKey.Left or SoundKey.Right when isControl:
                        var row = equalizer.Settings.Points.OrderBy(other => other.Frequency).ToList();
                        var at = Math.Clamp(row.IndexOf(point) + (key == SoundKey.Right ? 1 : -1), 0, row.Count - 1);
                        return new(true, new SoundTarget.Point(row[at].Id));
                    case SoundKey.Left or SoundKey.Right:
                        SetPoint(point with { Frequency = SoundWords.Tidy(point.Frequency * Math.Pow(2, key == SoundKey.Right ? 1 / 12.0 : -1 / 12.0)) });
                        break;
                    case SoundKey.Up or SoundKey.Down:
                        if (point.Kind.HasGain()) SetPoint(point with { Gain = Nudged(point.Gain, key, PointLimit) });
                        break;
                    case SoundKey.PageUp or SoundKey.PageDown:
                        Sharpen(id, key == SoundKey.PageUp ? 1.2 : 1 / 1.2);
                        break;
                    case SoundKey.Zero:
                        SetToZero(target);
                        break;
                    case SoundKey.Add:
                        return new(true, AddPoint() ?? target);
                    case SoundKey.Remove:
                        return new(true, RemovePoint(id));
                }
                return new(true, target);
            default:
                return default;
        }
    }

    private static double Nudged(double gain, SoundKey key, double limit)
    {
        var step = key switch { SoundKey.Up => 0.5, SoundKey.Down => -0.5, SoundKey.PageUp => 3, _ => -3 };
        return Math.Clamp(Math.Round((gain + step) * 2, MidpointRounding.AwayFromZero) / 2, -limit, limit);
    }
}
