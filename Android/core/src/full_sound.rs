//! The full sound processor, the one the iPhone and Mac apps run (`BoomSound.h`): free points besides the ten bands,
//! the loudness meter, and the exact curves. `ffi.rs` declares the rest of the same C.

use std::os::raw::c_double;
use std::sync::{Mutex, PoisonError};

use crate::ffi::{self, BoomDSP, Levels, SoundParams};

pub const MOST_POINTS: usize = 16;

/// `BoomPoint` in `BoomSound.h`. `kind` counts from 0: bell, low shelf, high shelf, low cut, high cut, notch.
#[repr(C)]
#[derive(Clone, Copy, Debug, Default, PartialEq)]
pub struct Point {
    pub id: u64,
    pub kind: i32,
    pub enabled: bool,
    pub frequency: f64,
    pub gain_db: f64,
    pub q: f64,
}

/// `BoomSound` in `BoomSound.h`. `mode` 0 is the ten bands, 1 the free points.
#[repr(C)]
#[derive(Clone, Copy, Debug, Default, PartialEq)]
pub struct Sound {
    pub params: SoundParams,
    pub mode: i32,
    pub point_count: u32,
    pub points: [Point; MOST_POINTS],
    pub full: bool,
}

#[repr(C)]
#[derive(Clone, Copy, Debug)]
struct BoomLoudness {
    before: f32,
    after: f32,
    valid: bool,
}

unsafe extern "C" {
    fn boom_dsp_create_full(sample_rate: c_double) -> *mut BoomDSP;
    fn boom_dsp_set_sound(dsp: *mut BoomDSP, sound: *const Sound);
    fn boom_sound_response(
        sound: *const Sound,
        sample_rate: c_double,
        frequencies: *const c_double,
        count: u32,
        decibels: *mut c_double,
    );
    fn boom_sound_peak_response(sound: *const Sound, sample_rate: c_double) -> c_double;
    fn boom_dsp_loudness(dsp: *mut BoomDSP) -> BoomLoudness;
}

/// Decibels of `sound` at each frequency.
pub fn response(sound: &Sound, sample_rate: f64, frequencies: &[f64], decibels: &mut [f64]) {
    let count = frequencies.len().min(decibels.len()) as u32;
    unsafe { boom_sound_response(sound, sample_rate, frequencies.as_ptr(), count, decibels.as_mut_ptr()) }
}

pub fn peak_response(sound: &Sound, sample_rate: f64) -> f64 {
    unsafe { boom_sound_peak_response(sound, sample_rate) }
}

pub struct FullDsp {
    raw: *mut BoomDSP,
    /// The processor asks for one thread at a time on each side: here the one that sets the sound…
    control: Mutex<()>,
    /// …and here the one that reads levels and the spectrum. The audio thread takes neither.
    readers: Mutex<()>,
}

// The processor is made for one audio thread beside a control and a reading thread; the mutexes keep to that.
unsafe impl Send for FullDsp {}
unsafe impl Sync for FullDsp {}

impl FullDsp {
    pub fn new(sample_rate: f64) -> FullDsp {
        let raw = unsafe { boom_dsp_create_full(sample_rate) };
        assert!(!raw.is_null(), "no memory for the sound processor");
        FullDsp { raw, control: Mutex::new(()), readers: Mutex::new(()) }
    }

    /// For the audio thread.
    pub fn raw(&self) -> *mut BoomDSP {
        self.raw
    }

    pub fn set_sound(&self, sound: &Sound) {
        let _one = self.control.lock().unwrap_or_else(PoisonError::into_inner);
        unsafe { boom_dsp_set_sound(self.raw, sound) }
    }

    pub fn take_levels(&self) -> Levels {
        let _one = self.readers.lock().unwrap_or_else(PoisonError::into_inner);
        let mut levels = Levels::default();
        unsafe { ffi::boom_dsp_take_levels(self.raw, &mut levels) };
        levels
    }

    pub fn spectrum(&self, decibels: &mut [f32], low_hz: f64, high_hz: f64) {
        let _one = self.readers.lock().unwrap_or_else(PoisonError::into_inner);
        unsafe { ffi::boom_dsp_spectrum(self.raw, decibels.as_mut_ptr(), decibels.len() as u32, low_hz, high_hz) }
    }

    /// Before and after the processor, once enough has been heard to say.
    pub fn loudness(&self) -> Option<(f32, f32)> {
        let loudness = unsafe { boom_dsp_loudness(self.raw) };
        loudness.valid.then_some((loudness.before, loudness.after))
    }
}

impl Drop for FullDsp {
    fn drop(&mut self) {
        unsafe { ffi::boom_dsp_destroy(self.raw) }
    }
}
