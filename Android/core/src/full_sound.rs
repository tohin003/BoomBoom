//! The sound processor (`ffi::Dsp`) for an app that calls from any thread: one at a time on each side of it.

use std::sync::{Mutex, PoisonError};

use crate::ffi::{BoomDSP, Dsp, Levels, Loudness, Sound};

pub struct FullDsp {
    dsp: Dsp,
    /// The processor asks for one thread at a time on each side: here the one that sets the sound…
    control: Mutex<()>,
    /// …and here the one that reads levels and the spectrum. The audio thread takes neither.
    readers: Mutex<()>,
}

impl FullDsp {
    pub fn new(sample_rate: f64) -> FullDsp {
        FullDsp { dsp: Dsp::new(sample_rate), control: Mutex::new(()), readers: Mutex::new(()) }
    }

    /// For the audio thread.
    pub fn raw(&self) -> *mut BoomDSP {
        self.dsp.raw()
    }

    pub fn set_sound(&self, sound: &Sound) {
        let _one = self.control.lock().unwrap_or_else(PoisonError::into_inner);
        self.dsp.set_sound(sound)
    }

    pub fn set_separation(&self, amount: f32, degrees: f32) {
        let _one = self.control.lock().unwrap_or_else(PoisonError::into_inner);
        self.dsp.set_separation(amount, degrees)
    }

    pub fn take_levels(&self) -> Levels {
        let _one = self.readers.lock().unwrap_or_else(PoisonError::into_inner);
        self.dsp.take_levels()
    }

    pub fn spectrum(&self, bands: usize, low_hz: f64, high_hz: f64) -> Vec<f32> {
        let _one = self.readers.lock().unwrap_or_else(PoisonError::into_inner);
        self.dsp.spectrum(bands, low_hz, high_hz)
    }

    /// Before and after the processor, once enough has been heard to say.
    pub fn loudness(&self) -> Option<Loudness> {
        self.dsp.loudness()
    }
}
