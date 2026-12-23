using System.Text;
using System.Text.Json;
using System.Text.Json.Nodes;
using BoomBoom.Logic;
using Xunit;

namespace BoomBoom.Logic.Tests;

/// <summary>From the Swift's ParametricEqualizerTests: points, presets, the text it is exchanged in, a sound per output.</summary>
public class ParametricEqualizerTests
{
    private static bool Near(double a, double b, double tolerance = 0.01) => Math.Abs(a - b) < tolerance;

    [Fact]
    public void APointKeepsItsValuesInRange()
    {
        var store = Sound.Store();
        var point = store.AddPoint(EqualizerPoints.New(frequency: 3, gain: 40, q: 0))!;
        Assert.True(point.Frequency == 20 && point.Gain == 18 && point.Q == 0.1);
        store.SetPoint(point with { Frequency = 90_000, Gain = double.NegativeInfinity, Q = double.NaN });
        point = store.Settings.Points[0];
        Assert.True(point.Frequency == 20_000 && point.Gain == 18 && point.Q == 0.1);
        var storage = new InMemoryKeyValueStore();
        storage.Set("sound.settings", """{"mode":"parametric","points":[{"id":7,"kind":"notch","isEnabled":true,"frequency":1e300,"gain":-99,"q":500}]}""");
        var loaded = Sound.Store(storage).Settings.Points[0];
        Assert.True(loaded.Frequency == 20_000 && loaded.Gain == -18 && loaded.Q == 12);
    }

    [Fact]
    public void PointsAndSlidersAreKeptApart()
    {
        var store = Sound.Store();
        store.SetGain(6, 5);
        var point = store.AddPoint(EqualizerPoints.New(frequency: 1000, gain: -9, q: 2))!;
        Assert.True(store.Settings.Mode == EqualizerMode.Parametric && store.Settings.IsEnabled);
        Assert.True(Near(store.Response([1000])[0], -9));
        store.SetMode(EqualizerMode.Graphic);
        Assert.True(Near(store.Response([1000])[0], 6));
        store.SetMode(EqualizerMode.Parametric);
        Assert.Equal([point], store.Settings.Points);
        Assert.Equal(6, store.Settings.Gains[5]);
        store.SetPoint(point with { Gain = 4 });
        Assert.True(Near(store.Response([1000])[0], 4));
        store.SetAutoHeadroomEnabled(true);
        Assert.True(Near(store.Headroom, 4, 0.11));
        store.RemovePoint(point.Id);
        store.SetFullSoundEnabled(false);
        Assert.Empty(store.Settings.Points);
        Assert.True(store.IsTransparent);
        store.SetGain(3, 0);
        Assert.Equal(EqualizerMode.Graphic, store.Settings.Mode);
    }

    [Fact]
    public void ThereAreNeverMoreThanSixteenPoints()
    {
        var storage = new InMemoryKeyValueStore();
        var store = Sound.Store(storage);
        for (var i = 0; i < 16; i++) Assert.NotNull(store.AddPoint());
        Assert.Null(store.AddPoint());
        Assert.Equal(16, store.Settings.Points.Count);
        // Nor from what is stored: too many, one twice, and one of a kind this version does not know.
        var points = new JsonArray();
        for (var i = 0; i < 20; i++)
        {
            points.Add(JsonNode.Parse($$"""{"id":{{i + 1}},"kind":"{{(i == 0 ? "tilt" : "bell")}}","isEnabled":true,"frequency":{{100 + i}},"gain":0,"q":1}"""));
        }
        points.Insert(2, points[1]!.DeepClone());
        storage.Set("sound.settings", new JsonObject { ["mode"] = "parametric", ["points"] = points }.ToJsonString());
        var loaded = Sound.Store(storage).Settings;
        Assert.True(loaded.Mode == EqualizerMode.Parametric && loaded.Points.Count == 16);
        Assert.Equal(16, loaded.Points.Select(p => p.Id).Distinct().Count());
    }

