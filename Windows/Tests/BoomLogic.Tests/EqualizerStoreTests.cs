using System.Text.Json;
using BoomBoom.Logic;
using Xunit;

namespace BoomBoom.Logic.Tests;

/// <summary>From Android's EqualizerStoreTests, without head tracking.</summary>
public class EqualizerStoreTests
{
    private static bool Near(double a, double b, double tolerance) => Math.Abs(a - b) < tolerance;

    [Fact]
    public void ABandBoostShowsInTheCurveAtItsFrequency()
    {
        var store = Sound.Store();
        store.SetGain(6, 5);
        Assert.True(store.Settings.IsEnabled);
        var curve = store.Response([1000, 100, 10_000]);
        Assert.True(Near(curve[0], 6, 0.05));
        Assert.True(Math.Abs(curve[1]) < 0.3);
        Assert.True(Math.Abs(curve[2]) < 0.3);
    }

    [Fact]
    public void OffMeansFlat()
    {
        var store = Sound.Store();
        store.SetFullSoundEnabled(false);
        store.Select(EqualizerPreset.BuiltIn[1]);
        store.SetEnabled(false);
        Assert.All(store.Response([50, 1000]), value => Assert.Equal(0, value));
        Assert.True(store.IsTransparent);
    }

    [Fact]
    public void ShelvesReachTheirGainAtTheExtremes()
    {
        var store = Sound.Store();
        store.SetEnabled(true);
        store.SetBass(9);
        store.SetTreble(4);
        var curve = store.Response([20, 20_000, 1000]);
        Assert.True(Near(curve[0], 9, 0.5));
        Assert.True(Near(curve[1], 4, 0.5));
        Assert.True(Math.Abs(curve[2]) < 0.6);
        // Auto headroom, when asked for, follows the highest point of the whole curve.
        Assert.Equal(0, store.Headroom);
        store.SetAutoHeadroomEnabled(true);
        Assert.True(Near(store.Headroom, 9, 0.15));
        Assert.Equal(store.Headroom, store.Settings.Profile(Sound.Math).Headroom);
        Assert.Equal(store.Headroom, store.Profile.Headroom);
    }

    [Fact]
    public void TenBandsSetAlikeGiveALevelCurve()
    {
        var store = Sound.Store();
        for (var band = 0; band < 10; band++) store.SetGain(6, band);
        var centres = EqualizerStore.Bands.Select(b => (double)b.Frequency).ToArray();
        Assert.All(store.Response(centres), value => Assert.True(Math.Abs(value - 6) < 0.01));
        var between = store.Response([45, 90, 177, 354, 707, 1414, 2828, 5657, 11_314]);
        Assert.All(between, value => Assert.True(Math.Abs(value - 6) < 0.4));
        store.SetAutoHeadroomEnabled(true);
        Assert.True(store.Headroom >= 6 && store.Headroom < 6.5);
    }

    [Fact]
    public void ComparingPlaysTheSongAsMadeAndLeavesTheSettingsAlone()
    {
        var sink = new RecordingSink();
        var store = Sound.Store(sink: sink);
        store.SetGain(6, 2);
        store.SetBoost(4);
        Assert.True(sink.Last.IsEnabled);
        store.SetComparing(true);
        Assert.True(store.IsComparing);
        Assert.False(sink.Last.IsEnabled);
        Assert.True(store.Settings.IsEnabled && store.Settings.Boost == 4);
        store.SetComparing(false);
        Assert.Equal(store.Profile, sink.Last);
        // Touching a control ends the comparison and is heard at once.
        store.SetComparing(true);
        store.SetBoost(5);
        Assert.False(store.IsComparing);
        Assert.True(sink.Last.IsEnabled && sink.Last.Boost == 5);
    }

    [Fact]
    public void SettingsSavedByAnOlderVersionStillLoad()
    {
        var storage = new InMemoryKeyValueStore();
        storage.Set("sound.settings", """{"preamp":2,"isLoudnessNormalizationEnabled":true,"gains":[1,0,0,0,0,0,0,0,0,3],"isAutoHeadroomEnabled":false,"boost":5,"bass":4,"treble":0,"isEnabled":true,"isLimiterEnabled":true}""");
        var settings = Sound.Store(storage).Settings;
        Assert.True(settings.Boost == 5 && settings.Gains[9] == 3 && settings.IsLoudnessNormalizationEnabled);
        Assert.True(settings.Balance == 0 && settings.Width == 1);
    }

