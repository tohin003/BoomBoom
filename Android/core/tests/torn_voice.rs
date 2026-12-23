//! The full processor does not tear a voice: the same check, on the same made-up song, as the Mac's and the iPhone's
//! (`Packages/BoomEngine/Tests/CTornVoice`, which explains the numbers). Plain C, built by `build.rs`.

use boomcore::ffi::SoundParams;

/// `BoomSound` in `BoomSound.h`; the points are not used here.
#[repr(C)]
#[derive(Clone, Copy)]
struct Point {
    id: u64,
    kind: u32,
    enabled: bool,
    frequency: f64,
    gain_db: f64,
    q: f64,
}

#[repr(C)]
#[derive(Clone, Copy)]
struct Sound {
    params: SoundParams,
    mode: u32,
    point_count: u32,
    points: [Point; 16],
    full: bool,
}

/// `TornVoice` in `TornVoice.h`.
#[repr(C)]
#[derive(Debug)]
struct TornVoice {
    worst: f64,
    most: f64,
    worst_at: f64,
    pull: f64,
    peak: f64,
    loudness: f64,
}

unsafe extern "C" {
    fn torn_voice(sound: *const Sound, left: *const f32, right: *const f32, frames: u32) -> TornVoice;
    fn torn_voice_song(left: *mut f32, right: *mut f32, frames: u32);
    fn torn_voice_owners_sound(limiter: bool) -> Sound;
    fn torn_voice_largest_sound(limiter: bool) -> Sound;
}

fn measure(sound: &Sound) -> TornVoice {
    let frames = 12 * 48_000;
    let (mut left, mut right) = (vec![0f32; frames], vec![0f32; frames]);
    // Both fill or read exactly `frames` samples of each side.
    unsafe {
        torn_voice_song(left.as_mut_ptr(), right.as_mut_ptr(), frames as u32);
        torn_voice(sound, left.as_ptr(), right.as_ptr(), frames as u32)
    }
}

#[test]
fn a_boosted_voice_is_not_torn() {
    for limiter in [true, false] {
        let sound = unsafe { torn_voice_owners_sound(limiter) };
        assert!(sound.full && sound.params.boost_db == 3.5 && sound.params.limiter == limiter);
        let result = measure(&sound);
        assert!(result.worst < -1.0 && result.pull < 1.5 && result.peak < -0.3, "{result:?}");
        // Not by turning it all down.
        assert!(result.loudness > -4.4, "{result:?}");
    }
}

#[test]
fn nor_with_every_slider_up() {
    for limiter in [true, false] {
        let result = measure(&unsafe { torn_voice_largest_sound(limiter) });
        assert!(result.worst < -1.0 && result.pull < 1.5 && result.peak < -0.3, "{result:?}");
        assert!(result.loudness > -3.5, "{result:?}");
    }
}