    [Fact]
    public void EverythingIsSetInOneGo()
    {
        var sink = new RecordingSink();
        var store = Sound.Store(sink: sink);
        store.AddPoint(EqualizerPoints.New(gain: 6));
        store.SetBoost(6);
        var mine = store.SaveCurrentAsPreset("Mine");
        store.Select(EqualizerPreset.BuiltIn[1]);
        var before = sink.All.Count;
        store.Select(mine);
        Assert.Equal(before + 1, sink.All.Count);
        Assert.True(sink.Last.Mode == EqualizerMode.Parametric && sink.Last.Boost == 6);
        Assert.Equal(mine.Points, sink.Last.Points);
    }

    [Fact]
    public void AnUntouchedSoundIsFlatNotCustom()
    {
        var storage = new InMemoryKeyValueStore();
        var store = Sound.Store(storage);
        Assert.Equal("flat", store.SelectedPresetId);
        store.SetGain(5, 1);
        Assert.Null(store.SelectedPresetId);
        Assert.Null(Sound.Store(storage).SelectedPresetId);
    }

    [Fact]
    public void APresetKeepsItsModeAndPoints()
    {
        var storage = new InMemoryKeyValueStore();
        var store = Sound.Store(storage);
        store.SetGain(5, 1);
        store.AddPoint(EqualizerPoints.New(PointKind.LowShelf, 90, 5));
        var mine = store.SaveCurrentAsPreset("Mine");
        Assert.Equal(mine.Id, store.SelectedPresetId);
        store.SetMode(EqualizerMode.Graphic);
        store.Select(EqualizerPreset.BuiltIn[7]);
        Assert.Equal(EqualizerMode.Graphic, store.Settings.Mode);
        Assert.Equal(mine.Points, store.Settings.Points);

        var again = Sound.Store(storage);
        Assert.Equal(mine, again.Presets[^1]);
        again.Select(again.Presets[^1]);
        Assert.Equal(EqualizerMode.Parametric, again.Settings.Mode);
        Assert.Equal(mine.Points, again.Settings.Points);
        // The sliders stay where Rock had put them.
        Assert.Equal(EqualizerPreset.BuiltIn[7].Gains, again.Settings.Gains);
        Assert.Equal(mine.Id, again.SelectedPresetId);
        again.SetMode(EqualizerMode.Graphic);
        Assert.Equal(EqualizerPreset.BuiltIn[7].Id, again.SelectedPresetId);
        again.OverwritePreset(mine.Id);
        Assert.Equal(EqualizerMode.Graphic, again.Presets[^1].Mode);
        Assert.Empty(again.Presets[^1].Points);
    }

    [Fact]
    public void WhatTodaysAppSavedLoadsAndItCanReadWhatIsSavedNow()
    {
        var storage = new InMemoryKeyValueStore();
        storage.Set("sound.settingsVersion", 2L);
        storage.Set("sound.settings", """{"isEnabled":true,"gains":[1,2,3,4,5,6,7,8,9,10],"boost":7,"isLimiterEnabled":false}""");
        storage.Set("sound.customPresets", """[{"id":"custom-1","name":"Old","gains":[1,2,3,4,5,6,7,8,9,10],"isBuiltIn":false}]""");
        storage.Set("sound.selectedPreset", "custom-1");
        var store = Sound.Store(storage);
        float[] rising = [1, 2, 3, 4, 5, 6, 7, 8, 9, 10];
        Assert.Equal(rising, store.Settings.Gains);
        Assert.True(store.Settings.Boost == 7 && !store.Settings.IsLimiterEnabled);
        Assert.True(store.Settings.Mode == EqualizerMode.Graphic && store.Settings.Points.Count == 0);
        Assert.True(store.Presets[^1].Mode == EqualizerMode.Graphic && store.Presets[^1].Name == "Old");
        Assert.Equal("custom-1", store.SelectedPresetId);

        store.AddPoint(EqualizerPoints.New(gain: 3));
        store.SaveCurrentAsPreset("New");
        // Today's app takes these keys and ignores the others.
        var presets = JsonNode.Parse(storage.GetString("sound.customPresets")!)!.AsArray();
        Assert.Equal(["Old", "New"], presets.Select(p => p!["name"]!.GetValue<string>()));
        Assert.All(presets, p => Assert.Equal(10, p!["gains"]!.AsArray().Count));
        var settings = JsonNode.Parse(storage.GetString("sound.settings")!)!;
        Assert.Equal(rising, settings["gains"]!.AsArray().Select(g => g!.GetValue<float>()));
        Assert.Equal(7, settings["boost"]!.GetValue<float>());
    }

