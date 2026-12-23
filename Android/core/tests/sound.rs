//! The C sound processor called from Rust, on made-up signals (from the iPhone app's SoundProcessorTests), and the
//! whole chain rendered offline the way AAudio pulls it (from its AudioOutputTests).

mod common;

use std::sync::{Arc, Mutex, MutexGuard};
use std::time::{Duration, Instant};

use boomcore::ffi::{self, Dsp, Point, Sound, SoundParams};
use boomcore::output::OfflineOutput;
use boomcore::pipeline::{PipelineItem, PlaybackPipeline};
use common::*;

const RATE: f64 = 48_000.0;

static SERIAL: Mutex<()> = Mutex::new(());

fn serial() -> MutexGuard<'static, ()> {
    SERIAL.lock().unwrap_or_else(|p| p.into_inner())
}

fn on(change: impl FnOnce(&mut SoundParams)) -> SoundParams {
    let mut params = SoundParams { enabled: true, limiter: true, width: 1.0, ..SoundParams::default() };
    change(&mut params);
    params
}

fn process(dsp: &Dsp, left: &[f32], right: &[f32]) -> (Vec<f32>, Vec<f32>) {
    let (mut left, mut right) = (left.to_vec(), right.to_vec());
    for (l, r) in left.chunks_mut(480).zip(right.chunks_mut(480)) {
        dsp.process(l, r, false);
    }
    (left, right)
}

fn sine(hertz: f64, amplitude: f64, seconds: f64) -> Vec<f32> {
    (0..(seconds * RATE) as usize).map(|n| (amplitude * (2.0 * std::f64::consts::PI * hertz * n as f64 / RATE).sin()) as f32).collect()
}

/// A small deterministic noise source (the tests must not depend on a random crate).
fn noise(seed: u64, count: usize) -> Vec<f32> {
    let mut state = seed;
    (0..count)
        .map(|_| {
            state = state.wrapping_mul(6_364_136_223_846_793_005).wrapping_add(1_442_695_040_888_963_407);
            ((state >> 40) as f64 / (1u64 << 24) as f64 * 2.0 - 1.0) as f32
        })
        .collect()
}

// The processor on its own

#[test]
fn flat_passes_every_sample_unchanged_and_only_later() {
    for params in [SoundParams::default(), on(|_| {})] {
        let dsp = Dsp::new(RATE);
        dsp.set_sound(&params.into());
        let (left, right) = (noise(1, 48_000), noise(2, 48_000));
        let (out_left, out_right) = process(&dsp, &left, &right);
        let latency = dsp.latency() as usize;
        // The full processor's look-ahead and the reach of its true-peak measurement.
        assert_eq!(latency, 1008);
        assert!(out_left[..latency].iter().all(|&s| s == 0.0));
        assert_eq!(&out_left[latency..], &left[..left.len() - latency]);
        assert_eq!(&out_right[latency..], &right[..right.len() - latency]);
    }
}

#[test]
fn the_limiter_never_lets_a_sample_past_its_ceiling() {
    let dsp = Dsp::new(RATE);
    // Loud noise and a loud low tone, boosted by 18 dB.
    dsp.set_sound(&on(|p| {
        p.boost_db = 12.0;
        p.preamp_db = 6.0;
        p.band_gain_db[1] = 9.0;
    }).into());
    let tone = sine(60.0, 0.9, 2.0);
    let left: Vec<f32> = noise(3, tone.len()).iter().zip(&tone).map(|(n, t)| 0.5 * n + t).collect();
    let right = noise(4, tone.len());
    let (out_left, out_right) = process(&dsp, &left, &right);
    let peak = out_left.iter().chain(&out_right).fold(0f32, |m, s| m.max(s.abs()));
    println!("limiter: peak {peak:.6} against a ceiling of 0.966051 (-0.3 dB)");
    assert!(peak <= 0.966_051);
    assert!(dsp.take_levels().gain_reduction_db > 6.0);
}

fn bell(id: u64, frequency: f64, gain_db: f64, q: f64) -> Point {
    Point { id, kind: 0, enabled: true, frequency, gain_db, q }
}

