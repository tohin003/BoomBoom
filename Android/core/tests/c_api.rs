//! The C interface the Windows app drives, used the way it uses it. On another system than Windows:
//! `cargo test --features c-api --test c_api`; the output has no device there, and runs on its silent clock.
//!
//! On Windows the sound goes to the default device when there is one. What only a real device shows (its name, that
//! the headphones coming out move the sound) is in the ignored test at the end.
#![cfg(any(windows, feature = "c-api"))]

mod common;

use std::ptr::{null, null_mut};
use std::sync::{Mutex, MutexGuard, PoisonError};
use std::time::{Duration, Instant};

use boomcore::c_api::*;
use boomcore::ffi::{Levels, Point, Sound, boom_dsp_process};
use boomcore::full_sound::FullDsp;
use boomcore::track::TrackBuffer;
use common::fixture;

/// The engine is one per process, and the tests share it.
fn alone() -> MutexGuard<'static, ()> {
    static ONE: Mutex<()> = Mutex::new(());
    ONE.lock().unwrap_or_else(PoisonError::into_inner)
}

const WEBM: &str = "audio/webm; codecs=\"opus\"";
const MP4: &str = "audio/mp4; codecs=\"mp4a.40.2\"";

fn feed(mime: &str, bytes: &[u8]) -> (*const TrackBuffer, Vec<i32>) {
    unsafe {
        let demuxer = boom_demuxer_create(mime.as_ptr(), mime.len() as i32);
        assert!(!demuxer.is_null());
        let track = boom_track_create();
        let answers =
            bytes.chunks(4000).map(|c| boom_demuxer_feed(demuxer, track, c.as_ptr(), c.len() as i32)).collect();
        boom_demuxer_release(demuxer);
        (track, answers)
    }
}

fn whole_track() -> *const TrackBuffer {
    let (track, _) = feed(WEBM, &fixture("sine-opus.webm"));
    unsafe { boom_track_seal(track) };
    track
}

fn info(track: *const TrackBuffer) -> CTrackInfo {
    let mut info = unsafe { std::mem::zeroed() };
    assert!(unsafe { boom_track_info(track, &mut info) });
    info
}

fn output() -> COutputInfo {
    let mut info = unsafe { std::mem::zeroed() };
    assert!(unsafe { boom_engine_output_info(&mut info) });
    info
}

fn poll(timeout_ms: i32) -> Vec<(i32, i64)> {
    let mut events = [CEvent::default(); MOST_EVENTS];
    let count = unsafe { boom_engine_poll_events(timeout_ms, events.as_mut_ptr(), MOST_EVENTS as i32) };
    events[..count as usize].iter().map(|e| (e.kind, e.item)).collect()
}

/// Waits for an event and answers everything that came before it too.
fn wait_for(event: (i32, i64)) -> Vec<(i32, i64)> {
    let start = Instant::now();
    let mut seen = Vec::new();
    while !seen.contains(&event) {
        assert!(start.elapsed() < Duration::from_secs(10), "no {event:?}, only {seen:?}");
        seen.extend(poll(200));
    }
    seen
}

#[test]
fn a_stream_becomes_a_track_and_survives_the_disk() {
    let (track, answers) = feed(WEBM, &fixture("sine-opus.webm"));
    assert_eq!(answers.iter().sum::<i32>(), 601);
    let about = info(track);
    assert_eq!((about.codec, about.channels, about.sample_rate), (1, 2, 48_000.0));
    unsafe {
        boom_track_seal(track);
        assert!(boom_track_is_complete(track));
        assert_eq!(boom_track_first_gap(track, 0), -1);
        assert_eq!(boom_track_first_gap_at(track, 3.0), -1.0);
        assert_eq!(boom_track_contiguous_end(track, 0), 601);
        assert!(boom_track_has_reached_end(track, 601));

        let path = std::env::temp_dir().join(format!("boom-c-api-{}.track", std::process::id()));
        let path = path.to_str().unwrap();
        assert!(boom_track_write(track, path.as_ptr(), path.len() as i32));
        let loaded = boom_track_load(path.as_ptr(), path.len() as i32);
        assert_eq!(boom_track_held_packets(loaded), 601);
        assert_eq!(boom_track_held_bytes(loaded), boom_track_held_bytes(track));
        boom_track_release(loaded);

        // Cut short, as a full disk leaves it, then not a track at all.
        let bytes = std::fs::read(path).unwrap();
        for damaged in [&bytes[..bytes.len() / 2], b"not a track", b""] {
            std::fs::write(path, damaged).unwrap();
            assert!(boom_track_load(path.as_ptr(), path.len() as i32).is_null());
        }
        std::fs::remove_file(path).unwrap();
        assert!(boom_track_load(path.as_ptr(), path.len() as i32).is_null());
        boom_track_release(track);
    }
}

