//! The iPhone app's real-time C, compiled into this library by `build.rs` (`Packages/BoomEngine/Sources/CBoomAudio`):
//! the lock-free ring, the click-free renderer and the sound processor. Declarations mirror the headers in its
//! `include/` folder; the small types below wrap the pointers so the rest of the crate never handles them raw.

use std::os::raw::c_double;

#[repr(C)]
pub struct BoomRing {
    _private: [u8; 0],
}

#[repr(C)]
pub struct BoomRenderer {
    _private: [u8; 0],
}

#[repr(C)]
pub struct BoomDSP {
    _private: [u8; 0],
}

pub const BOOM_DSP_BANDS: usize = 10;

/// `BoomSoundParams` in `BoomDSP.h`, field for field.
#[repr(C)]
#[derive(Clone, Copy, Debug, PartialEq)]
pub struct SoundParams {
    pub enabled: bool,
    pub band_gain_db: [f32; BOOM_DSP_BANDS],
    pub preamp_db: f32,
    pub headroom_db: f32,
    pub bass_db: f32,
    pub treble_db: f32,
    pub boost_db: f32,
    pub limiter: bool,
    pub balance: f32,
    pub width: f32,
    pub deep_bass: f32,
    pub air: f32,
    pub crossfeed: f32,
    pub spatial: f32,
}

impl Default for SoundParams {
    /// Off, and everything at its neutral place (as the iPhone app's `SoundProfile()`).
    fn default() -> Self {
        SoundParams {
            enabled: false,
            band_gain_db: [0.0; BOOM_DSP_BANDS],
            preamp_db: 0.0,
            headroom_db: 0.0,
            bass_db: 0.0,
            treble_db: 0.0,
            boost_db: 0.0,
            limiter: true,
            balance: 0.0,
            width: 1.0,
            deep_bass: 0.0,
            air: 0.0,
            crossfeed: 0.0,
            spatial: 0.0,
        }
    }
}

pub const BOOM_DSP_POINTS: usize = 16;

/// `BoomPoint` in `BoomSound.h`: one point of the parametric equaliser.
#[repr(C)]
#[derive(Clone, Copy, Debug, Default, PartialEq)]
pub struct Point {
    pub id: u64,
    /// `BoomPointKind`: bell, low shelf, high shelf, low cut, high cut, notch (0...5).
    pub kind: u32,
    pub enabled: bool,
    pub frequency: f64,
    pub gain_db: f64,
    pub q: f64,
}

pub const BOOM_POINT_KINDS: u32 = 6;

/// `BoomSound` in `BoomSound.h`: everything the processor is told.
#[repr(C)]
#[derive(Clone, Copy, Debug, Default, PartialEq)]
pub struct Sound {
    pub params: SoundParams,
    /// `BoomEqualizerMode`: the ten bands (0) or the points (1).
    pub mode: u32,
    pub point_count: u32,
    pub points: [Point; BOOM_DSP_POINTS],
    pub full: bool,
}

impl From<SoundParams> for Sound {
    fn from(params: SoundParams) -> Self {
        Sound { params, ..Sound::default() }
    }
}

impl Sound {
    /// Points beyond the sixteenth are left out.
    pub fn parametric(params: SoundParams, points: &[Point]) -> Sound {
        let count = points.len().min(BOOM_DSP_POINTS);
        let mut sound = Sound { params, mode: 1, point_count: count as u32, ..Sound::default() };
        sound.points[..count].copy_from_slice(&points[..count]);
        sound
    }
}

/// `BoomLoudness` in `BoomSound.h`.
#[repr(C)]
#[derive(Clone, Copy, Debug, PartialEq)]
pub struct Loudness {
    pub before: f32,
    pub after: f32,
    pub valid: bool,
}

// The places the C compiler gives them, which `layout.c` checks from the other side.
const _: () = {
    use std::mem::{align_of, offset_of, size_of};
    assert!(size_of::<SoundParams>() == 92 && offset_of!(SoundParams, band_gain_db) == 4);
    assert!(offset_of!(SoundParams, preamp_db) == 44 && offset_of!(SoundParams, headroom_db) == 48);
    assert!(offset_of!(SoundParams, bass_db) == 52 && offset_of!(SoundParams, treble_db) == 56);
    assert!(offset_of!(SoundParams, boost_db) == 60 && offset_of!(SoundParams, limiter) == 64);
    assert!(offset_of!(SoundParams, balance) == 68 && offset_of!(SoundParams, width) == 72);
    assert!(offset_of!(SoundParams, deep_bass) == 76 && offset_of!(SoundParams, air) == 80);
    assert!(offset_of!(SoundParams, crossfeed) == 84 && offset_of!(SoundParams, spatial) == 88);
    assert!(size_of::<Point>() == 40 && align_of::<Point>() == 8);
    assert!(offset_of!(Point, id) == 0 && offset_of!(Point, kind) == 8 && offset_of!(Point, enabled) == 12);
    assert!(offset_of!(Point, frequency) == 16 && offset_of!(Point, gain_db) == 24 && offset_of!(Point, q) == 32);
    assert!(size_of::<Sound>() == 752 && offset_of!(Sound, mode) == 92 && offset_of!(Sound, point_count) == 96);
    assert!(offset_of!(Sound, points) == 104 && offset_of!(Sound, full) == 744);
    assert!(size_of::<Loudness>() == 12 && offset_of!(Loudness, after) == 4 && offset_of!(Loudness, valid) == 8);
    assert!(size_of::<Levels>() == 20 && offset_of!(Levels, gain_reduction_db) == 16);
};