fn loudest(samples: &[f32]) -> f32 {
    samples.iter().fold(0f32, |m, s| m.max(s.abs()))
}

#[test]
fn nothing_passes_full_scale_however_hard_it_is_pushed() {
    // The strongest preset (Deep Bass), both tone controls and every decibel of boost there is.
    let strong = |limiter: bool, full: bool| {
        let params = on(|p| {
            p.band_gain_db = [9.0, 8.0, 6.0, 3.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0];
            (p.bass_db, p.treble_db, p.boost_db, p.preamp_db) = (12.0, 12.0, 12.0, 12.0);
            (p.deep_bass, p.air, p.width, p.limiter) = (1.0, 1.0, 1.5, limiter);
        });
        Sound { full, ..params.into() }
    };
    let count = 96_000;
    let signals = [
        ("noise", noise(5, count)),
        ("50 Hz", sine(50.0, 1.0, 2.0)),
        ("impulses", (0..count).map(|n| if n % 4801 == 0 { if n % 2 == 0 { 1.0 } else { -1.0 } } else { 0.0 }).collect()),
        ("square", (0..count).map(|n| if n / 240 % 2 == 0 { 1.0 } else { -1.0 }).collect()),
    ];
    for (limiter, full) in [(true, false), (false, false), (true, true), (false, true)] {
        for (name, signal) in &signals {
            let dsp = Dsp::new(RATE);
            dsp.set_sound(&strong(limiter, full));
            let (left, right) = process(&dsp, signal, &signal.iter().map(|s| -s).collect::<Vec<_>>());
            let peak = loudest(&left).max(loudest(&right));
            println!("{name}, limiter {limiter}, full {full}: peak {peak:.6}");
            assert!(peak > 0.01 && peak <= if limiter { 0.96606 } else { 1.0 }, "{name}, limiter {limiter}, full {full}: {peak}");
        }
    }
}

#[test]
fn points_and_bands_together_give_what_their_curves_say() {
    let bands = on(|p| {
        p.limiter = false;
        p.band_gain_db = [3.0, -2.0, 0.0, 4.0, 0.0, -6.0, 0.0, 2.0, 0.0, 5.0];
    });
    let quiet = on(|p| p.limiter = false);
    let points = [
        bell(1, 440.0, 9.0, 2.0),
        Point { kind: 1, ..bell(2, 120.0, 6.0, 0.7) },
        Point { kind: 2, ..bell(3, 6000.0, -5.0, 0.7) },
        Point { kind: 3, ..bell(4, 30.0, 0.0, 0.7) },
        Point { enabled: false, ..bell(5, 440.0, 18.0, 1.0) },
    ];
    for sound in [Sound::from(bands), Sound::parametric(quiet, &points)] {
        let dsp = Dsp::new(RATE);
        dsp.set_sound(&sound);
        for hertz in [50.0, 120.0, 440.0, 1000.0, 7000.0, 15_000.0] {
            let input = sine(hertz, 0.05, 1.0);
            let (out, _) = process(&dsp, &input, &input);
            let lift = decibels(rms(&out[24_000..]) / rms(&input[24_000..]));
            let curve = ffi::response(&sound, RATE, &[hertz])[0];
            println!("mode {}: {hertz} Hz {lift:+.3} dB, curve {curve:+.3} dB", sound.mode);
            assert!((lift - curve).abs() < 0.1);
        }
    }
    assert!((ffi::peak_response(&Sound::parametric(quiet, &[bell(1, 3217.0, 18.0, 10.0)]), RATE) - 18.0).abs() < 0.01);
}