#[test]
fn a_damaged_stream_is_an_answer_and_not_a_crash() {
    let garbage = [0xFF, 0xFF, 0xFF, 0xFF, 0x6D, 0x64, 0x61, 0x74, 0, 0, 0, 0];
    let (track, answers) = feed(MP4, &garbage);
    assert_eq!(answers, [FEED_CORRUPT]);
    assert!(!unsafe { boom_track_info(track, &mut std::mem::zeroed()) });
    unsafe { boom_track_release(track) };

    let mut bytes = fixture("sine-aac.frag.mp4");
    let middle = bytes.len() / 2;
    bytes[middle..middle + 3000].fill(0xFF);
    let (track, _) = feed(MP4, &bytes);
    let held = unsafe { boom_track_held_packets(track) };
    assert!(held > 0 && held < 518, "{held}");
    unsafe { boom_track_release(track) };
}

#[test]
fn null_handles_and_wrong_lengths_change_nothing() {
    let _alone = alone();
    let mut levels = Levels::default();
    let mut events = [CEvent::default(); 4];
    let (mut before, mut decibels) = (0.0, [0.0f64; 2]);
    let track = boom_track_create();
    unsafe {
        boom_track_release(null());
        boom_track_seal(null());
        boom_demuxer_release(null_mut());
        boom_demuxer_reset(null());
        assert!(!boom_track_info(null(), null_mut()));
        assert!(!boom_track_info(track, null_mut()));
        assert_eq!(boom_track_held_packets(null()), 0);
        assert_eq!(boom_track_first_gap(null(), 0), -1);
        assert_eq!(boom_track_contiguous_end(track, i32::MIN), 0);
        assert_eq!(boom_track_packet_index_at(track, f64::NAN), 0);

        assert!(boom_track_load(null(), 12).is_null());
        assert!(boom_track_load(b"x".as_ptr(), -1).is_null());
        assert!(boom_track_load([0xFFu8, 0xFE].as_ptr(), 2).is_null());
        assert!(!boom_track_write(track, null(), 0));
        assert!(boom_demuxer_create(b"text/html".as_ptr(), 9).is_null());

        let demuxer = boom_demuxer_create(WEBM.as_ptr(), WEBM.len() as i32);
        assert_eq!(boom_demuxer_feed(null(), track, [0u8].as_ptr(), 1), FEED_BAD_ARGUMENT);
        assert_eq!(boom_demuxer_feed(demuxer, null(), [0u8].as_ptr(), 1), FEED_BAD_ARGUMENT);
        assert_eq!(boom_demuxer_feed(demuxer, track, null(), 5), FEED_BAD_ARGUMENT);
        assert_eq!(boom_demuxer_feed(demuxer, track, [0u8].as_ptr(), -5), FEED_BAD_ARGUMENT);
        assert_eq!(boom_demuxer_feed(demuxer, track, null(), 0), 0);
        boom_demuxer_release(demuxer);

        assert!(!boom_engine_load(null(), 1, 0.0, true, 1.0));
        assert!(!boom_engine_output_info(null_mut()));
        assert!(!boom_engine_apply_sound(null()));
        assert!(!boom_engine_take_levels(null_mut()));
        assert!(boom_engine_take_levels(&mut levels));
        assert!(!boom_engine_loudness(&mut before, null_mut()));
        assert!(!boom_engine_spectrum(null_mut(), 32));
        assert!(!boom_engine_spectrum(null_mut(), 0));
        assert_eq!(boom_engine_poll_events(0, events.as_mut_ptr(), 4), -1);
        assert_eq!(boom_engine_poll_events(0, null_mut(), 512), -1);
        assert!(!boom_curve_response(&Sound::default(), null(), decibels.as_mut_ptr(), 2));
        assert_eq!(boom_curve_peak(null()), 0.0);
        boom_track_release(track);
    }
    assert_eq!(boom_sizeof(99), 0);
}

/// Plays the tone for a second and compares the song's clock with the wall's.
fn assert_real_time(what: &str) {
    let (start, from) = (Instant::now(), boom_engine_position());
    std::thread::sleep(Duration::from_secs(1));
    let (wall, song) = (start.elapsed().as_secs_f64(), boom_engine_position() - from);
    assert!((song / wall - 1.0).abs() < 0.05, "{what}: {song:.3} s of song in {wall:.3} s");
}