/// `BoomLevels` in `BoomDSP.h`.
#[repr(C)]
#[derive(Clone, Copy, Debug, Default, PartialEq)]
pub struct Levels {
    pub peak_left: f32,
    pub peak_right: f32,
    pub rms_left: f32,
    pub rms_right: f32,
    pub gain_reduction_db: f32,
}

unsafe extern "C" {
    pub fn boom_ring_create(capacity_frames: u32, channels: u32) -> *mut BoomRing;
    pub fn boom_ring_destroy(ring: *mut BoomRing);
    pub fn boom_ring_available_read(ring: *const BoomRing) -> u32;
    pub fn boom_ring_available_write(ring: *const BoomRing) -> u32;
    pub fn boom_ring_write(ring: *mut BoomRing, planes: *const *const f32, frames: u32) -> u32;
    pub fn boom_ring_frames_read(ring: *const BoomRing) -> u64;
    pub fn boom_ring_frames_written(ring: *const BoomRing) -> u64;
    pub fn boom_ring_set_finished(ring: *mut BoomRing, finished: bool);
    pub fn boom_ring_is_finished(ring: *const BoomRing) -> bool;
    pub fn boom_ring_underruns(ring: *const BoomRing) -> u32;

    pub fn boom_renderer_create() -> *mut BoomRenderer;
    pub fn boom_renderer_destroy(renderer: *mut BoomRenderer);
    pub fn boom_renderer_swap_ring(renderer: *mut BoomRenderer, ring: *mut BoomRing) -> *mut BoomRing;
    pub fn boom_renderer_set_playing(renderer: *mut BoomRenderer, playing: bool);
    pub fn boom_renderer_set_gain(renderer: *mut BoomRenderer, gain: f32);
    pub fn boom_renderer_render_count(renderer: *const BoomRenderer) -> u64;
    pub fn boom_renderer_is_idle(renderer: *const BoomRenderer) -> bool;
    pub fn boom_renderer_render(renderer: *mut BoomRenderer, left: *mut f32, right: *mut f32, frames: u32) -> bool;

    pub fn boom_dsp_create_full(sample_rate: c_double) -> *mut BoomDSP;
    pub fn boom_dsp_destroy(dsp: *mut BoomDSP);
    pub fn boom_dsp_band_frequency(band: u32) -> c_double;
    pub fn boom_dsp_latency(dsp: *const BoomDSP) -> u32;
    pub fn boom_dsp_set_sound(dsp: *mut BoomDSP, sound: *const Sound);
    pub fn boom_dsp_loudness(dsp: *mut BoomDSP) -> Loudness;
    pub fn boom_dsp_process(dsp: *mut BoomDSP, left: *mut f32, right: *mut f32, frames: u32, input_silent: bool)
    -> bool;
    pub fn boom_dsp_set_head_turn(dsp: *mut BoomDSP, radians: f32);
    pub fn boom_dsp_set_separation(dsp: *mut BoomDSP, amount: f32, degrees: f32);
    pub fn boom_dsp_take_levels(dsp: *mut BoomDSP, levels: *mut Levels);
    pub fn boom_dsp_spectrum(dsp: *mut BoomDSP, decibels: *mut f32, bands: u32, low_hz: c_double, high_hz: c_double);
    pub fn boom_sound_response(
        sound: *const Sound,
        sample_rate: c_double,
        frequencies: *const c_double,
        count: u32,
        decibels: *mut c_double,
    );
    pub fn boom_sound_peak_response(sound: *const Sound, sample_rate: c_double) -> c_double;
}

/// A ring pointer that may be handed between threads: the ring's own functions are what make that safe (one writer,
/// one reader, atomics inside).
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct RingPtr(pub *mut BoomRing);
unsafe impl Send for RingPtr {}
unsafe impl Sync for RingPtr {}

