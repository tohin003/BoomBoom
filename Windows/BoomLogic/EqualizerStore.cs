using System.Text.Json;
using System.Text.Json.Nodes;
using System.Text.Json.Serialization.Metadata;
using BoomBoom.Core;

namespace BoomBoom.Logic;

public sealed record EqualizerState(
    SoundSettings Settings,
    IReadOnlyList<EqualizerPreset> Presets,
    string? SelectedPresetId,
    IReadOnlyList<string> FavoritePresetIds,
    bool IsComparing,
    bool KeepsSoundPerOutput,
    string? Output,
    bool IsOnOwnSpeakers = false,
    bool IsSeparationEnabled = true)
{
    public IReadOnlyList<EqualizerPreset> Presets { get; init => field = ValueList.Of(value); } = ValueList.Of(Presets);
    public IReadOnlyList<string> FavoritePresetIds { get; init => field = ValueList.Of(value); } = ValueList.Of(FavoritePresetIds);
    public IReadOnlyList<EqualizerPreset> FavoritePresets => [.. Presets.Where(preset => IsFavorite(preset.Id))];
    public bool IsFavorite(string presetId) => FavoritePresetIds.Contains(presetId);
}

/// <summary>An imported correction: the preset it became, and what to tell the listener about it, if anything.</summary>
public sealed record EqualizerImport(EqualizerPreset Preset, string? Note);

/// <summary>What the meters show. Levels in decibels below full scale.</summary>
public sealed record MeterState(
    float Left = LevelMeter.Floor,
    float Right = LevelMeter.Floor,
    float RmsLeft = LevelMeter.Floor,
    float RmsRight = LevelMeter.Floor,
    float HoldLeft = LevelMeter.Floor,
    float HoldRight = LevelMeter.Floor,
    float GainReduction = 0,
    bool IsClipping = false,
    IReadOnlyList<float>? Spectrum = null,
    SoundLoudness? Loudness = null)
{
    public IReadOnlyList<float> Spectrum { get; init; } = Spectrum ?? LevelMeter.Silence;
}

/// <summary>
/// The meters, apart from the settings so that what draws them is redrawn alone. It moves only between
/// <see cref="EqualizerStore.StartMetering"/> and <see cref="EqualizerStore.StopMetering"/>.
/// </summary>
public sealed class LevelMeter
{
    public const float Floor = -60;
    public const float SpectrumFloor = -90;
    public const int SpectrumBands = 48;
    public static readonly (double Min, double Max) SpectrumFrequencies = (20, 20_000);
    internal static readonly IReadOnlyList<float> Silence = [.. Enumerable.Repeat(SpectrumFloor, SpectrumBands)];

    private readonly float[] bars = [.. Silence];
    private long holdLeftUntil, holdRightUntil, clipUntil;

    public Observable<MeterState> State { get; } = new(new MeterState());

    internal void Read(ISoundProcessing sink, double elapsed, long now)
    {
        var old = State.Value;
        var levels = sink.TakeLevels();
        var fall = (float)(26 * elapsed);
        float Falling(float linear, float before) =>
            Math.Max(Math.Max(linear > 0.001f ? 20 * MathF.Log10(linear) : Floor, before - fall), Floor);
        var left = Falling(levels.PeakLeft, old.Left);
        var right = Falling(levels.PeakRight, old.Right);
        float Held(float peak, float hold, ref long until)
        {
            if (peak >= hold)
            {
                until = now + 1500;
                return peak;
            }
            return now >= until ? Math.Max(Math.Max(peak, hold - fall), Floor) : hold;
        }
        if (Math.Max(levels.PeakLeft, levels.PeakRight) > 1.0001f) clipUntil = now + 1000;

        var fresh = sink.Spectrum(SpectrumBands);
        var spectrum = old.Spectrum;
        if (fresh.Length == SpectrumBands)
        {
            var changed = false;
            for (var i = 0; i < SpectrumBands; i++)
            {
                bars[i] = Math.Max(Math.Max(fresh[i], bars[i] - (float)(45 * elapsed)), SpectrumFloor);
                changed |= bars[i] != spectrum[i];
            }
            if (changed) spectrum = bars.ToArray();
        }

        State.Value = new(
            left, right, Falling(levels.RmsLeft, old.RmsLeft), Falling(levels.RmsRight, old.RmsRight),
            Held(left, old.HoldLeft, ref holdLeftUntil), Held(right, old.HoldRight, ref holdRightUntil),
            Math.Max(Math.Max(levels.GainReduction, old.GainReduction - (float)(12 * elapsed)), 0),
            now < clipUntil, spectrum, sink.Loudness);
    }