#[test]
fn a_change_while_playing_gives_no_jump() {
    let points = |round: usize| -> Vec<Point> {
        (0..16)
            .filter(|n| (round * 7 + n * 5) % 3 != 0)
            .map(|n| Point { kind: n as u32 % 6, ..bell(n as u64 + 1, 40.0 * 1.5f64.powi(n as i32), if n % 2 == 0 { -9.0 } else { 6.0 }, 1.0) })
            .collect()
    };
    let dsp = Dsp::new(RATE);
    let input = sine(110.0, 0.2, 2.5);
    let mut out = Vec::new();
    for (block, chunk) in input.chunks(64).enumerate() {
        if block % 200 == 0 {
            let round = block / 200;
            let params = on(|p| {
                p.band_gain_db = std::array::from_fn(|n| if n % 2 == 0 { 8.0 } else { -8.0 });
                p.enabled = round % 4 != 3;
            });
            dsp.set_sound(&Sound { mode: (round % 3 != 0) as u32, full: round % 2 == 1, ..Sound::parametric(params, &points(round)) });
        }
        out.extend(process(&dsp, chunk, chunk).0);
    }
    // The steepest step of a tone at full scale of 110 Hz; a jump in the tone itself would be many times that.
    let steepest = 2.0 * std::f32::consts::PI * 110.0 / RATE as f32 * loudest(&out);
    let step = out.windows(2).fold(0f32, |m, pair| m.max((pair[1] - pair[0]).abs()));
    println!("changes: largest step {step:.5}, the loudest tone's own {steepest:.5}");
    assert!(loudest(&out) > 0.1);
    assert!(step < 1.5 * steepest);
}

#[test]
fn loudness_is_told_before_and_after_the_amplifier() {
    // EBU Tech 3341: a 1 kHz tone at -23 dBFS on both sides is -23 LUFS.
    let input = sine(1000.0, 10f64.powf(-23.0 / 20.0), 3.2);
    let dsp = Dsp::new(RATE);
    dsp.set_sound(&on(|p| p.boost_db = 6.0).into());
    process(&dsp, &input[..96_000], &input[..96_000]);
    assert_eq!(dsp.loudness(), None);
    process(&dsp, &input[96_000..], &input[96_000..]);
    let loudness = dsp.loudness().expect("three seconds were heard");
    assert!((loudness.before + 23.0).abs() < 0.1 && (loudness.after + 17.0).abs() < 0.1);
    dsp.set_sound(&Sound::default());
    process(&dsp, &input, &input);
    assert_eq!(dsp.loudness(), None);
}

#[test]
fn values_out_of_range_and_no_numbers_never_reach_the_sound() {
    let mut params = on(|p| (p.boost_db, p.preamp_db, p.width) = (f32::INFINITY, f32::NAN, 1e30));
    params.band_gain_db = [f32::NAN, 1e9, f32::NEG_INFINITY, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0];
    let points: Vec<Point> = (0..40)
        .map(|n| Point { kind: n as u32 % 6, ..bell(n % 3, [f64::NAN, -1.0, 1e12, 0.0][n as usize % 4], [f64::INFINITY, 1e9, f64::NAN][n as usize % 3], [0.0, f64::NAN, -4.0][n as usize % 3]) })
        .collect();
    let mut input = noise(6, 24_000);
    input[5000] = f32::NAN;
    input[7000] = f32::INFINITY;
    for sound in [Sound::from(params), Sound::parametric(params, &points), Sound { mode: 1, point_count: u32::MAX, ..params.into() }] {
        let dsp = Dsp::new(RATE);
        dsp.set_sound(&sound);
        let (left, right) = process(&dsp, &input, &input);
        assert!(left.iter().chain(&right).all(|s| s.is_finite() && s.abs() <= 1.0));
        assert!(ffi::response(&sound, RATE, &[20.0, 1000.0, 20_000.0]).iter().all(|v| v.is_finite()));
    }
}

