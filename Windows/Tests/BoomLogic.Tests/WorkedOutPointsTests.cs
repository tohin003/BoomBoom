using System.Diagnostics;
using BoomBoom.Logic;
using Xunit;

namespace BoomBoom.Logic.Tests;

/// <summary>From the Swift: Parametric starts with the sound of the ten sliders; and the switch "Full sound".</summary>
public class WorkedOutPointsTests
{
    private static readonly float[] DualBoost = [6, 5, 4, 2.5f, 1, 1, 2.5f, 4, 5, 6];

    private const string Amplifier = """
        "preamp":6,"bass":0,"treble":0,"boost":3,"isLimiterEnabled":false,"isAutoHeadroomEnabled":false,"deepBass":0.2,"air":0,"balance":0,"width":1.2,"crossfeed":0,"isSpatialEnabled":false
        """;

    /// <summary>What today's app left on the owner's Mac: Parametric without a point, and a sound of their own made with the sliders.</summary>
    private static RecordingStorage OwnersDefaults()
    {
        var storage = new RecordingStorage();
        storage.Set("sound.settingsVersion", 2L);
        storage.Set("sound.settings", $$"""{"isEnabled":true,"mode":"parametric","points":[],"gains":[6,5,4,2.5,1,1,2.5,4,5,6],{{Amplifier}},"isLoudnessNormalizationEnabled":false,"isHeadTrackingEnabled":true}""");
        storage.Set("sound.customPresets", $$$"""[{"id":"custom-dual","name":"dual-boost","gains":[6,5,4,2.5,1,1,2.5,4,5,6],"isBuiltIn":false,"mode":"graphic","points":[],"sound":{{{{Amplifier}}}}}]""");
        return storage;
    }

    /// <summary>The most the two ways of making the sound differ, 30 Hz to 16 kHz.</summary>
    private static double Difference(SoundSettings settings)
    {
        var places = Enumerable.Range(0, 200).Select(i => 30 * Math.Pow(16_000 / 30.0, i / 199.0)).ToArray();
        var sliders = (settings with { Mode = EqualizerMode.Graphic }).Response(Sound.Math, places);
        var dots = (settings with { Mode = EqualizerMode.Parametric }).Response(Sound.Math, places);
        return sliders.Zip(dots, (a, b) => Math.Abs(a - b)).Max();
    }

    [Fact]
    public void TheOwnersParametricOpensWithTheirSoundAsFiveDots()
    {
        var sink = new RecordingSink();
        var storage = OwnersDefaults();
        storage.Set("sound.selectedPreset", "flat"); // A name that does not fit the sound is not shown.
        var store = Sound.Store(storage, sink);
        Assert.Equal(EqualizerMode.Parametric, store.Settings.Mode);
        Assert.Equal([68.0, 130, 743, 4428, 9000], store.Settings.Points.Select(p => p.Frequency));
        Assert.True(Difference(store.Settings) < 0.6, $"{Difference(store.Settings)}");
        Assert.Equal(store.Profile, sink.Last);
        Assert.True(store.Settings.Preamp == 6 && store.Settings.Boost == 3);
        Assert.Equal("custom-dual", store.SelectedPresetId);
        store.SetMode(EqualizerMode.Graphic);
        Assert.Equal("custom-dual", store.SelectedPresetId);
        Assert.Equal(DualBoost, store.Settings.Gains);
        store.SetMode(EqualizerMode.Parametric);
        Assert.Equal("custom-dual", store.SelectedPresetId);
    }

    [Fact]
    public void EveryBuiltInSoundFitsInTenDots()
    {
        var store = Sound.Store();
        store.SetMode(EqualizerMode.Parametric);
        foreach (var preset in EqualizerPreset.BuiltIn)
        {
            store.Select(preset);
            Assert.Equal(EqualizerMode.Parametric, store.Settings.Mode);
            Assert.Equal(preset.Id, store.SelectedPresetId);
            Assert.InRange(store.Settings.Points.Count, 5, 10);
            Assert.True(Difference(store.Settings) < 1, $"{preset.Name} {Difference(store.Settings)}");
            store.SetMode(EqualizerMode.Graphic);
            Assert.Equal(preset.Id, store.SelectedPresetId);
            Assert.Equal(preset.Gains, store.Settings.Gains);
            store.SetMode(EqualizerMode.Parametric);
        }
    }

