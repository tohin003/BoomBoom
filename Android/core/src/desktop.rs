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
    /// Certainly the computer's own loudspeakers (`own_speakers.rs`).
    pub own_speakers: bool,
}

/// The way to the default device, made anew for every stream: what Windows gave before its sound service went away is
/// dead for good.
pub trait Devices {
    /// None when there is no device, or when it refuses.
    fn open(&self) -> Option<Box<dyn Stream>>;
    /// Another device became the default since `open`.
    fn changed(&self) -> bool;
}

pub trait Stream {
    fn device(&self) -> Device;
    /// Plays until `stop` says so or the device is lost.
    fn play(&self, puller: &mut Puller, stop: &dyn Fn() -> bool);
}

/// None while Windows' sound service is not there.
fn connect() -> Option<Box<dyn Devices>> {
    #[cfg(windows)]
    if std::env::var_os("BOOM_NULL_AUDIO").is_none_or(|value| value != "1") {
        return crate::wasapi::DefaultDevice::new().ok().map(|devices| Box::new(devices) as _);
    }
    None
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
    /// How far left and right are to be kept apart, and the angle of the loudspeakers, while these are the computer's own.
    separation: Mutex<(f32, f32)>,
    quit: AtomicBool,
    thread: Mutex<Option<JoinHandle<()>>>,
}

static DESKTOP: OnceLock<Desktop> = OnceLock::new();

/// The process's engine, made on first use and never dropped, so the output thread may borrow it.
pub fn desktop() -> &'static Desktop {
    DESKTOP.get_or_init(Desktop::new)
}

fn lock<T>(mutex: &Mutex<T>) -> MutexGuard<'_, T> {
    mutex.lock().unwrap_or_else(PoisonError::into_inner)
}

