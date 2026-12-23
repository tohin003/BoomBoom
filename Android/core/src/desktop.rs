//! The engine behind the C interface (`c_api.rs`), one per process: the playback pipeline, the full sound processor
//! and an output that always runs at real time. The output thread plays through the default device (`wasapi.rs`), and
//! while there is none it pulls the same frames in silence, so a song goes on when the headphones are unplugged and
//! is heard again when a device appears.

use std::sync::atomic::{AtomicBool, AtomicU64, Ordering};
use std::sync::{Arc, Mutex, MutexGuard, OnceLock, PoisonError};
use std::thread::{self, JoinHandle};
use std::time::{Duration, Instant};

use crate::engine::EventQueue;
use crate::full_sound::FullDsp;
use crate::output::render_block;
use crate::pipeline::{PlaybackPipeline, SAMPLE_RATE};

const BLOCK_FRAMES: usize = 2048;
/// How long the silent clock runs before it looks for a device again without having been told of one.
const LOOK_AGAIN: Duration = Duration::from_secs(1);

#[derive(Clone, Debug, Default, PartialEq)]
pub struct Device {
    pub name: String,
    /// What the device itself runs at.
    pub native_rate: u32,
    pub native_channels: u32,
    /// The system converts from our 48 kHz stereo.
    pub resampled: bool,
    pub buffer_frames: u32,
}

/// Where the sound goes. Changed by `Desktop::start`, `Desktop::stop` and the output thread between two streams.
#[derive(Clone, Debug, Default, PartialEq)]
pub enum Outlet {
    #[default]
    Stopped,
    /// Running without a device.
    Silent,
    Device(Device),
}

#[derive(Default)]
pub struct Counters {
    pub frames: AtomicU64,
    /// Frames for which the renderer had audio to give.
    pub sounding: AtomicU64,
    pub underruns: AtomicU64,
    /// Streams that ended without being asked to: a device gone, or another one made the default.
    pub reopens: AtomicU64,
}

pub struct Desktop {
    pub pipeline: PlaybackPipeline,
    pub dsp: FullDsp,
    pub events: Arc<EventQueue>,
    pub counters: Counters,
    outlet: Mutex<Outlet>,
    quit: AtomicBool,
    thread: Mutex<Option<JoinHandle<()>>>,
}

static DESKTOP: OnceLock<Desktop> = OnceLock::new();

/// The process's engine, made on first use and never dropped, so the output thread may borrow it.
pub fn desktop() -> &'static Desktop {
    DESKTOP.get_or_init(|| {
        let pipeline = PlaybackPipeline::new();
        let events = Arc::new(EventQueue::default());
        let queue = events.clone();
        pipeline.set_event_sink(Some(Box::new(move |event| queue.push(event))));
        Desktop {
            pipeline,
            dsp: FullDsp::new(SAMPLE_RATE),
            events,
            counters: Counters::default(),
            outlet: Mutex::default(),
            quit: AtomicBool::new(false),
            thread: Mutex::default(),
        }
    })
}

fn lock<T>(mutex: &Mutex<T>) -> MutexGuard<'_, T> {
    mutex.lock().unwrap_or_else(PoisonError::into_inner)
}

impl Desktop {
    /// Starts the output, or leaves it running. False only when the system has no thread to give.
    pub fn start(&'static self) -> bool {
        let mut thread = lock(&self.thread);
        if thread.as_ref().is_some_and(|t| !t.is_finished()) {
            return true;
        }
        self.quit.store(false, Ordering::Release);
        *lock(&self.outlet) = Outlet::Silent;
        match thread::Builder::new().name("BoomBoom output".into()).spawn(|| self.run()) {
            Ok(started) => {
                *thread = Some(started);
                true
            }
            Err(_) => {
                *lock(&self.outlet) = Outlet::Stopped;
                false
            }
        }
    }

    /// Stops the output and waits until its thread has let go of the device.
    pub fn stop(&self) {
        let mut thread = lock(&self.thread);
        self.quit.store(true, Ordering::Release);
        if let Some(running) = thread.take() {
            let _ = running.join();
        }
        *lock(&self.outlet) = Outlet::Stopped;
    }