    internal void Rest()
    {
        Array.Fill(bars, SpectrumFloor);
        holdLeftUntil = holdRightUntil = clipUntil = 0;
        State.Value = new();
    }
}

/// <summary>The sound the listener chose: settings, presets, one sound per output, and the meters.</summary>
public sealed class EqualizerStore
{
    public static readonly (float Min, float Max) GainRange = (-12, 12);
    public static readonly (float Min, float Max) ToneRange = (-12, 12);
    public static readonly (float Min, float Max) BoostRange = (0, 12);
    public static readonly (float Min, float Max) BalanceRange = (-1, 1);
    public static readonly (float Min, float Max) WidthRange = (0, 2);
    public static readonly (float Min, float Max) AmountRange = (0, 1);
    public const double BassFrequency = 100;
    public const double TrebleFrequency = 10_000;
    private const int OutputsKept = 20;

    private const string SettingsKey = "sound.settings", PresetsKey = "sound.customPresets", SelectedKey = "sound.selectedPreset",
        FavoritesKey = "sound.favoritePresets", VersionKey = "sound.settingsVersion", PerOutputKey = "sound.keepsPerOutput",
        OutputsKey = "sound.outputs", SeparationKey = "sound.separation";

    public static IReadOnlyList<EqualizerBand> Bands { get; } =
        [.. new[] { "32", "64", "125", "250", "500", "1K", "2K", "4K", "8K", "16K" }
            .Select((label, i) => new EqualizerBand(i, SoundProfile.BandFrequencies[i], label))];

    private readonly IKeyValueStore storage;
    private readonly ISoundMath math;
    private readonly TimeProvider time;
    private ISoundProcessing? sink;
    /// <summary>The separation the engine was last told.</summary>
    private float? separationTold;
    private PeriodicTimer? timer;
    private int meterClients;

    public EqualizerStore(IKeyValueStore storage, ISoundMath math, TimeProvider? time = null)
    {
        this.storage = storage;
        this.math = math;
        this.time = time ?? TimeProvider.System;

        var settings = Usable(Load(SettingsKey, SoundJson.Default.SoundSettings) ?? new());
        // Automatic headroom was on for everyone before it could be chosen; it starts off once.
        if ((storage.GetLong(VersionKey) ?? 0) < 2)
        {
            settings = settings with { IsAutoHeadroomEnabled = false };
            Save(SettingsKey, settings, SoundJson.Default.SoundSettings);
            storage.Set(VersionKey, 2L);
        }
        settings = settings.BringPointsUpToDate(math);

        var custom = (Load(PresetsKey, SoundJson.Default.ListEqualizerPreset) ?? [])
            .Where(p => p?.Id is not null && p.Name is not null && p.Gains.Count == SoundProfile.BandCount)
            .Select(p => p with { IsBuiltIn = false });
        IReadOnlyList<EqualizerPreset> presets = [.. EqualizerPreset.BuiltIn, .. custom];
        var saved = storage.GetString(SelectedKey);
        var fitting = presets.Where(p => p.Matches(settings)).ToList();
        var selected = (fitting.FirstOrDefault(p => p.Id == saved) ?? fitting.LastOrDefault())?.Id;
        var favorites = (Load(FavoritesKey, SoundJson.Default.ListString) ?? []).Where(id => presets.Any(p => p.Id == id));

        State = new(new EqualizerState(
            settings, presets, selected, [.. favorites], false, storage.GetBoolean(PerOutputKey) ?? false, null,
            IsSeparationEnabled: storage.GetBoolean(SeparationKey) ?? true));
    }