#[test]
fn a_tone_plays_at_real_time_and_survives_stop_and_start() {
    let _alone = alone();
    poll(0);
    let track = whole_track();
    assert!(boom_engine_start_output());
    assert!(boom_engine_start_output(), "a second start changes nothing");
    unsafe {
        assert!(boom_engine_load(track, 7, 1.0, true, 1.0));
        // The song plays on without its handle.
        boom_track_release(track);
    }
    wait_for((1, 7));
    std::thread::sleep(Duration::from_millis(300));
    assert_real_time("first start");
    let first = output();
    assert_eq!((first.running, first.sample_rate), (1, 48_000));
    assert!(first.sounding_frames > 48_000);
    assert!(first.has_device == 1 || first.own_speakers == 0);
    eprintln!(
        "device: {}, {} Hz, {} channels, converted: {}, buffer {} frames, underruns {}, reopens {}",
        first.has_device, first.native_rate, first.channels, first.resampled, first.buffer_frames, first.underruns,
        first.reopens,
    );

    boom_engine_stop_output();
    assert_eq!((output().running, output().has_device), (0, 0));
    let stopped = boom_engine_position();
    std::thread::sleep(Duration::from_millis(200));
    assert!((boom_engine_position() - stopped).abs() < 0.01, "nothing is pulled while stopped");
    boom_engine_stop_output();

    assert!(boom_engine_start_output());
    std::thread::sleep(Duration::from_millis(300));
    assert_real_time("second start");

    // Seeking near the end, the song ends and says so once.
    boom_engine_seek(11.5);
    let events = wait_for((4, 7));
    assert_eq!(events.iter().filter(|e| e.0 == 4).count(), 1);
    boom_engine_stop();
    boom_engine_stop_output();
}

#[test]
fn free_points_shape_what_is_heard_as_their_curve_says() {
    let _alone = alone();
    poll(0);
    // Twelve decibels less around the tones (440 Hz left, 660 Hz right).
    let mut sound = Sound { mode: 1, point_count: 1, ..Sound::default() };
    sound.params.enabled = true;
    sound.points[0] = Point { id: 1, kind: 0, enabled: true, frequency: 540.0, gain_db: -12.0, q: 0.5 };
    let mut decibels = [0.0; 2];
    unsafe {
        assert!(boom_curve_response(&sound, [440.0, 660.0].as_ptr(), decibels.as_mut_ptr(), 2));
        assert!(decibels.iter().all(|d| (-12.1..-10.0).contains(d)), "{decibels:?}");
        assert!(boom_curve_peak(&sound).abs() < 0.5);
    }

    let level = |wait: u64| {
        let mut levels = Levels::default();
        std::thread::sleep(Duration::from_millis(wait));
        unsafe { boom_engine_take_levels(&mut levels) };
        std::thread::sleep(Duration::from_millis(300));
        assert!(unsafe { boom_engine_take_levels(&mut levels) });
        20.0 * f64::from(levels.rms_left).log10()
    };
    let track = whole_track();
    assert!(boom_engine_start_output());
    unsafe {
        assert!(boom_engine_apply_sound(&Sound::default()));
        assert!(boom_engine_load(track, 8, 0.0, true, 1.0));
        boom_track_release(track);
    }
    wait_for((1, 8));
    let flat = level(300);
    let mut bands = [0.0f32; 64];
    assert!(unsafe { boom_engine_spectrum(bands.as_mut_ptr(), 64) });
    let loudest = (0..64).max_by(|a, b| bands[*a].total_cmp(&bands[*b])).unwrap() as f64;
    let heard = 20.0 * 1000f64.powf((loudest + 0.5) / 64.0);
    assert!((380.0..760.0).contains(&heard), "{heard}");

    assert!(unsafe { boom_engine_apply_sound(&sound) });
    let shaped = level(500);
    assert!((shaped - flat - decibels[0]).abs() < 1.0, "{flat:.1} dB, then {shaped:.1} dB");
    unsafe { boom_engine_apply_sound(&Sound::default()) };
    boom_engine_stop();
    boom_engine_stop_output();
}

/// Six seconds of the signals `sound.rs` makes: noise from its generator and low and high tones, louder by the second, not
/// the same on both sides.
fn reference_input() -> (Vec<f32>, Vec<f32>) {
    let mut state = 1u64;
    let mut noise = || {
        state = state.wrapping_mul(6_364_136_223_846_793_005).wrapping_add(1_442_695_040_888_963_407);
        (state >> 40) as f64 / (1u64 << 24) as f64 * 2.0 - 1.0
    };
    (0..6 * 48_000)
        .map(|n| {
            let tone = |hertz: f64| (std::f64::consts::TAU * hertz * n as f64 / 48_000.0).sin();
            let level = 0.15 * (1 + n / 48_000) as f64;
            let left = 0.5 * tone(60.0) + 0.3 * tone(440.0) + 0.2 * noise();
            let right = 0.5 * tone(60.0) + 0.3 * tone(3150.0) + 0.2 * noise();
            ((level * left) as f32, (level * right) as f32)
        })
        .unzip()
}