#[test]
fn a_band_gives_what_the_response_curve_says() {
    let params = on(|p| {
        p.limiter = false;
        p.band_gain_db[4] = 12.0;
    });
    let curve = ffi::response(&params.into(), RATE, &[500.0, 440.0, 660.0, 2000.0]);
    assert!((curve[0] - 12.0).abs() < 0.01);
    for (index, hertz) in [500.0, 440.0, 660.0, 2000.0].into_iter().enumerate() {
        let dsp = Dsp::new(RATE);
        dsp.set_sound(&params.into());
        let input = sine(hertz, 0.05, 1.0);
        let (out, _) = process(&dsp, &input, &input);
        let lift = decibels(rms(&out[24_000..]) / rms(&input[24_000..]));
        println!("band 5 at +12 dB: {hertz} Hz measured {lift:+.3} dB, the curve says {:+.3} dB", curve[index]);
        assert!((lift - curve[index]).abs() < 0.05);
    }
    // The peak of the curve, without an engine, is the band's own +12 dB.
    assert!((ffi::peak_response(&params.into(), RATE) - 12.0).abs() < 0.05);
    assert_eq!(ffi::band_frequencies(), [32.0, 64.0, 125.0, 250.0, 500.0, 1000.0, 2000.0, 4000.0, 8000.0, 16000.0]);
    // Off: no curve at all.
    assert!(ffi::response(&SoundParams::default().into(), RATE, &[500.0])[0] == 0.0);
}

// The whole chain, rendered offline

fn loaded(params: &SoundParams) -> OfflineOutput {
    let (buffer, _) = fixture_buffer("sine-opus.webm", true);
    let pipeline = Arc::new(PlaybackPipeline::new());
    let output = OfflineOutput::new(pipeline.clone());
    output.dsp.set_sound(&(*params).into());
    pipeline.load(PipelineItem { id: 1, buffer: Arc::new(buffer), gain: 1.0 }, 0.0, true);
    output
}

/// Pulls `seconds` of sound through the chain, skipping the silence before playback starts.
fn render(output: &OfflineOutput, seconds: f64) -> (Vec<f32>, Vec<f32>) {
    let wanted = (seconds * RATE) as usize;
    let (mut left, mut right) = (Vec::new(), Vec::new());
    let (mut l, mut r) = (vec![0f32; 480], vec![0f32; 480]);
    let deadline = Instant::now() + Duration::from_secs(10);
    while left.len() < wanted && Instant::now() < deadline {
        output.render(&mut l, &mut r);
        if left.is_empty() && l.iter().chain(&r).all(|&s| s == 0.0) {
            std::thread::sleep(Duration::from_millis(2));
            continue;
        }
        left.extend_from_slice(&l);
        right.extend_from_slice(&r);
        std::thread::sleep(Duration::from_micros(600));
    }
    (left, right)
}

const BODY: std::ops::Range<usize> = 9_600..86_400;

#[test]
fn off_means_untouched_and_on_but_flat_too() {
    let _serial = serial();
    let plain = render(&loaded(&SoundParams::default()), 2.0);
    let off = render(
        &loaded(&SoundParams {
            enabled: false,
            boost_db: 12.0,
            width: 2.0,
            band_gain_db: [0.0, 0.0, 0.0, 0.0, 12.0, 0.0, 0.0, 0.0, 0.0, 0.0],
            ..SoundParams::default()
        }),
        2.0,
    );
    let flat = render(&loaded(&on(|_| {})), 2.0);
    // Bit for bit the same samples as with nothing set.
    assert_eq!(&off.0[..48_000], &plain.0[..48_000]);
    assert_eq!(&off.1[..48_000], &plain.1[..48_000]);
    assert_eq!(&flat.0[..48_000], &plain.0[..48_000]);
    assert_eq!(&flat.1[..48_000], &plain.1[..48_000]);
    let level = rms(&plain.0[BODY]);
    assert!((level - 0.125 / 2f64.sqrt()).abs() < 0.01);
}

#[test]
fn a_band_lifts_the_tones_exactly_as_the_curve_says() {
    let _serial = serial();
    let plain = render(&loaded(&SoundParams::default()), 2.0);
    let params = on(|p| {
        p.limiter = false;
        p.band_gain_db[4] = 12.0;
    });
    let shaped = render(&loaded(&params), 2.0);
    // 440 Hz is on the left, 660 Hz on the right.
    let curve = ffi::response(&params.into(), RATE, &[440.0, 660.0]);
    let left_lift = decibels(rms(&shaped.0[BODY]) / rms(&plain.0[BODY]));
    let right_lift = decibels(rms(&shaped.1[BODY]) / rms(&plain.1[BODY]));
    println!("whole chain: 440 Hz {left_lift:+.3} dB (curve {:+.3}), 660 Hz {right_lift:+.3} dB (curve {:+.3})", curve[0], curve[1]);
    assert!((left_lift - curve[0]).abs() < 0.1);
    assert!((right_lift - curve[1]).abs() < 0.1);
}