    public Observable<EqualizerState> State { get; }
    public LevelMeter Meter { get; } = new();

    public SoundSettings Settings => State.Value.Settings;
    public IReadOnlyList<EqualizerPreset> Presets => State.Value.Presets;
    public string? SelectedPresetId => State.Value.SelectedPresetId;
    public IReadOnlyList<string> FavoritePresetIds => State.Value.FavoritePresetIds;
    public IReadOnlyList<EqualizerPreset> FavoritePresets => State.Value.FavoritePresets;
    public bool IsComparing => State.Value.IsComparing;
    public bool KeepsSoundPerOutput => State.Value.KeepsSoundPerOutput;
    public string? Output => State.Value.Output;
    /// <summary>The sound goes to the computer's own loudspeakers, as far as that is certain.</summary>
    public bool IsOnOwnSpeakers => State.Value.IsOnOwnSpeakers;
    public bool IsSeparationEnabled => State.Value.IsSeparationEnabled;
    public float Headroom => Settings.Headroom(math);
    public SoundProfile Profile => Settings.Profile(math);
    public bool IsTransparent => Settings.IsTransparent(math);
    public string PointsAsText => EqualizerText.Write(Settings.Preamp, Settings.Points);
    public double[] Response(double[] frequencies) => Settings.Response(math, frequencies);
    /// <summary>The curve of other settings than the ones in use: the graph shows a sound that is off, and one point's own part.</summary>
    public double[] Response(SoundSettings settings, double[] frequencies) => settings.Response(math, frequencies);
    public bool IsFavorite(string presetId) => State.Value.IsFavorite(presetId);

    /// <summary>What the engine is to play now: while comparing, the song as it was made.</summary>
    private SoundProfile Heard =>
        (IsComparing ? Settings with { IsEnabled = false, IsFullSoundEnabled = false } : Settings).Profile(math);

    public void Attach(ISoundProcessing processing)
    {
        sink = processing;
        processing.Apply(Heard);
        separationTold = null;
        TellSeparation();
    }

    public void SetEnabled(bool isEnabled) => Change(s => s with { IsEnabled = isEnabled });

    public void SetGain(float decibels, int band)
    {
        if (band is < 0 or >= SoundProfile.BandCount) return;
        Change(s =>
        {
            var gains = s.Gains.ToArray();
            gains[band] = decibels;
            return s with { Gains = gains, Mode = EqualizerMode.Graphic, IsEnabled = true };
        });
    }

    public void SetPreamp(float decibels) => Change(s => s with { Preamp = decibels });
    public void SetBass(float decibels) => Change(s => s with { Bass = decibels });
    public void SetTreble(float decibels) => Change(s => s with { Treble = decibels });

    /// <summary>The amplifier: 0 is the level as recorded, 12 is four times as much, held under full scale by the limiter.</summary>
    public void SetBoost(float decibels) => Change(s => s with { Boost = decibels });

    /// <summary>-1 is left only, 0 both, 1 right only.</summary>
    public void SetBalance(float balance) => Change(s => s with { Balance = balance });

    /// <summary>0 is mono, 1 as recorded, 2 wide.</summary>
    public void SetWidth(float width) => Change(s => s with { Width = width });