    [Fact]
    public void ResetCentresAndFlattensButKeepsTheSwitch()
    {
        var store = Sound.Store();
        store.SetFullSoundEnabled(false);
        store.SetGain(5, 1);
        store.SetBalance(-0.4f);
        store.SetWidth(1.6f);
        store.SetBoost(8);
        store.Reset();
        Assert.True(store.Settings.IsEnabled);
        Assert.All(store.Settings.Gains, gain => Assert.Equal(0, gain));
        Assert.True(store.Settings.Balance == 0 && store.Settings.Width == 1 && store.Settings.Boost == 0);
        Assert.True(store.IsTransparent);
    }

    [Fact]
    public void MetersFollowTheEngine()
    {
        var loop = new TestLoop();
        loop.Run(() =>
        {
            var sink = new RecordingSink { Levels = new(0.5f, 0.25f, 0.25f, 0, 3) };
            var store = Sound.Store(sink: sink, time: loop);
            store.StartMetering();
            var meter = store.Meter.State;
            Assert.True(loop.Eventually(() => meter.Value.Left > -7));
            Assert.True(Math.Abs(meter.Value.Left + 6.02) < 0.1);
            Assert.True(Math.Abs(meter.Value.Right + 12.04) < 0.1);
            Assert.True(Math.Abs(meter.Value.RmsLeft + 12.04) < 0.1);
            Assert.True(meter.Value.GainReduction > 2.5);
            Assert.Equal(LevelMeter.SpectrumBands, meter.Value.Spectrum.Count);
            Assert.Equal(-30, meter.Value.Spectrum[10]);
            store.StopMetering();
            Assert.True(meter.Value.Left == LevelMeter.Floor && meter.Value.GainReduction == 0);
        });
    }

    [Fact]
    public void PresetsAreRememberedAndCustomOnesCanGo()
    {
        var storage = new InMemoryKeyValueStore();
        var first = Sound.Store(storage);
        first.SetGain(3, 0);
        var saved = first.SaveCurrentAsPreset("  Mine ");
        Assert.Equal("Mine", saved.Name);
        var second = Sound.Store(storage);
        Assert.Equal(3, second.Settings.Gains[0]);
        Assert.Contains(second.Presets, p => p.Id == saved.Id);
        Assert.Equal(saved.Id, second.SelectedPresetId);
        second.DeletePreset(saved.Id);
        second.DeletePreset("flat");
        Assert.DoesNotContain(second.Presets, p => p.Id == saved.Id);
        Assert.Contains(second.Presets, p => p.Id == "flat");
    }

    [Fact]
    public void ASavedPresetKeepsTheWholeSoundAndABuiltInOneOnlyTheBands()
    {
        var storage = new InMemoryKeyValueStore();
        var store = Sound.Store(storage);
        store.SetGain(4, 1);
        store.SetBoost(7);
        store.SetBass(3);
        store.SetDeepBass(0.5f);
        store.SetWidth(1.4f);
        store.SetLimiterEnabled(true);
        var mine = store.SaveCurrentAsPreset("Car");
        Assert.True(mine.Sound?.Boost == 7 && mine.Sound?.DeepBass == 0.5f);
        Assert.Equal(mine.Id, store.SelectedPresetId);

        // A built-in preset changes the bands and leaves the amplifier where it is.
        var rock = Sound.BuiltIn("rock");
        store.Select(rock);
        Assert.Equal(rock.Gains, store.Settings.Gains);
        Assert.True(store.Settings.Boost == 7 && store.Settings.Width == 1.4f);
        Assert.Equal("rock", store.SelectedPresetId);
        // Moving the boost does not unselect a preset that says nothing about the boost...
        store.SetBoost(2);
        Assert.Equal("rock", store.SelectedPresetId);
        // ...but moving a band does.
        store.SetGain(-3, 4);
        Assert.Null(store.SelectedPresetId);

        // The listener's own preset brings everything back, also after a restart.
        var later = Sound.Store(storage);
        later.Select(later.Presets.First(p => p.Id == mine.Id));
        Assert.True(later.Settings.Gains[1] == 4 && later.Settings.Boost == 7 && later.Settings.Bass == 3);
        Assert.True(later.Settings.DeepBass == 0.5f && later.Settings.Width == 1.4f);
        Assert.Equal(mine.Id, later.SelectedPresetId);
        // Here the boost is part of the preset, so changing it unselects.
        later.SetBoost(9);
        Assert.Null(later.SelectedPresetId);
        // Saving over it keeps the new sound under the same name.
        later.OverwritePreset(mine.Id);
        Assert.Equal(9, later.Presets.First(p => p.Id == mine.Id).Sound?.Boost);
        Assert.Equal(mine.Id, later.SelectedPresetId);
    }