    pub fn outlet(&self) -> Outlet {
        lock(&self.outlet).clone()
    }

    #[cfg(windows)]
    fn run(&self) {
        let mut puller = Puller::new(self);
        let devices = match std::env::var_os("BOOM_NULL_AUDIO") {
            Some(value) if value == "1" => None,
            _ => crate::wasapi::Devices::new().ok(),
        };
        let mut clock = SilentClock::start();
        while !self.quitting() {
            let Some(devices) = &devices else {
                clock.run(&mut puller, LOOK_AGAIN, || self.quitting());
                continue;
            };
            let Ok(stream) = devices.open() else {
                clock.run(&mut puller, LOOK_AGAIN, || self.quitting() || devices.changed());
                continue;
            };
            *lock(&self.outlet) = Outlet::Device(stream.device.clone());
            let opened = Instant::now();
            stream.play(&mut puller, || self.quitting() || devices.changed());
            *lock(&self.outlet) = Outlet::Silent;
            clock = SilentClock::start();
            if !self.quitting() {
                self.counters.reopens.fetch_add(1, Ordering::Relaxed);
                // A device that opens and dies at once must not keep this thread busy.
                if opened.elapsed() < LOOK_AGAIN {
                    clock.run(&mut puller, LOOK_AGAIN / 4, || self.quitting());
                }
            }
        }
    }

    #[cfg(not(windows))]
    fn run(&self) {
        let mut puller = Puller::new(self);
        let mut clock = SilentClock::start();
        while !self.quitting() {
            clock.run(&mut puller, LOOK_AGAIN, || self.quitting());
        }
    }

    fn quitting(&self) -> bool {
        self.quit.load(Ordering::Acquire)
    }
}

/// Takes frames out of the engine, on the output thread only. Real-time safe once made.
pub struct Puller<'a> {
    engine: &'a Desktop,
    left: Vec<f32>,
    right: Vec<f32>,
}

impl<'a> Puller<'a> {
    fn new(engine: &'a Desktop) -> Self {
        Puller { engine, left: vec![0.0; BLOCK_FRAMES], right: vec![0.0; BLOCK_FRAMES] }
    }

    /// Pulls `frames` and hands each block to `take`. Returns whether all of it was silence.
    pub fn pull(&mut self, frames: usize, mut take: impl FnMut(&[f32], &[f32])) -> bool {
        let mut left_over = frames;
        let mut all_silent = true;
        let mut sounding = 0;
        while left_over > 0 {
            let count = left_over.min(BLOCK_FRAMES);
            let (left, right) = (&mut self.left[..count], &mut self.right[..count]);
            // The engine lives as long as the process, and only the output thread has a `Puller`.
            let (holding, silent) =
                unsafe { render_block(self.engine.pipeline.renderer_raw(), self.engine.dsp.raw(), left, right) };
            take(left, right);
            all_silent &= silent;
            if !holding {
                sounding += count as u64;
            }
            left_over -= count;
        }
        self.engine.counters.frames.fetch_add(frames as u64, Ordering::Relaxed);
        self.engine.counters.sounding.fetch_add(sounding, Ordering::Relaxed);
        all_silent
    }

    pub fn underran(&self) {
        self.engine.counters.underruns.fetch_add(1, Ordering::Relaxed);
    }
}

/// Pulls and drops frames at the rate a device would.
struct SilentClock {
    since: Instant,
    pulled: u64,
}

impl SilentClock {
    fn start() -> Self {
        SilentClock { since: Instant::now(), pulled: 0 }
    }

    fn run(&mut self, puller: &mut Puller, time: Duration, stop: impl Fn() -> bool) {
        let until = Instant::now() + time;
        while !stop() && Instant::now() < until {
            thread::sleep(Duration::from_millis(10));
            let due = (self.since.elapsed().as_secs_f64() * SAMPLE_RATE) as u64;
            let behind = due.saturating_sub(self.pulled);
            // After the computer slept, the song goes on from where it was instead of racing to catch up.
            if behind <= SAMPLE_RATE as u64 / 2 {
                puller.pull(behind as usize, |_, _| ());
            }
            self.pulled = due.max(self.pulled);
        }
    }
}