    [Fact]
    public void DotsFollowTheSlidersUntilTheListenerMovesOne()
    {
        var store = Sound.Store(OwnersDefaults());
        store.SetMode(EqualizerMode.Graphic);
        store.SetGain(-6, 0);
        store.SetMode(EqualizerMode.Parametric);
        Assert.True(store.Settings.Points.Count >= 5);
        Assert.True(store.Settings.Points[0].Gain < 0 && Difference(store.Settings) < 1);
        // Writing back what is there is no change.
        store.SetPoint(store.Settings.Points[2]);
        Assert.False(store.Settings.HasOwnPoints);
        store.SetPoint(store.Settings.Points[2] with { Gain = 7 });
        var own = store.Settings.Points;
        Assert.True(store.Settings.HasOwnPoints && store.SelectedPresetId is null);
        store.SetMode(EqualizerMode.Graphic);
        store.SetGain(3, 4);
        store.SetMode(EqualizerMode.Parametric);
        Assert.Equal(own, store.Settings.Points);
        Assert.True(store.Settings.HasOwnPoints);
        store.StartAgainFromBands();
        Assert.False(store.Settings.HasOwnPoints);
        Assert.NotEqual(own, store.Settings.Points);
        Assert.True(Difference(store.Settings) < 1);
    }

    [Fact]
    public void TheSoundComesBackByNameAfterStartingAgain()
    {
        var store = Sound.Store(OwnersDefaults());
        Assert.Equal(5, store.Settings.Points.Count);
        store.RemovePoint(store.Settings.Points[4].Id);
        Assert.Null(store.SelectedPresetId);
        store.StartAgainFromBands();
        Assert.Equal("custom-dual", store.SelectedPresetId);
        Assert.Equal(5, store.Settings.Points.Count);
    }

    [Fact]
    public void OwnDotsSurviveARestartAndUntouchedOnesSaveAsBands()
    {
        var storage = OwnersDefaults();
        var store = Sound.Store(storage);
        store.SetBoost(1);
        Assert.Equal(EqualizerMode.Graphic, store.SaveCurrentAsPreset("Softer").Mode);
        Assert.Equal(store.Settings, Sound.Store(storage).Settings);
        Assert.Equal("Softer", Sound.Store(storage).Presets[^1].Name);
        store.AddPoint(EqualizerPoints.New(frequency: 300, gain: 3));
        Assert.Equal(EqualizerMode.Parametric, store.SaveCurrentAsPreset("Mine").Mode);
        var again = Sound.Store(storage);
        Assert.Equal(store.Settings, again.Settings);
        Assert.True(again.Settings.HasOwnPoints && again.Presets[^1].Points.Count == 6);
    }

    [Fact]
    public void AnOutputLeftWithoutDotsGetsThem()
    {
        var storage = OwnersDefaults();
        storage.Set("sound.keepsPerOutput", true);
        storage.Set("sound.output.Buds", $$"""{"settings":{{storage.GetString("sound.settings")}}}""");
        var store = Sound.Store(storage);
        store.Reset();
        store.SetFullSoundEnabled(false);
        store.OutputChanged("Buds");
        Assert.Equal(5, store.Settings.Points.Count);
        Assert.Equal(DualBoost, store.Settings.Gains);
        Assert.Equal("custom-dual", store.SelectedPresetId);
        Assert.False(store.Settings.IsFullSoundEnabled);
    }

    /// <summary>A finger does not wait for it. The fastest of five runs, as other programs take the processor meanwhile.</summary>
    [Fact]
    public void WorkingThemOutIsQuick()
    {
        double Work(IReadOnlyList<float> gains)
        {
            var clock = Stopwatch.StartNew();
            _ = WorkedOutPoints.For(gains, Sound.Math);
            return clock.Elapsed.TotalMilliseconds;
        }
        var slowest = EqualizerPreset.BuiltIn.Max(preset => Enumerable.Range(0, 5).Min(_ => Work(preset.Gains)));
        Assert.True(slowest < 100, $"slowest sound worked out in {slowest} ms");
    }

    [Fact]
    public void FullSoundIsOnFromTheStartAndIndependentOfTheMasterSwitch()
    {
        var sink = new RecordingSink();
        var storage = new InMemoryKeyValueStore();
        var store = Sound.Store(storage, sink);
        Assert.True(store.Settings.IsFullSoundEnabled && !store.Settings.IsEnabled && !store.IsTransparent);
        Assert.True(sink.Last.IsFullSound);
        store.SetComparing(true);
        Assert.False(sink.Last.IsFullSound || sink.Last.IsEnabled);
        Assert.True(store.Settings.IsFullSoundEnabled);
        store.SetComparing(false);
        Assert.True(sink.Last.IsFullSound);
        store.SetFullSoundEnabled(false);
        Assert.True(store.IsTransparent && !store.Settings.IsEnabled);
        store.Select(EqualizerPreset.BuiltIn[7]);
        store.Reset();
        Assert.False(store.Settings.IsFullSoundEnabled);
        Assert.False(Sound.Store(storage).Settings.IsFullSoundEnabled);
        var old = new InMemoryKeyValueStore();
        old.Set("sound.settings", """{"isEnabled":true}""");
        Assert.True(Sound.Store(old).Settings.IsFullSoundEnabled);
    }
}