impl RingPtr {
    pub fn create(frames: u32) -> Option<RingPtr> {
        let raw = unsafe { boom_ring_create(frames, 2) };
        (!raw.is_null()).then_some(RingPtr(raw))
    }
    pub fn available_read(self) -> u32 {
        unsafe { boom_ring_available_read(self.0) }
    }
    pub fn available_write(self) -> u32 {
        unsafe { boom_ring_available_write(self.0) }
    }
    pub fn frames_read(self) -> u64 {
        unsafe { boom_ring_frames_read(self.0) }
    }
    pub fn frames_written(self) -> u64 {
        unsafe { boom_ring_frames_written(self.0) }
    }
    pub fn is_finished(self) -> bool {
        unsafe { boom_ring_is_finished(self.0) }
    }
    pub fn set_finished(self, finished: bool) {
        unsafe { boom_ring_set_finished(self.0, finished) }
    }
    /// Writer thread only.
    pub fn write(self, left: &[f32], right: &[f32]) -> u32 {
        let frames = left.len().min(right.len()) as u32;
        let planes = [left.as_ptr(), right.as_ptr()];
        unsafe { boom_ring_write(self.0, planes.as_ptr(), frames) }
    }
    /// # Safety
    /// Nothing may use the ring afterwards (the renderer has let go of it for at least one render call).
    pub unsafe fn destroy(self) {
        unsafe { boom_ring_destroy(self.0) }
    }
}

/// The sound processor (`BoomDSP`). Control calls from any one thread; `process` from the audio thread only.
pub struct Dsp {
    raw: *mut BoomDSP,
}

unsafe impl Send for Dsp {}
unsafe impl Sync for Dsp {}

impl Dsp {
    pub fn new(sample_rate: f64) -> Dsp {
        let raw = unsafe { boom_dsp_create_full(sample_rate) };
        assert!(!raw.is_null(), "no memory for the sound processor");
        Dsp { raw }
    }

    pub fn raw(&self) -> *mut BoomDSP {
        self.raw
    }

    pub fn latency(&self) -> u32 {
        unsafe { boom_dsp_latency(self.raw) }
    }

    pub fn set_sound(&self, sound: &Sound) {
        unsafe { boom_dsp_set_sound(self.raw, sound) }
    }

    /// The audio thread. Returns true when the output is all zeros.
    pub fn process(&self, left: &mut [f32], right: &mut [f32], input_silent: bool) -> bool {
        let frames = left.len().min(right.len()) as u32;
        unsafe { boom_dsp_process(self.raw, left.as_mut_ptr(), right.as_mut_ptr(), frames, input_silent) }
    }

    pub fn set_head_turn(&self, radians: f32) {
        unsafe { boom_dsp_set_head_turn(self.raw, radians) }
    }

    pub fn set_separation(&self, amount: f32, degrees: f32) {
        unsafe { boom_dsp_set_separation(self.raw, amount, degrees) }
    }

    pub fn take_levels(&self) -> Levels {
        let mut levels = Levels::default();
        unsafe { boom_dsp_take_levels(self.raw, &mut levels) };
        levels
    }

    /// Before and after the amplifier over the last three seconds, in LUFS; None until there is something to tell.
    pub fn loudness(&self) -> Option<Loudness> {
        let loudness = unsafe { boom_dsp_loudness(self.raw) };
        loudness.valid.then_some(loudness)
    }

    pub fn spectrum(&self, bands: usize, low_hz: f64, high_hz: f64) -> Vec<f32> {
        let mut result = vec![-120.0f32; bands];
        if bands > 0 {
            unsafe { boom_dsp_spectrum(self.raw, result.as_mut_ptr(), bands as u32, low_hz, high_hz) };
        }
        result
    }
}

impl Drop for Dsp {
    fn drop(&mut self) {
        unsafe { boom_dsp_destroy(self.raw) }
    }
}

/// The gain in decibels that the bands or points, bass and treble of `sound` give at each frequency: the curve a screen draws.
pub fn response(sound: &Sound, sample_rate: f64, frequencies: &[f64]) -> Vec<f64> {
    let mut result = vec![0.0; frequencies.len()];
    if !frequencies.is_empty() {
        unsafe {
            boom_sound_response(sound, sample_rate, frequencies.as_ptr(), frequencies.len() as u32, result.as_mut_ptr())
        };
    }
    result
}

/// The largest gain of that curve between 20 Hz and 20 kHz, in decibels, never below 0.
pub fn peak_response(sound: &Sound, sample_rate: f64) -> f64 {
    unsafe { boom_sound_peak_response(sound, sample_rate) }
}

/// The bands' centre frequencies in hertz.
pub fn band_frequencies() -> [f64; BOOM_DSP_BANDS] {
    std::array::from_fn(|band| unsafe { boom_dsp_band_frequency(band as u32) })
}