/// The sound with everything on that it can have at once, in the numbers of `tests/reference_sound.txt`: a line of peaks,
/// one of levels for each second, then samples, the left side first in each pair.
fn reference_numbers() -> Vec<Vec<f64>> {
    let mut sound = Sound { mode: 1, point_count: 3, full: true, ..Sound::default() };
    sound.params.enabled = true;
    (sound.params.boost_db, sound.params.bass_db, sound.params.treble_db) = (6.0, 3.0, 2.0);
    (sound.params.deep_bass, sound.params.air, sound.params.width) = (0.4, 0.3, 1.2);
    let point = |id, kind, frequency, gain_db, q| Point { id, kind, enabled: true, frequency, gain_db, q };
    sound.points[0] = point(1, 0, 440.0, 4.0, 1.4);
    sound.points[1] = point(2, 1, 120.0, -3.0, 0.7);
    sound.points[2] = point(3, 2, 7000.0, 3.0, 0.7);

    let dsp = FullDsp::new(48_000.0);
    dsp.set_sound(&sound);
    dsp.set_separation(1.0, 14.0);
    let (mut left, mut right) = reference_input();
    for (l, r) in left.chunks_mut(480).zip(right.chunks_mut(480)) {
        unsafe { boom_dsp_process(dsp.raw(), l.as_mut_ptr(), r.as_mut_ptr(), 480, false) };
    }
    let peak = |side: &[f32]| side.iter().fold(0f64, |most, sample| most.max(f64::from(sample.abs())));
    let mut lines = vec![vec![peak(&left), peak(&right)]];
    lines.extend(left.chunks(48_000).zip(right.chunks(48_000)).map(|(l, r)| vec![common::rms(l), common::rms(r)]));
    lines.extend((0..200).map(|n| 1_439 * (n + 1)).map(|at| vec![f64::from(left[at]), f64::from(right[at])]));
    lines
}

/// The file was made on a Mac, by the C that the Mac app plays with. After a change of the sound that is meant, make it again
/// there: `BOOM_WRITE_REFERENCE=1 cargo test --release --features c-api --test c_api the_sound_is`.
#[test]
fn the_sound_is_the_macs() {
    let path = concat!(env!("CARGO_MANIFEST_DIR"), "/tests/reference_sound.txt");
    let numbers = reference_numbers();
    if std::env::var_os("BOOM_WRITE_REFERENCE").is_some() {
        let lines = numbers.iter().map(|pair| format!("{:.7} {:.7}\n", pair[0], pair[1]));
        std::fs::write(path, lines.collect::<String>()).unwrap();
        return;
    }
    let file = std::fs::read_to_string(path).unwrap();
    let wanted: Vec<Vec<f64>> =
        file.lines().map(|line| line.split_whitespace().map(|number| number.parse().unwrap()).collect()).collect();
    assert_eq!(wanted.len(), numbers.len());
    let mut furthest = 0f64;
    for (line, (wanted, heard)) in wanted.iter().zip(&numbers).enumerate() {
        for (wanted, heard) in wanted.iter().zip(heard) {
            furthest = furthest.max((wanted - heard).abs());
            assert!((wanted - heard).abs() < 1e-4, "line {}: {heard:.7} instead of {wanted:.7}", line + 1);
        }
    }
    println!("furthest from the Mac: {furthest:.1e}");
}

#[test]
fn separation_takes_numbers_only() {
    assert!(boom_engine_set_separation(1.0, 14.0));
    assert!(!boom_engine_set_separation(f32::NAN, 14.0));
    assert!(!boom_engine_set_separation(1.0, f32::INFINITY));
    assert!(boom_engine_set_separation(0.0, 14.0));
}

/// By hand, on a PC with sound: `cargo test --release --test c_api -- --ignored --nocapture`. Take the headphones
/// out or change the default device while it plays; the tone follows, and the song's clock goes on.
#[test]
#[ignore = "needs a real sound device and somebody to listen"]
fn the_default_device_plays_and_is_followed() {
    let _alone = alone();
    let track = whole_track();
    assert!(boom_engine_start_output());
    unsafe {
        boom_engine_load(track, 9, 0.0, true, 1.0);
        boom_track_release(track);
    }
    wait_for((1, 9));
    for _ in 0..10 {
        assert_real_time("with a device");
        let now = output();
        assert_eq!(now.has_device, 1);
        assert!(now.name_length > 0);
        println!(
            "{} | {} Hz, converted: {} | underruns {} | reopens {}",
            String::from_utf8_lossy(&now.name[..now.name_length as usize]),
            now.native_rate, now.resampled, now.underruns, now.reopens,
        );
    }
    boom_engine_stop();
    boom_engine_stop_output();
}