    [Fact]
    public void FavouritesAreRememberedAndGoWithADeletedPreset()
    {
        var storage = new InMemoryKeyValueStore();
        var store = Sound.Store(storage);
        var mine = store.SaveCurrentAsPreset("Mine");
        store.SetFavorite(true, "jazz");
        store.SetFavorite(true, mine.Id);
        store.SetFavorite(true, "no-such-preset");
        Assert.Equal(["jazz", mine.Id], store.FavoritePresetIds);
        Assert.True(store.IsFavorite("jazz") && !store.IsFavorite("rock"));
        var later = Sound.Store(storage);
        Assert.Equal(["jazz", mine.Id], later.FavoritePresets.Select(p => p.Id));
        later.DeletePreset(mine.Id);
        later.SetFavorite(false, "jazz");
        Assert.Empty(later.FavoritePresetIds);
        Assert.Empty(Sound.Store(storage).FavoritePresetIds);
    }

    [Fact]
    public void APresetSavedBeforeTheAmplifierWasKeptStillLoads()
    {
        var storage = new InMemoryKeyValueStore();
        storage.Set("sound.customPresets", """[{"id":"custom-1","name":"Old","gains":[1,2,3,4,5,6,7,8,9,10],"isBuiltIn":false}]""");
        var preset = Sound.Store(storage).Presets.First(p => p.Id == "custom-1");
        Assert.Null(preset.Sound);
        Assert.Equal(10, preset.Gains[9]);
    }

    [Fact]
    public void SettingsFromBeforeAutoHeadroomWasOptionalAreBroughtInLineOnce()
    {
        var storage = new InMemoryKeyValueStore();
        storage.Set("sound.settings", """{"preamp":0,"gains":[0,0,3,0,0,0,0,0,0,0],"isAutoHeadroomEnabled":true,"boost":0,"bass":0,"treble":0,"isEnabled":true,"isLimiterEnabled":true}""");
        var first = Sound.Store(storage);
        Assert.True(!first.Settings.IsAutoHeadroomEnabled && first.Settings.Gains[2] == 3);
        // After that it is the listener's to decide, and the choice sticks.
        first.SetAutoHeadroomEnabled(true);
        Assert.True(Sound.Store(storage).Settings.IsAutoHeadroomEnabled);
    }

    [Fact]
    public void SpatialIsPartOfTheSoundAndOfASavedPreset()
    {
        var sink = new RecordingSink();
        var store = Sound.Store(sink: sink);
        store.SetFullSoundEnabled(false);
        store.SetEnabled(true);
        store.SetSpatialEnabled(true);
        Assert.True(sink.Last.IsSpatial);
        Assert.False(store.IsTransparent);
        var preset = store.SaveCurrentAsPreset("Headphones");
        store.SetSpatialEnabled(false);
        Assert.Null(store.SelectedPresetId);
        store.Select(preset);
        Assert.True(store.Settings.IsSpatialEnabled);
    }

    [Fact]
    public void ValuesAreKeptInRange()
    {
        var store = Sound.Store();
        store.SetGain(40, 2);
        store.SetBoost(-5);
        store.SetPreamp(-99);
        store.SetBass(-40);
        store.SetBalance(3);
        store.SetWidth(-1);
        Assert.Equal(12, store.Settings.Gains[2]);
        Assert.Equal(0, store.Settings.Boost);
        Assert.Equal(-12, store.Settings.Preamp);
        Assert.Equal(-12, store.Settings.Bass);
        Assert.Equal(1, store.Settings.Balance);
        Assert.Equal(0, store.Settings.Width);
    }

    [Fact]
    public void TheMeterFallsBackSteadilyHoldsItsPeakAndFlagsClipping()
    {
        var loop = new TestLoop();
        loop.Run(() =>
        {
            var sink = new RecordingSink { Levels = new(1.2f, 0.5f, 0, 0, 0) };
            var store = Sound.Store(sink: sink, time: loop);
            store.StartMetering();
            var meter = store.Meter.State;
            Assert.True(loop.Eventually(() => meter.Value.IsClipping));
            Assert.True(meter.Value.Left > 1.5f && meter.Value.HoldLeft > 1.5f);
            // Silence follows: the bar falls at 26 dB a second, the hold mark waits one and a half seconds.
            sink.Levels = default;
            var peak = meter.Value.Left;
            loop.Advance(1100);
            Assert.True(meter.Value.Left < peak - 20, $"left was {meter.Value.Left}");
            Assert.True(meter.Value.HoldLeft > 1.5f, "the hold mark held");
            Assert.False(meter.Value.IsClipping, "the clip flag lasts a second");
            loop.Advance(1500);
            Assert.True(meter.Value.HoldLeft < 1, $"the hold mark let go: {meter.Value.HoldLeft}");
            store.StopMetering();
        });
    }