    [Fact]
    public void ResetClearsBothAndStaysWhereTheListenerIs()
    {
        var store = Sound.Store();
        store.SetGain(5, 1);
        store.AddPoint();
        store.Reset();
        Assert.True(store.Settings.Mode == EqualizerMode.Parametric && store.Settings.Points.Count == 5);
        Assert.All(store.Settings.Points, p => Assert.Equal(0, p.Gain));
        Assert.All(store.Settings.Gains, gain => Assert.Equal(0, gain));
        Assert.Equal("flat", store.SelectedPresetId);
        store.SetFullSoundEnabled(false);
        Assert.True(store.IsTransparent);
    }

    [Fact]
    public void TheMeterTellsWhatTheAmplifierGives()
    {
        var loop = new TestLoop();
        loop.Run(() =>
        {
            var sink = new RecordingSink { Loudness = new SoundLoudness(-16, -9.5f) };
            var store = Sound.Store(sink: sink, time: loop);
            store.StartMetering();
            Assert.True(loop.Eventually(() => store.Meter.State.Value.Loudness is not null));
            Assert.Equal(6.5f, store.Meter.State.Value.Loudness?.Gain);
            store.StopMetering();
            Assert.Null(store.Meter.State.Value.Loudness);
        });
    }

    /// <summary>Laid out as AutoEq writes it, with the line ends and the mark a Windows editor leaves.</summary>
    private const string AutoEq = "\uFEFFPreamp: -6.2 dB\r\nFilter 1: ON LSC Fc 105 Hz Gain 5.5 dB Q 0.70\r\n"
        + "Filter 2: ON PK Fc 2210 Hz Gain -3.4 dB Q 1.42\r\nFilter 3: ON HSC Fc 10000 Hz Gain -2.0 dB Q 0.70\r\n";

    [Fact]
    public void ACorrectionBecomesASelectedPreset()
    {
        var store = Sound.Store();
        store.SetBoost(3);
        store.SetGain(2, 0);
        var result = store.ImportPreset(Sound.Utf8(AutoEq), "Some Headphones.txt");
        Assert.True(result.Note is null && result.Preset.Name == "Some Headphones" && !result.Preset.IsBuiltIn);
        Assert.Equal(result.Preset.Id, store.SelectedPresetId);
        Assert.Equal(result.Preset, store.Presets[^1]);
        Assert.True(store.Settings.Mode == EqualizerMode.Parametric && store.Settings.IsEnabled && store.Settings.Preamp == -6.2f);
        Assert.True(store.Settings.Boost == 3 && store.Settings.Gains[0] == 2);
        Assert.Equal(
            ["LowShelf 105.0 5.5 0.7 True", "Bell 2210.0 -3.4 1.42 True", "HighShelf 10000.0 -2.0 0.7 True"],
            Sound.Content(store.Settings.Points));
        Assert.Equal("Imported", store.ImportPreset(Sound.Utf8(AutoEq)).Preset.Name);
    }