    public void SetDeepBass(float amount) => Change(s => s with { DeepBass = amount });
    public void SetAir(float amount) => Change(s => s with { Air = amount });
    public void SetCrossfeed(float amount) => Change(s => s with { Crossfeed = amount });
    public void SetSpatialEnabled(bool isEnabled) => Change(s => s with { IsSpatialEnabled = isEnabled });
    public void SetLimiterEnabled(bool isEnabled) => Change(s => s with { IsLimiterEnabled = isEnabled });
    public void SetAutoHeadroomEnabled(bool isEnabled) => Change(s => s with { IsAutoHeadroomEnabled = isEnabled });
    public void SetLoudnessNormalizationEnabled(bool isEnabled) => Change(s => s with { IsLoudnessNormalizationEnabled = isEnabled });
    public void SetFullSoundEnabled(bool isEnabled) => Change(s => s with { IsFullSoundEnabled = isEnabled });

    /// <summary>While on, the song plays as it was made and the settings stay. Changing any setting ends it.</summary>
    public void SetComparing(bool isComparing)
    {
        if (isComparing == IsComparing) return;
        State.Value = State.Value with { IsComparing = isComparing };
        sink?.Apply(Heard);
        TellSeparation();
    }

    // Speaker separation

    /// <summary>For this computer, not part of the sound: presets, the sound of each output and Reset leave it alone.</summary>
    public void SetSeparationEnabled(bool isEnabled)
    {
        if (isEnabled == IsSeparationEnabled) return;
        State.Value = State.Value with { IsSeparationEnabled = isEnabled };
        storage.Set(SeparationKey, isEnabled);
        TellSeparation();
    }

    /// <summary>Only the computer's own loudspeakers are separated; headphones and everything unknown get the sound as it is.</summary>
    private void TellSeparation()
    {
        if (sink is null) return;
        var amount = IsSeparationEnabled && IsOnOwnSpeakers && !IsComparing ? 1f : 0f;
        if (amount == separationTold) return;
        separationTold = amount;
        sink.SetSeparation(amount);
    }

    /// <summary>
    /// How far to each side a laptop's loudspeakers stand, from the width of its own screen in millimetres: they lie beside the
    /// keyboard, about 12 mm in from its edges, 56 cm away (as <c>OwnSpeakers.swift</c> has it). 14 when the width is not known or
    /// is not a laptop's.
    /// </summary>
    public static float SpeakerDegrees(double? screenWidth) =>
        screenWidth is > 200 and < 400 ? (float)(Math.Atan((screenWidth.Value / 2 - 12) / 560) * 180 / Math.PI) : 14;

    // Points

    public void SetMode(EqualizerMode mode)
    {
        Change(s => (s with { Mode = mode }).BringPointsUpToDate(math));
        RecognizePreset();
    }

    /// <summary>Gives up the listener's own points for ones that sound as the ten bands do.</summary>
    public void StartAgainFromBands()
    {
        Change(s => s.WorkOutPoints(math) with { Mode = EqualizerMode.Parametric, IsEnabled = true });
        RecognizePreset();
    }

    /// <summary>The point as added, or null when there is no room for it.</summary>
    public EqualizerPoint? AddPoint(EqualizerPoint? point = null)
    {
        var added = EqualizerPoints.Clamped(point ?? EqualizerPoints.New());
        if (Settings.Points.Count >= EqualizerPoint.Limit || Settings.Points.Any(p => p.Id == added.Id)) return null;
        UpdatePoints(points => points.Add(added));
        return added;
    }

    public void SetPoint(EqualizerPoint point) => UpdatePoints(points =>
    {
        var at = points.FindIndex(p => p.Id == point.Id);
        if (at < 0) return;
        var old = points[at];
        points[at] = EqualizerPoints.Clamped(point with
        {
            Frequency = double.IsFinite(point.Frequency) ? point.Frequency : old.Frequency,
            Gain = double.IsFinite(point.Gain) ? point.Gain : old.Gain,
            Q = double.IsFinite(point.Q) ? point.Q : old.Q,
        });
    });

    public void RemovePoint(ulong id) => UpdatePoints(points => points.RemoveAll(p => p.Id == id));