impl Desktop {
    fn new() -> Desktop {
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
            separation: Mutex::default(),
            quit: AtomicBool::new(false),
            thread: Mutex::default(),
        }
    }

    /// Starts the output, or leaves it running. False only when the system has no thread to give.
    pub fn start(&'static self) -> bool {
        let mut thread = lock(&self.thread);
        if thread.as_ref().is_some_and(|t| !t.is_finished()) {
            return true;
        }
        self.quit.store(false, Ordering::Release);
        *lock(&self.outlet) = Outlet::Silent;
        match thread::Builder::new().name("BoomBoom output".into()).spawn(|| self.run(connect)) {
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

    fn set_outlet(&self, outlet: Outlet) {
        *lock(&self.outlet) = outlet;
        self.tell_separation();
    }

    pub fn set_separation(&self, amount: f32, degrees: f32) {
        *lock(&self.separation) = (amount, degrees);
        self.tell_separation();
    }

    /// Decided here as well as in the app, which hears of another device up to a second later. Between two devices it stays
    /// as it is: nobody hears it.
    fn tell_separation(&self) {
        let separation = lock(&self.separation);
        if let Outlet::Device(device) = &*lock(&self.outlet) {
            let amount = if device.own_speakers { separation.0 } else { 0.0 };
            self.dsp.set_separation(amount, separation.1);
        }
    }

    /// The output thread's life. Nothing ends it but `quit`: whatever is missing or refuses is asked for again, once a second or
    /// as soon as Windows says that something changed.
    fn run<'a>(&self, connect: impl Fn() -> Option<Box<dyn Devices + 'a>>) {
        let mut puller = Puller::new(self);
        let mut clock = SilentClock::start();
        while !self.quitting() {
            let devices = connect();
            let changed = || devices.as_ref().is_some_and(|devices| devices.changed());
            let Some(stream) = devices.as_ref().and_then(|devices| devices.open()) else {
                clock.run(&mut puller, LOOK_AGAIN, || self.quitting() || changed());
                continue;
            };
            self.set_outlet(Outlet::Device(stream.device()));
            let opened = Instant::now();
            stream.play(&mut puller, &|| self.quitting() || changed());
            drop(stream);
            self.set_outlet(Outlet::Silent);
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
        loop {
            // Before the question, so that something that never stops changing cannot keep this thread busy.
            thread::sleep(Duration::from_millis(10));
            let due = (self.since.elapsed().as_secs_f64() * SAMPLE_RATE) as u64;
            let behind = due.saturating_sub(self.pulled);
            // After the computer slept, the song goes on from where it was instead of racing to catch up.
            if behind <= SAMPLE_RATE as u64 / 2 {
                puller.pull(behind as usize, |_, _| ());
            }
            self.pulled = due.max(self.pulled);
            if stop() || Instant::now() >= until {
                break;
            }
        }
    }
}

#[cfg(test)]
mod tests {
    use std::sync::atomic::AtomicU32;

    use super::*;
    use crate::c_api::*;
    use crate::demux::{Codec, PacketRef, TrackInfo};
    use crate::ffi::{Point, Sound, SoundParams, boom_dsp_process};
    use crate::pipeline::PipelineEvent;
    use crate::track::TrackBuffer;

    // The output thread, with a made-up Windows

    #[derive(Clone, Copy, PartialEq)]
    enum Sight {
        /// The sound service is not there: not even the question for a device can be asked.
        NoService,
        Refuses,
        DiesAtOnce,
        Plays(&'static str),
    }

    struct World {
        sight: Mutex<Sight>,
        /// Goes up when the made-up Windows tells of another default device.
        told: AtomicU32,
        asked: AtomicU32,
    }

    /// The way as it was after so many changes.
    struct Way(Arc<World>, u32);
    struct Playing(Arc<World>, Sight);

    impl World {
        fn new(sight: Sight) -> Arc<World> {
            Arc::new(World { sight: Mutex::new(sight), told: AtomicU32::new(0), asked: AtomicU32::new(0) })
        }
        fn becomes(&self, sight: Sight, is_told: bool) {
            *lock(&self.sight) = sight;
            self.told.fetch_add(is_told.into(), Ordering::Release);
        }
        fn asked(&self) -> u32 {
            self.asked.load(Ordering::Relaxed)
        }
    }

    impl Devices for Way {
        fn open(&self) -> Option<Box<dyn Stream>> {
            let sight = *lock(&self.0.sight);
            matches!(sight, Sight::DiesAtOnce | Sight::Plays(_)).then(|| Box::new(Playing(self.0.clone(), sight)) as _)
        }
        fn changed(&self) -> bool {
            self.0.told.load(Ordering::Acquire) != self.1
        }
    }

    impl Stream for Playing {
        fn device(&self) -> Device {
            let name = if let Sight::Plays(name) = self.1 { name } else { "dying" };
            Device { name: name.into(), ..Device::default() }
        }
        fn play(&self, puller: &mut Puller, stop: &dyn Fn() -> bool) {
            let mut clock = SilentClock::start();
            while !stop() && *lock(&self.0.sight) == self.1 && self.1 != Sight::DiesAtOnce {
                clock.run(puller, Duration::from_millis(10), || false);
            }
        }
    }

    /// Runs the output thread in a world while `work` looks on, and ends it also when `work` fails.
    fn in_world(world: &Arc<World>, work: impl FnOnce(&Desktop)) {
        struct Quit<'a>(&'a Desktop);
        impl Drop for Quit<'_> {
            fn drop(&mut self) {
                self.0.quit.store(true, Ordering::Release);
            }
        }
        let engine = Desktop::new();
        thread::scope(|scope| {
            let _quit = Quit(&engine);
            scope.spawn(|| {
                engine.run(|| {
                    world.asked.fetch_add(1, Ordering::Relaxed);
                    let told = world.told.load(Ordering::Acquire);
                    (*lock(&world.sight) != Sight::NoService).then(|| Box::new(Way(world.clone(), told)) as _)
                })
            });
            work(&engine);
        });
    }

    fn plays_through(engine: &Desktop, name: &str, within: Duration) {
        let start = Instant::now();
        while !matches!(engine.outlet(), Outlet::Device(device) if device.name == name) {
            assert!(start.elapsed() < within, "after {within:?} not {name:?} but {:?}", engine.outlet());
            thread::sleep(Duration::from_millis(5));
        }
    }

    /// The song's clock goes on whatever the devices do.
    fn keeps_time(engine: &Desktop, during: Duration) {
        let count = || engine.counters.frames.load(Ordering::Relaxed);
        let (from, start) = (count(), Instant::now());
        thread::sleep(during);
        let (heard, wall) = ((count() - from) as f64 / SAMPLE_RATE, start.elapsed().as_secs_f64());
        assert!((heard - wall).abs() < 0.3, "{heard:.2} s in {wall:.2} s");
    }

    const SOON: Duration = Duration::from_millis(500);
    /// Longer than it takes to look again without having been told.
    const LATER: Duration = Duration::from_millis(1800);

    #[test]
    fn a_sound_service_that_comes_up_late_is_found() {
        let world = World::new(Sight::NoService);
        in_world(&world, |engine| {
            keeps_time(engine, Duration::from_millis(2500));
            assert!(world.asked() <= 4, "asked {} times", world.asked());
            world.becomes(Sight::Plays("speakers"), false);
            plays_through(engine, "speakers", LATER);
            keeps_time(engine, SOON);
        });
    }

    #[test]
    fn a_service_that_goes_away_while_playing_is_found_again() {
        let world = World::new(Sight::Plays("speakers"));
        in_world(&world, |engine| {
            plays_through(engine, "speakers", SOON);
            world.becomes(Sight::NoService, false);
            keeps_time(engine, Duration::from_millis(1500));
            assert_eq!(engine.outlet(), Outlet::Silent);
            world.becomes(Sight::Plays("speakers"), false);
            plays_through(engine, "speakers", LATER);
        });
    }

    #[test]
    fn gone_back_and_changed() {
        let world = World::new(Sight::Plays("speakers"));
        in_world(&world, |engine| {
            plays_through(engine, "speakers", SOON);
            thread::sleep(LOOK_AGAIN);
            // The user picks another one while the first still works.
            world.becomes(Sight::Plays("headphones"), true);
            plays_through(engine, "headphones", SOON);
            thread::sleep(LOOK_AGAIN);
            world.becomes(Sight::Refuses, true);
            keeps_time(engine, SOON);
            assert_eq!(engine.outlet(), Outlet::Silent);
            // Told of it, it does not wait out its second.
            world.becomes(Sight::Plays("speakers"), true);
            plays_through(engine, "speakers", SOON);
            assert_eq!(engine.counters.reopens.load(Ordering::Relaxed), 2);
        });
    }

    #[test]
    fn a_device_that_opens_and_dies_at_once_keeps_nobody_busy() {
        let world = World::new(Sight::DiesAtOnce);
        in_world(&world, |engine| {
            keeps_time(engine, Duration::from_secs(2));
            assert!((4..=10).contains(&world.asked()), "asked {} times in two seconds", world.asked());
            world.becomes(Sight::Plays("speakers"), false);
            plays_through(engine, "speakers", SOON);
        });
    }

    #[test]
    fn a_device_that_refuses_for_ten_seconds_plays_after_them() {
        let world = World::new(Sight::Refuses);
        in_world(&world, |engine| {
            keeps_time(engine, Duration::from_secs(10));
            assert!((8..=11).contains(&world.asked()), "asked {} times in ten seconds", world.asked());
            world.becomes(Sight::Plays("speakers"), false);
            plays_through(engine, "speakers", LATER);
        });
    }

    #[test]
    fn a_storm_of_changes_keeps_nobody_busy() {
        let world = World::new(Sight::Refuses);
        in_world(&world, |engine| {
            let start = Instant::now();
            while start.elapsed() < Duration::from_secs(1) {
                world.becomes(Sight::Refuses, true);
                thread::yield_now();
            }
            assert!(world.asked() <= 110, "asked {} times in a second", world.asked());
            keeps_time(engine, SOON);
        });
    }

    // Separation, and the whole chain

    fn device(own_speakers: bool) -> Outlet {
        Outlet::Device(Device { own_speakers, ..Device::default() })
    }

    /// The loudest sample on the right while a tone plays on the left alone, in the last half of a second of it.
    fn right_side(engine: &Desktop) -> f32 {
        let mut loudest = 0f32;
        for block in 0..100 {
            let tone = |n: usize| 0.2 * (std::f64::consts::TAU * 1000.0 * (block * 480 + n) as f64 / SAMPLE_RATE).sin();
            let mut left: Vec<f32> = (0..480).map(|n| tone(n) as f32).collect();
            let mut right = vec![0f32; 480];
            // No output thread runs here.
            unsafe { boom_dsp_process(engine.dsp.raw(), left.as_mut_ptr(), right.as_mut_ptr(), 480, false) };
            if block >= 50 {
                loudest = right.iter().fold(loudest, |most, sample| most.max(sample.abs()));
            }
        }
        loudest
    }

    #[test]
    fn only_the_computers_own_loudspeakers_are_kept_apart() {
        let engine = Desktop::new();
        engine.set_separation(1.0, 14.0);
        assert_eq!(right_side(&engine), 0.0, "before a device is known");
        engine.set_outlet(device(true));
        assert!(right_side(&engine) > 0.005, "own loudspeakers");
        // Headphones go in: the app does not know yet.
        engine.set_outlet(Outlet::Silent);
        engine.set_outlet(device(false));
        assert_eq!(right_side(&engine), 0.0, "headphones");
        engine.set_separation(1.0, 16.0);
        assert_eq!(right_side(&engine), 0.0, "asked for again over headphones");
        engine.set_outlet(device(true));
        assert!(right_side(&engine) > 0.005, "and back");
        engine.set_separation(0.0, 14.0);
        assert_eq!(right_side(&engine), 0.0, "switched off");
    }

    /// Two minutes of a bass line, a chord that wanders from side to side and a drum of noise, as an Opus stream.
    fn two_minutes() -> TrackBuffer {
        const PACKET: usize = 960;
        let head = [b"OpusHead".as_slice(), &[1, 2, 0, 0, 0x80, 0xBB, 0, 0, 0, 0, 0]].concat();
        let track = TrackBuffer::new();
        let info = TrackInfo {
            codec: Codec::Opus,
            timescale: SAMPLE_RATE as u32,
            sample_rate: SAMPLE_RATE,
            channels: 2,
            magic_cookie: head,
            audio_specific_config: Vec::new(),
            lead_in: 0,
            default_packet_duration: Some(PACKET as u32),
            duration: Some(120.0),
        };
        track.set_track(&info, None);
        let mut error = 0;
        let encoder = unsafe {
            opusic_sys::opus_encoder_create(SAMPLE_RATE as i32, 2, opusic_sys::OPUS_APPLICATION_AUDIO, &mut error)
        };
        assert!(!encoder.is_null() && error == 0);
        let mut noise = 1u64;
        let mut samples = [0f32; 2 * PACKET];
        let mut bytes = [0u8; 4000];
        for packet in 0..120 * SAMPLE_RATE as usize / PACKET {
            for (n, pair) in samples.chunks_exact_mut(2).enumerate() {
                let at = (packet * PACKET + n) as f64 / SAMPLE_RATE;
                let wave = |hertz: f64| (std::f64::consts::TAU * hertz * at).sin();
                noise = noise.wrapping_mul(6_364_136_223_846_793_005).wrapping_add(1_442_695_040_888_963_407);
                let hiss = (noise >> 40) as f64 / (1u64 << 23) as f64 - 1.0;
                let drum = hiss * (-12.0 * (at * 2.0).fract()).exp();
                let (bass, chord, side) = (wave(55.0), wave(440.0) + wave(554.4) + wave(659.3), wave(0.3));
                pair[0] = (0.35 * bass + 0.12 * chord * (1.0 + side) + 0.4 * drum) as f32;
                pair[1] = (0.35 * bass + 0.12 * chord * (1.0 - side) + 0.3 * drum) as f32;
            }
            // Room for the largest packet Opus makes, and as many samples as it is told.
            let size = unsafe {
                opusic_sys::opus_encode_float(encoder, samples.as_ptr(), PACKET as i32, bytes.as_mut_ptr(), 4000)
            };
            assert!(size > 0, "packet {packet}: {size}");
            let data = &bytes[..size as usize];
            track.append(&[PacketRef { decode_time: (packet * PACKET) as i64, duration: PACKET as u32, data }]);
        }
        unsafe { opusic_sys::opus_encoder_destroy(encoder) };
        track.seal();
        track
    }

    #[test]
    fn two_minutes_with_everything_on_never_run_dry() {
        const TICK: usize = 480;
        let track = Arc::into_raw(Arc::new(two_minutes()));
        let params = SoundParams { enabled: true, boost_db: 9.0, bass_db: 4.0, deep_bass: 0.5, air: 0.5, ..SoundParams::default() };
        let points: Vec<Point> = (0..16)
            .map(|n| Point {
                id: n + 1,
                // The cuts at the ends, a notch, and bells and shelves between.
                kind: match n {
                    0 => 3,
                    15 => 4,
                    8 => 5,
                    n => n as u32 % 3,
                },
                enabled: true,
                frequency: 30.0 * 1.5f64.powi(n as i32),
                gain_db: if n % 2 == 0 { 3.0 } else { -3.0 },
                q: 0.7,
            })
            .collect();
        let engine = desktop();
        // The output stays stopped: this thread pulls, much faster than a device would.
        engine.set_outlet(device(true));
        unsafe {
            assert!(boom_engine_apply_sound(&Sound { full: true, ..Sound::parametric(params, &points) }));
            assert!(boom_engine_set_separation(1.0, 14.0));
            assert!(boom_engine_load(track, 1, 0.0, true, 1.0));
            boom_track_release(track);
        }
        let mut events = Vec::new();
        while !events.contains(&PipelineEvent::Playing(1)) {
            events.extend(engine.events.drain(Duration::from_secs(10)));
            assert!(!events.is_empty(), "nothing plays");
        }
        events.clear();

        let mut puller = Puller::new(engine);
        let (mut heard, mut peak, mut cost) = (0, 0f32, Duration::ZERO);
        while !events.contains(&PipelineEvent::Ended(1)) {
            let before = engine.counters.sounding.load(Ordering::Relaxed);
            let start = Instant::now();
            for _ in 0..15 {
                puller.pull(TICK, |left, right| {
                    peak = left.iter().chain(right).fold(peak, |most, sample| most.max(sample.abs()))
                });
            }
            cost += start.elapsed();
            heard += engine.counters.sounding.load(Ordering::Relaxed) - before;
            // About twelve times as fast as a device. The decoder has five seconds in hand, so it may be late by 0.4 s here.
            thread::sleep(Duration::from_millis(12));
            events.extend(engine.events.drain(Duration::ZERO));
            assert!(heard < 121 * SAMPLE_RATE as u64, "it never ends: {events:?}");
        }
        assert_eq!(events, [PipelineEvent::Ended(1)], "no wait for more in between");
        let all = 120 * SAMPLE_RATE as u64;
        assert!((all..all + 48_000).contains(&heard), "{heard} frames of {all}");
        assert!(peak > 0.5 && peak <= 1.0, "peak {peak}");
        println!("the whole chain costs {:.2} % of one core", 100.0 * cost.as_secs_f64() / 120.0);
        boom_engine_stop();
        boom_engine_set_separation(0.0, 14.0);
        engine.set_outlet(Outlet::Stopped);
    }
}