    [Fact]
    public void EveryWayOfWritingAFilterIsRead()
    {
        var text = """
            # Equalizer APO
            Preamp: -2 dB
            preamp: -1,5 dB
            Filter  1: ON  PEQ      Fc    63,5 Hz   Gain  -3,0 dB  Q  4,00
            Filter: ON PK Fc 1,000 Hz Gain 3 dB BW Oct 1
            Filter 3: ON LS Fc 100Hz Gain 2.5dB
            Filter 4: OFF HS Fc 8000 Hz Gain 1.0 dB Q 0.9
            Filter 5: ON LP Fc 18000 Hz
            Filter 6: ON LPQ Fc 17000 Hz Q 0.5
            Filter 7: ON HP Fc 25 Hz   # rumble
            Filter 8: ON HPQ Fc 30 Hz Q 1.1
            Filter 9: ON NO Fc 50 Hz
            Filter 10: OFF None
            Channel: all
            """;
        foreach (var data in new[] { Sound.Utf8(text), [.. Encoding.Unicode.GetPreamble(), .. Encoding.Unicode.GetBytes(text)] })
        {
            var read = EqualizerText.Read(data);
            Assert.Equal(-3.5f, read.Preamp);
            Assert.Null(read.Note());
            var expected = new (PointKind, double, double, double, bool)[]
            {
                (PointKind.Bell, 63.5, -3, 4, true), (PointKind.Bell, 1000, 3, 1.4142135, true),
                (PointKind.LowShelf, 100, 2.5, 0.70710677, true), (PointKind.HighShelf, 8000, 1, 0.9, false),
                (PointKind.HighCut, 18000, 0, 0.70710677, true), (PointKind.HighCut, 17000, 0, 0.5, true),
                (PointKind.LowCut, 25, 0, 0.70710677, true), (PointKind.LowCut, 30, 0, 1.1, true),
                (PointKind.Notch, 50, 0, 12, true),
            };
            Assert.Equal(expected.Length, read.Points.Count);
            foreach (var ((kind, frequency, gain, q, isEnabled), point) in expected.Zip(read.Points))
            {
                Assert.Equal((kind, frequency, gain, isEnabled), (point.Kind, point.Frequency, point.Gain, point.IsEnabled));
                Assert.Equal(q, point.Q, 1e-6);
            }
        }
    }

    [Fact]
    public void WhatIsNoCorrectionSaysSoAndChangesNothing()
    {
        var sink = new RecordingSink();
        var store = Sound.Store(sink: sink);
        store.SetGain(4, 3);
        var settings = store.Settings;
        var presets = store.Presets;
        var count = sink.All.Count;
        byte[] picture =
        [
            0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0, 0, 0, 0x0D,
            .. Enumerable.Range(0, 4000).Select(i => unchecked((byte)(i * 37))),
        ];
        var wrong = new (byte[], EqualizerTextException.Problem)[]
        {
            (Sound.Utf8("GraphicEQ: 20 -1.2; 21 -1.3; 22 -1.4"), EqualizerTextException.Problem.Graphic),
            ([], EqualizerTextException.Problem.Empty), (Sound.Utf8(" \r\n\n"), EqualizerTextException.Problem.Empty),
            (picture, EqualizerTextException.Problem.NotText),
            ([.. Enumerable.Repeat((byte)0x41, 5_000_000)], EqualizerTextException.Problem.TooLarge),
            (Sound.Utf8("Dear diary, today: rain."), EqualizerTextException.Problem.NoFilters),
            (Sound.Utf8("Channel: L\nFilter: ON PK Fc 100 Hz Gain 3 dB Q 1"), EqualizerTextException.Problem.PerChannel),
            (Sound.Utf8("Filter 1: ON PK Fc nan Hz Gain 3 dB Q 1\nFilter 2: ON PK Fc 100 Hz Gain inf dB Q 1"), EqualizerTextException.Problem.NoFilters),
        };
        foreach (var (data, problem) in wrong)
        {
            var thrown = Assert.Throws<EqualizerTextException>(() => store.ImportPreset(data, "x.txt"));
            Assert.Equal(problem, thrown.Kind);
            Assert.EndsWith(".", thrown.Message);
        }
        Assert.Equal(settings, store.Settings);
        Assert.Equal(presets, store.Presets);
        Assert.Equal(count, sink.All.Count);
    }