#[test]
fn the_limiter_holds_the_tones_under_full_scale() {
    let _serial = serial();
    let plain = render(&loaded(&SoundParams::default()), 2.0);
    // Twenty-four decibels on a tone at one eighth of full scale: twice full scale without the limiter.
    let output = loaded(&on(|p| {
        p.preamp_db = 12.0;
        p.boost_db = 12.0;
    }));
    let loud = render(&output, 2.0);
    let peak = loud.0[BODY].iter().fold(0f32, |m, s| m.max(s.abs()));
    assert!(peak <= 0.96606);
    // The tone now sits at the ceiling: 17.8 dB above where it started, held 6.3 dB under what was asked.
    // The other side follows it to within what each band is held on its own.
    let lifts = [
        decibels(rms(&loud.0[BODY]) / rms(&plain.0[BODY])),
        decibels(rms(&loud.1[BODY]) / rms(&plain.1[BODY])),
    ];
    // The amplifier's deepest part and the limiter together, at their highest: in the tone's first moments.
    let reduction = output.dsp.take_levels().gain_reduction_db;
    println!("limiter on the tones: peak {peak:.5}, lifts {lifts:.2?} dB, reduction {reduction:.2} dB");
    assert!((lifts[0].max(lifts[1]) - 17.76).abs() < 0.3);
    assert!(lifts[0].min(lifts[1]) > 16.0);
    assert!(reduction > 5.5 && reduction < 13.0);
}

#[test]
fn meters_and_spectrum_report_the_output() {
    let _serial = serial();
    let output = loaded(&SoundParams::default());
    render(&output, 1.0);
    let levels = output.dsp.take_levels();
    println!("meters: peak {:.4}/{:.4}, rms {:.4}/{:.4}", levels.peak_left, levels.peak_right, levels.rms_left, levels.rms_right);
    assert!((levels.peak_left - 0.125).abs() < 0.005);
    assert!((levels.peak_right - 0.125).abs() < 0.005);
    assert!((levels.rms_left - 0.125 / 2f32.sqrt()).abs() < 0.004);
    assert_eq!(levels.gain_reduction_db, 0.0);
    // Peaks are "since the last reading": nothing was rendered in between.
    assert_eq!(output.dsp.take_levels().peak_left, 0.0);

    let bands = 48;
    let spectrum = output.dsp.spectrum(bands, 20.0, 20_000.0);
    let band = |hertz: f64| (bands as f64 * (hertz / 20.0).ln() / 1000f64.ln()) as usize;
    // Each tone is at one eighth of full scale on one side, so one sixteenth (-24 dB) in the mono mix.
    assert!((spectrum[band(440.0)] + 24.1).abs() < 2.0);
    assert!((spectrum[band(660.0)] + 24.1).abs() < 2.0);
    assert!(spectrum[band(5_000.0)] < -70.0);
    assert!(spectrum[band(60.0)] < -70.0);
}

#[test]
fn width_and_balance() {
    let _serial = serial();
    let mono = render(&loaded(&on(|p| p.width = 0.0)), 2.0);
    // Mono: both sides carry the same mix of the two tones.
    assert!(mono.0[BODY].iter().zip(&mono.1[BODY]).all(|(a, b)| (a - b).abs() < 1e-6));
    assert!((rms(&mono.0[BODY]) - 0.0625).abs() < 0.002);
    let right_only = render(&loaded(&on(|p| p.balance = 1.0)), 2.0);
    assert!(right_only.0[BODY].iter().fold(0f32, |m, s| m.max(s.abs())) < 1e-5);
    assert!((rms(&right_only.1[BODY]) - 0.125 / 2f64.sqrt()).abs() < 0.002);
}