    private void UpdatePoints(Action<List<EqualizerPoint>> change) => Change(s =>
    {
        var points = s.Points.ToList();
        change(points);
        return s with
        {
            Points = points,
            PointsFrom = points.SequenceEqual(s.Points) ? s.PointsFrom : null,
            Mode = EqualizerMode.Parametric,
            IsEnabled = true,
        };
    });

    /// <summary>
    /// Takes a correction as AutoEq writes it, keeps it as a preset named after the file and selects it. Throws
    /// <see cref="EqualizerTextException"/> with nothing changed.
    /// </summary>
    public EqualizerImport ImportPreset(byte[] data, string? name = null)
    {
        var file = EqualizerText.Read(data);
        var sound = Usable(Settings with
        {
            Mode = EqualizerMode.Parametric, Points = file.Points, PointsFrom = null, Preamp = file.Preamp,
        });
        var stem = Path.GetFileNameWithoutExtension(name ?? "").Trim();
        var preset = SavePreset(sound, stem.Length == 0 ? "Imported" : stem);
        return new(preset, file.Note(clampedPreamp: sound.Preamp != file.Preamp));
    }

    // Presets

    public void Select(EqualizerPreset preset)
    {
        if (preset.Gains.Count != SoundProfile.BandCount) return;
        SetSelected(preset.Id);
        Change(s =>
        {
            if (preset.Mode == EqualizerMode.Graphic)
            {
                s = Usable(s with { Gains = preset.Gains });
                if (s.Mode == EqualizerMode.Parametric) s = s.WorkOutPoints(math);
            }
            else
            {
                s = s with { Mode = EqualizerMode.Parametric, Points = preset.Points, PointsFrom = null };
            }
            if (preset.Sound is { } sound) s = sound.Apply(s);
            return s with { IsEnabled = true };
        });
    }

    public EqualizerPreset SaveCurrentAsPreset(string name) => SavePreset(Settings, name);

    public void OverwritePreset(string id)
    {
        if (Custom(id) is not { } old) return;
        var preset = Made(id, old.Name, Settings);
        SetPresets(Presets.Select(p => p.Id == id ? preset : p));
        Select(preset);
    }

    public void RenamePreset(string id, string name)
    {
        var trimmed = name.Trim();
        if (trimmed.Length == 0 || Custom(id) is null) return;
        SetPresets(Presets.Select(p => p.Id == id ? p with { Name = trimmed } : p));
    }

    public void DeletePreset(string id)
    {
        if (Custom(id) is null) return;
        SetFavorite(false, id);
        if (SelectedPresetId == id) SetSelected(null);
        SetPresets(Presets.Where(p => p.Id != id));
    }

    public void SetFavorite(bool isFavorite, string presetId)
    {
        if (Presets.All(p => p.Id != presetId) || IsFavorite(presetId) == isFavorite) return;
        List<string> ids = [.. FavoritePresetIds.Where(id => id != presetId)];
        if (isFavorite) ids.Add(presetId);
        State.Value = State.Value with { FavoritePresetIds = ids };
        Save(FavoritesKey, ids, SoundJson.Default.ListString);
    }

    /// <summary>Flat again; the switches and the kind of equaliser stay as the listener has them.</summary>
    public void Reset()
    {
        SetSelected("flat");
        Change(s => new SoundSettings(
            IsEnabled: s.IsEnabled, Mode: s.Mode, IsLoudnessNormalizationEnabled: s.IsLoudnessNormalizationEnabled,
            IsFullSoundEnabled: s.IsFullSoundEnabled).BringPointsUpToDate(math));
    }

    private EqualizerPreset? Custom(string id) => Presets.FirstOrDefault(p => p.Id == id && !p.IsBuiltIn);