    [Fact]
    public void ALineOfNothingButColonsIsNoFilter()
    {
        foreach (var text in new[] { ":\n", "::\n", " : # x\n" })
        {
            var thrown = Assert.Throws<EqualizerTextException>(() => EqualizerText.Read(Sound.Utf8(text)));
            Assert.Equal(EqualizerTextException.Problem.NoFilters, thrown.Kind);
        }
        var read = EqualizerText.Read(Sound.Utf8("Filter 1: ON PK Fc 100 Hz Gain 3 dB Q 1\n:\n"));
        Assert.True(read.Points.Count == 1 && read.LinesLeftOut == 1);
    }

    [Fact]
    public void NoJumbleOfAwkwardLinesEndsTheApp()
    {
        var nines = new string('9', 400);
        string[] pieces =
        [
            "", ":", "::", " ", "\t", "#", "Filter", "Filter 1:", "Filter 1: ON", "Filter 1: ON PK Fc", "Preamp:",
            "Preamp: dB", $"Preamp: {nines}", "Preamp: 1e308 dB", "Channel:", "GraphicEQ", "\0",
            "Filter 1: ON PK Fc nan Hz Gain inf dB Q 0", $"Filter 1: ON PK Fc {nines} Hz Gain 1 dB Q 1",
            "Filter 1: ON PK Fc 100 Hz Gain 1e300 dB BW Oct 1e9", "Filter 1: ON PK Fc 100 Hz Gain 3 dB Q 1",
        ];
        var random = new Random(1);
        for (var round = 0; round < 500; round++)
        {
            var lines = Enumerable.Range(0, 1 + random.Next(8))
                .Select(_ => pieces[random.Next(pieces.Length)] + (random.Next(4) == 0 ? pieces[random.Next(pieces.Length)] : ""))
                .ToArray();
            EqualizerFile read;
            try
            {
                read = EqualizerText.Read(Sound.Utf8(string.Join('\n', lines)));
            }
            catch (EqualizerTextException)
            {
                continue;
            }
            Assert.True(read.Points.Count <= EqualizerPoint.Limit);
            Assert.All(read.Points, p => Assert.True(
                p.Frequency is >= 20 and <= 20_000 && p.Gain is >= -18 and <= 18 && p.Q is >= 0.1 and <= 12, string.Join('|', lines)));
        }
    }

    [Fact]
    public void WhatCouldNotBeTakenAsItWasIsSaid()
    {
        var store = Sound.Store();
        string[] lines =
        [
            "Preamp: -20 dB", "Filter 1: ON AP Fc 900 Hz Q 1",
            .. Enumerable.Range(2, 20).Select(i => $"Filter {i}: ON PK Fc {i * 100} Hz Gain {(i == 2 ? 30 : 1)} dB Q 1"),
        ];
        var result = store.ImportPreset(Sound.Utf8(string.Join('\n', lines)));
        Assert.True(store.Settings.Points.Count == 16 && store.Settings.Points[0].Gain == 18 && store.Settings.Preamp == -12);
        Assert.Equal(
            "It has 20 filters; the first 16 are used. One line could not be used. "
            + "Some values were beyond the equaliser's range and were brought into it.", result.Note);
        Assert.Equal(result.Preset.Id, store.SelectedPresetId);
    }