    [Fact]
    public void TwoScreensMeterAtOnceAndTheLastToLeaveStopsIt()
    {
        var loop = new TestLoop();
        loop.Run(() =>
        {
            var sink = new RecordingSink { Levels = new(0.5f, 0, 0, 0, 0) };
            var store = Sound.Store(sink: sink, time: loop);
            store.StartMetering();
            store.StartMetering();
            var meter = store.Meter.State;
            Assert.True(loop.Eventually(() => meter.Value.Left > -7));
            store.StopMetering();
            loop.Advance(100);
            Assert.True(meter.Value.Left > -7, "one screen is still looking");
            store.StopMetering();
            Assert.Equal(LevelMeter.Floor, meter.Value.Left);
        });
    }

    [Fact]
    public void SavedSettingsOfAnotherLengthAreFlattenedAndANewerVersionsFieldsAreIgnored()
    {
        var storage = new InMemoryKeyValueStore();
        storage.Set("sound.settingsVersion", 2L);
        storage.Set("sound.settings", """{"isEnabled":true,"gains":[1,2,3],"fromTheFuture":{"a":1},"boost":null}""");
        var store = Sound.Store(storage);
        Assert.Equal(10, store.Settings.Gains.Count);
        Assert.All(store.Settings.Gains, gain => Assert.Equal(0, gain));
        Assert.True(store.Settings.IsEnabled);
        Assert.Equal(0, store.Settings.Boost);
        storage.Set("sound.settings", "this is not json");
        Assert.Equal(new SoundSettings(), Sound.Store(storage).Settings);
    }

    [Fact]
    public void TheBandsAreLabelledAsOnTheIPhone()
    {
        Assert.Equal(["32", "64", "125", "250", "500", "1K", "2K", "4K", "8K", "16K"], EqualizerStore.Bands.Select(b => b.Label));
        Assert.Equal(21, EqualizerPreset.BuiltIn.Count);
        Assert.All(EqualizerPreset.BuiltIn, p => Assert.True(p.Gains.Count == 10 && p.IsBuiltIn && p.Sound is null));
    }

    [Fact]
    public void APresetThatCarriesTheSoundMatchesOnlyThatSound()
    {
        float[] ones = [.. Enumerable.Repeat(1f, 10)];
        var settings = new SoundSettings(IsEnabled: true, Gains: ones, Boost: 3);
        var preset = new EqualizerPreset("p", "P", settings.Gains, false, PresetSound.Of(settings));
        Assert.True(preset.Matches(settings));
        Assert.False(preset.Matches(settings with { Boost = 4 }));
        Assert.False(preset.Matches(settings with { Gains = [.. Enumerable.Repeat(2f, 10)] }));
        // A preset without the sound ignores everything but the bands, and 0 and -0 are the same band.
        var bandsOnly = preset with { Sound = null };
        Assert.True(bandsOnly.Matches(settings with { Boost = 4 }));
        Assert.True(new EqualizerPreset("z", "Z", new float[10], true)
            .Matches(new SoundSettings(Gains: [.. Enumerable.Repeat(-0f, 10)])));
        Assert.NotNull(preset.Sound);
    }

    [Fact]
    public void TheProfileInTheEngineTermsCarriesTheWholeSound()
    {
        var settings = new SoundSettings(
            IsEnabled: true, Gains: [1f, 0f, 0f, 0f, 0f, 0f, 0f, 0f, 0f, 2f], Preamp: -1f, Bass: 3f, Treble: 2f,
            Boost: 4f, IsLimiterEnabled: false, IsAutoHeadroomEnabled: true, Balance: 0.5f, Width: 1.5f,
            DeepBass: 0.3f, Air: 0.2f, Crossfeed: 0.1f, IsSpatialEnabled: true);
        var profile = settings.Profile(Sound.Math);
        Assert.Equal(10, profile.BandGains.Count);
        Assert.True(profile.IsEnabled && profile.IsSpatial && !profile.IsLimiterEnabled);
        Assert.True(profile.BassGain == 3f && profile.TrebleGain == 2f && profile.Boost == 4f && profile.Preamp == -1f);
        Assert.True(profile.Balance == 0.5f && profile.Width == 1.5f && profile.DeepBass == 0.3f);
        Assert.InRange(profile.Headroom, 2.5f, 4.5f);
        Assert.False(settings.IsTransparent(Sound.Math));
        Assert.True(new SoundSettings(IsEnabled: true, IsFullSoundEnabled: false).IsTransparent(Sound.Math));
        Assert.True(new SoundSettings(IsFullSoundEnabled: false).IsTransparent(Sound.Math));
    }
}