    private static EqualizerPreset Made(string id, string name, SoundSettings from) => new(
        id, name, from.Gains, false, PresetSound.Of(from),
        from.HasOwnPoints ? EqualizerMode.Parametric : EqualizerMode.Graphic,
        from.HasOwnPoints ? from.Points : null);

    private EqualizerPreset SavePreset(SoundSettings sound, string name)
    {
        var trimmed = name.Trim();
        var preset = Made($"custom-{Guid.NewGuid()}", trimmed.Length == 0 ? "My preset" : trimmed, sound);
        SetPresets(Presets.Append(preset));
        Select(preset);
        return preset;
    }

    private void SetPresets(IEnumerable<EqualizerPreset> presets)
    {
        List<EqualizerPreset> all = [.. presets];
        State.Value = State.Value with { Presets = all };
        Save(PresetsKey, [.. all.Where(p => !p.IsBuiltIn)], SoundJson.Default.ListEqualizerPreset);
    }

    private void SetSelected(string? id)
    {
        State.Value = State.Value with { SelectedPresetId = id };
        SaveSelected(id);
    }

    private void SaveSelected(string? id)
    {
        if (id is null) storage.Remove(SelectedKey);
        else storage.Set(SelectedKey, id);
    }

    private void RecognizePreset()
    {
        if (SelectedPresetId is not null || Presets.LastOrDefault(p => p.Matches(Settings)) is not { } match) return;
        SetSelected(match.Id);
        KeepSoundForOutput();
    }

    // One sound per output

    public void SetKeepsSoundPerOutput(bool keeps)
    {
        if (keeps == KeepsSoundPerOutput) return;
        State.Value = State.Value with { KeepsSoundPerOutput = keeps };
        storage.Set(PerOutputKey, keeps);
        KeepSoundForOutput();
    }

    /// <summary>
    /// The sound now goes to the device of this name (null: to none). With a sound per output, the one kept for it
    /// comes back; a device met for the first time carries on with what was playing. The name is never for a log.
    /// </summary>
    public void OutputChanged(string? deviceName, bool isOwnSpeaker = false)
    {
        State.Value = State.Value with { IsOnOwnSpeakers = isOwnSpeaker };
        BringBackSoundOf(deviceName);
        TellSeparation();
    }

    private void BringBackSoundOf(string? deviceName)
    {
        if (deviceName == Output) return;
        KeepSoundForOutput();
        State.Value = State.Value with { Output = deviceName };
        if (KeepsSoundPerOutput && deviceName is not null
            && Load(OutputKey(deviceName), SoundJson.Default.KeptSound) is { Settings: { Gains.Count: SoundProfile.BandCount } sound } kept)
        {
            SetSelected(Presets.Any(p => p.Id == kept.PresetId) ? kept.PresetId : null);
            // These two are about the listener, not about the device.
            Change(now => Usable(sound with
            {
                IsLoudnessNormalizationEnabled = now.IsLoudnessNormalizationEnabled,
                IsFullSoundEnabled = now.IsFullSoundEnabled,
            }).BringPointsUpToDate(math));
            RecognizePreset();
        }
        KeepSoundForOutput();
    }

    private static string OutputKey(string deviceName) => $"sound.output.{deviceName}";

    private void KeepSoundForOutput()
    {
        if (!KeepsSoundPerOutput || Output is not { } name) return;
        Save(OutputKey(name), new KeptSound(Settings, SelectedPresetId), SoundJson.Default.KeptSound);
        var names = Load(OutputsKey, SoundJson.Default.ListString) ?? [];
        if (names.FirstOrDefault() == name) return;
        names.Remove(name);
        names.Insert(0, name);
        foreach (var old in names.Skip(OutputsKept)) storage.Remove(OutputKey(old));
        Save(OutputsKey, [.. names.Take(OutputsKept)], SoundJson.Default.ListString);
    }

    // Meters

    /// <summary>Screens that draw meters call this when they appear and <see cref="StopMetering"/> when they go.</summary>
    public void StartMetering()
    {
        if (++meterClients == 1) _ = RunMeter();
    }