    [Fact]
    public void WhatIsWrittenReadsBackTheSame()
    {
        var store = Sound.Store();
        store.SetPreamp(-4.3f);
        foreach (var (kind, index) in Enum.GetValues<PointKind>().Select((kind, index) => (kind, index)))
        {
            var hasGain = kind is PointKind.Bell or PointKind.LowShelf or PointKind.HighShelf;
            store.AddPoint(EqualizerPoints.New(
                kind, 31.7 * Math.Pow(2.9, index), hasGain ? -7.77 + index * 5 : 0, 0.31 + index * 1.9, index != 2));
        }
        var read = EqualizerText.Read(Sound.Utf8(store.PointsAsText));
        Assert.Equal(-4.3f, read.Preamp);
        Assert.Equal(Sound.Content(store.Settings.Points), Sound.Content(read.Points));
        Assert.StartsWith("Preamp: -4.3 dB\nFilter 1: ON PK Fc 31.7 Hz Gain -7.77 dB Q 0.31\n", store.PointsAsText);
    }

    // A sound for each output

    [Fact]
    public void OneSoundForAllUntilAskedOtherwise()
    {
        var storage = new RecordingStorage();
        var store = Sound.Store(storage);
        store.OutputChanged("Speakers");
        store.SetBoost(3);
        store.OutputChanged("Buds");
        Assert.True(store.Output == "Buds" && store.Settings.Boost == 3);
        store.SetBoost(5);
        store.OutputChanged("Speakers");
        Assert.Equal(5, store.Settings.Boost);
        Assert.DoesNotContain(storage.Keys, key => key.StartsWith("sound.output"));
    }

    [Fact]
    public void EachOutputGetsItsOwnSoundBack()
    {
        var storage = new InMemoryKeyValueStore();
        var sink = new RecordingSink();
        var store = Sound.Store(storage, sink);
        store.OutputChanged("Speakers");
        store.SetKeepsSoundPerOutput(true);
        store.Select(EqualizerPreset.BuiltIn[1]);
        store.SetBoost(6);
        // Met for the first time: it carries on with what was playing.
        store.OutputChanged("Buds");
        Assert.True(store.Settings.Boost == 6 && store.SelectedPresetId == EqualizerPreset.BuiltIn[1].Id);
        var correction = store.ImportPreset(Sound.Utf8(AutoEq)).Preset;
        store.SetBoost(0);
        store.SetLoudnessNormalizationEnabled(true);
        store.OutputChanged("Speakers");
        Assert.True(store.Settings.Boost == 6 && store.Settings.Mode == EqualizerMode.Graphic && store.Settings.Preamp == 0);
        Assert.Equal(EqualizerPreset.BuiltIn[1].Id, store.SelectedPresetId);
        Assert.True(store.Settings.IsLoudnessNormalizationEnabled);
        Assert.Equal(store.Profile, sink.Last);

        // The next launch begins on the other output.
        var next = Sound.Store(storage);
        next.OutputChanged("Buds");
        Assert.True(next.KeepsSoundPerOutput && next.Settings.Boost == 0);
        Assert.Equal(correction.Points, next.Settings.Points);
        next.DeletePreset(correction.Id);
        next.OutputChanged("Speakers");
        next.OutputChanged("Buds");
        Assert.Null(next.SelectedPresetId);
        Assert.Equal(correction.Points, next.Settings.Points);
        // Nowhere to play, then back.
        next.OutputChanged(null);
        next.SetBoost(9);
        next.OutputChanged("Buds");
        Assert.Equal(0, next.Settings.Boost);
    }

    [Fact]
    public void TheLastTwentyOutputsAreKept()
    {
        var storage = new RecordingStorage();
        var store = Sound.Store(storage);
        store.SetKeepsSoundPerOutput(true);
        for (var index = 0; index < 25; index++)
        {
            store.OutputChanged($"{index}");
            store.SetBoost(index / 4f);
            if (index % 5 == 0) store.OutputChanged("0");
        }
        Assert.Equal(20, storage.Keys.Count(key => key.StartsWith("sound.output.")));
        store.OutputChanged("0");
        Assert.Equal(0, store.Settings.Boost);
        store.OutputChanged("24");
        Assert.Equal(6, store.Settings.Boost);
    }
}