    public void StopMetering()
    {
        if (meterClients == 0 || --meterClients > 0) return;
        timer?.Dispose();
        timer = null;
        Meter.Rest();
    }

    private async Task RunMeter()
    {
        var mine = timer = new PeriodicTimer(TimeSpan.FromMilliseconds(33), time);
        var last = time.GetTimestamp();
        while (await mine.WaitForNextTickAsync() && mine == timer)
        {
            var now = time.GetTimestamp();
            var elapsed = Math.Min(time.GetElapsedTime(last, now).TotalSeconds, 0.25);
            last = now;
            try
            {
                if (sink is not null) Meter.Read(sink, elapsed, time.Now());
            }
            catch (Exception e) when (e is not OperationCanceledException)
            {
                // One reading that cannot be taken must not stop the meters.
            }
        }
    }

    private void Change(Func<SoundSettings, SoundSettings> change)
    {
        var next = Usable(change(Settings));
        if (next == Settings)
        {
            SetComparing(false);
            return;
        }
        var selected = SelectedPresetId;
        if (selected is not null && Presets.FirstOrDefault(p => p.Id == selected)?.Matches(next) != true)
        {
            selected = null;
            SaveSelected(null);
        }
        State.Value = State.Value with { Settings = next, SelectedPresetId = selected, IsComparing = false };
        Save(SettingsKey, next, SoundJson.Default.SoundSettings);
        KeepSoundForOutput();
        sink?.Apply(Heard);
        TellSeparation();
    }

    /// <summary>Every value within its range, whatever a screen or a file gave.</summary>
    private static SoundSettings Usable(SoundSettings s)
    {
        static float Within(float value, (float Min, float Max) range, float otherwise = 0) =>
            float.IsNaN(value) ? otherwise : Math.Clamp(value, range.Min, range.Max);
        return s with
        {
            Gains = s.Gains.Count == SoundProfile.BandCount
                ? [.. s.Gains.Select(gain => Within(gain, GainRange))]
                : new float[SoundProfile.BandCount],
            Preamp = Within(s.Preamp, GainRange),
            Bass = Within(s.Bass, ToneRange),
            Treble = Within(s.Treble, ToneRange),
            Boost = Within(s.Boost, BoostRange),
            Balance = Within(s.Balance, BalanceRange),
            Width = Within(s.Width, WidthRange, 1),
            DeepBass = Within(s.DeepBass, AmountRange),
            Air = Within(s.Air, AmountRange),
            Crossfeed = Within(s.Crossfeed, AmountRange),
        };
    }

    private T? Load<T>(string key, JsonTypeInfo<T> type) where T : class
    {
        if (storage.GetString(key) is not { } text) return null;
        try
        {
            var node = JsonNode.Parse(text);
            DropNulls(node);
            return node?.Deserialize(type);
        }
        catch (Exception e) when (e is JsonException or NotSupportedException or InvalidOperationException or ArgumentException)
        {
            // What cannot be read may have held the listener's own sounds: it is kept before anything overwrites it.
            storage.Set(key + ".damaged", text);
            return null;
        }
    }

    // A null in place of a number would otherwise lose everything saved beside it; without it the default applies.
    private static void DropNulls(JsonNode? node)
    {
        if (node is JsonObject fields)
        {
            foreach (var key in fields.Where(f => f.Value is null).Select(f => f.Key).ToList()) fields.Remove(key);
            foreach (var (_, value) in fields) DropNulls(value);
        }
        else if (node is JsonArray items)
        {
            for (var i = items.Count - 1; i >= 0; i--)
            {
                if (items[i] is null) items.RemoveAt(i);
                else DropNulls(items[i]);
            }
        }
    }

    private void Save<T>(string key, T value, JsonTypeInfo<T> type) => storage.Set(key, JsonSerializer.Serialize(value, type));
}
