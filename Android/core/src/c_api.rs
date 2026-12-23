//! The C interface the Windows app drives (`Windows/CONTRACT.md`, `Windows/BoomBoom/Engine/NativeEngine.cs`).
//!
//! Handles are pointers, 0 for none. A track handle is one count of an `Arc`: the engine holds its own while it
//! plays, so a handle may be released at any time. Answers go into memory the caller gives, strings are UTF-8 with a
//! length. A wrong argument answers as documented and changes nothing, and no panic crosses the border. Every
//! function may be called from any thread.
//!
//! # Safety
//! What no function can check for itself: a handle that is not 0 came from here and is not released yet, and a
//! pointer reaches as much memory as its length says.
#![allow(clippy::missing_safety_doc)]

use std::panic::{AssertUnwindSafe, catch_unwind};
use std::path::Path;
use std::sync::atomic::Ordering;
use std::sync::{Arc, Mutex, PoisonError};
use std::time::Duration;

use crate::demux::{AudioDemuxer, Codec, DemuxError, DemuxEventRef};
use crate::desktop::{Outlet, desktop};
use crate::ffi::{self, Levels, Point, Sound};
use crate::pipeline::{FailReason, PipelineEvent, PipelineItem, SAMPLE_RATE};
use crate::track::TrackBuffer;

/// Goes up with every change to a function or a struct here; the app refuses a library with another number.
pub const ABI_VERSION: u32 = 2;
/// `boom_engine_poll_events` wants room for this many, the most the engine keeps, so that none is lost.
pub const MOST_EVENTS: usize = 512;
const NAME_BYTES: usize = 256;

pub const FEED_CORRUPT: i32 = -1;
pub const FEED_MISSING_HEADER: i32 = -2;
pub const FEED_UNSUPPORTED: i32 = -3;
pub const FEED_BAD_ARGUMENT: i32 = -4;

#[repr(C)]
#[derive(Clone, Copy, Debug)]
pub struct CTrackInfo {
    pub sample_rate: f64,
    /// Not a number when unknown.
    pub duration: f64,
    pub lead_in: i64,
    /// 0 AAC, 1 Opus.
    pub codec: i32,
    pub timescale: i32,
    pub channels: i32,
    /// 0 when the stream states none.
    pub stated_packet_duration: i32,
    pub packet_duration: i32,
    /// -1 when unknown.
    pub expected_packet_count: i32,
}

#[repr(C)]
#[derive(Clone, Copy, Debug)]
pub struct COutputInfo {
    pub underruns: i64,
    pub frames: i64,
    pub sounding_frames: i64,
    pub reopens: i64,
    pub sample_rate: i32,
    pub native_rate: i32,
    pub channels: i32,
    pub buffer_frames: i32,
    pub running: i32,
    pub has_device: i32,
    pub resampled: i32,
    /// The device is certainly the computer's own loudspeakers.
    pub own_speakers: i32,
    pub name_length: i32,
    pub name: [u8; NAME_BYTES],
}

#[repr(C)]
#[derive(Clone, Copy, Debug, Default, PartialEq)]
pub struct CEvent {
    pub item: i64,
    /// 1 playing, 2 advanced, 3 waiting, 4 ended, 5 failed: unsupported, 6 failed: undecodable.
    pub kind: i32,
    pub reserved: i32,
}

fn guard<T>(otherwise: T, work: impl FnOnce() -> T) -> T {
    catch_unwind(AssertUnwindSafe(work)).unwrap_or(otherwise)
}

unsafe fn slice<'a, T>(start: *const T, length: i32) -> Option<&'a [T]> {
    match usize::try_from(length).ok()? {
        0 => Some(&[]),
        _ if start.is_null() => None,
        length => Some(unsafe { std::slice::from_raw_parts(start, length) }),
    }
}

unsafe fn slice_mut<'a, T>(start: *mut T, length: i32) -> Option<&'a mut [T]> {
    match usize::try_from(length).ok()? {
        0 => Some(&mut []),
        _ if start.is_null() => None,
        length => Some(unsafe { std::slice::from_raw_parts_mut(start, length) }),
    }
}

unsafe fn text<'a>(start: *const u8, length: i32) -> Option<&'a str> {
    std::str::from_utf8(unsafe { slice(start, length) }?).ok().filter(|t| !t.is_empty())
}

fn int(value: usize) -> i32 {
    i32::try_from(value).unwrap_or(i32::MAX)
}

fn seconds(value: f64) -> f64 {
    if value.is_finite() { value.max(0.0) } else { 0.0 }
}

fn gain(value: f32) -> f32 {
    if value.is_finite() { value.max(0.0) } else { 1.0 }
}

/// With the value behind a handle, or `otherwise` for the null handle.
unsafe fn with<H, T>(handle: *const H, otherwise: T, work: impl FnOnce(&H) -> T) -> T {
    match unsafe { handle.as_ref() } {
        Some(value) => guard(otherwise, || work(value)),
        None => otherwise,
    }
}

// The library itself

#[unsafe(no_mangle)]
pub extern "C" fn boom_abi_version() -> u32 {
    ABI_VERSION
}

/// Bytes of a struct as this library lays it out: 0 track info, 1 output info, 2 event, 3 sound, 4 point, 5 levels.
#[unsafe(no_mangle)]
pub extern "C" fn boom_sizeof(kind: i32) -> i32 {
    int(match kind {
        0 => size_of::<CTrackInfo>(),
        1 => size_of::<COutputInfo>(),
        2 => size_of::<CEvent>(),
        3 => size_of::<Sound>(),
        4 => size_of::<Point>(),
        5 => size_of::<Levels>(),
        _ => 0,
    })
}

// Tracks

#[unsafe(no_mangle)]
pub extern "C" fn boom_track_create() -> *const TrackBuffer {
    guard(std::ptr::null(), || Arc::into_raw(Arc::new(TrackBuffer::new())))
}

/// 0 when there is no such file or it is not a whole track.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn boom_track_load(path: *const u8, path_length: i32) -> *const TrackBuffer {
    guard(std::ptr::null(), || {
        unsafe { text(path, path_length) }
            .and_then(|path| TrackBuffer::read_from(Path::new(path)))
            .map_or(std::ptr::null(), |track| Arc::into_raw(Arc::new(track)))
    })
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn boom_track_release(track: *const TrackBuffer) {
    if !track.is_null() {
        guard((), || drop(unsafe { Arc::from_raw(track) }));
    }
}

/// False while the stream's header has not arrived; `info` is untouched then.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn boom_track_info(track: *const TrackBuffer, info: *mut CTrackInfo) -> bool {
    unsafe {
        with(track, false, |track| {
            let (Some(out), Some(held)) = (info.as_mut(), track.info()) else { return false };
            *out = CTrackInfo {
                sample_rate: held.sample_rate,
                duration: track.duration().unwrap_or(f64::NAN),
                lead_in: held.lead_in,
                codec: match held.codec {
                    Codec::Aac => 0,
                    Codec::Opus => 1,
                },
                timescale: held.timescale as i32,
                channels: held.channels as i32,
                stated_packet_duration: held.default_packet_duration.unwrap_or(0) as i32,
                packet_duration: track.packet_duration() as i32,
                expected_packet_count: track.expected_packet_count().map_or(-1, int),
            };
            true
        })
    }
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn boom_track_held_packets(track: *const TrackBuffer) -> i32 {
    unsafe { with(track, 0, |track| int(track.held_packet_count())) }
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn boom_track_held_bytes(track: *const TrackBuffer) -> i64 {
    unsafe { with(track, 0, |track| track.held_bytes() as i64) }
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn boom_track_is_complete(track: *const TrackBuffer) -> bool {
    unsafe { with(track, false, TrackBuffer::is_complete) }
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn boom_track_covered_fraction(track: *const TrackBuffer) -> f64 {
    unsafe { with(track, 0.0, TrackBuffer::covered_fraction) }
}

/// The first packet missing at or after `index`, -1 when none is.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn boom_track_first_gap(track: *const TrackBuffer, index: i32) -> i32 {
    unsafe { with(track, -1, |track| track.first_gap(index.max(0) as usize).map_or(-1, int)) }
}

/// The time of the first packet missing at or after `at` seconds, -1 when none is.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn boom_track_first_gap_at(track: *const TrackBuffer, at: f64) -> f64 {
    unsafe {
        with(track, -1.0, |track| {
            track.first_gap(track.packet_index_at(seconds(at))).map_or(-1.0, |gap| track.time_of_packet(gap))
        })
    }
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn boom_track_contiguous_end(track: *const TrackBuffer, index: i32) -> i32 {
    unsafe { with(track, 0, |track| int(track.contiguous_end(index.max(0) as usize))) }
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn boom_track_has_reached_end(track: *const TrackBuffer, index: i32) -> bool {
    unsafe { with(track, false, |track| track.has_reached_end(index.max(0) as usize)) }
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn boom_track_packet_index_at(track: *const TrackBuffer, at: f64) -> i32 {
    unsafe { with(track, 0, |track| int(track.packet_index_at(seconds(at)))) }
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn boom_track_time_of_packet(track: *const TrackBuffer, index: i32) -> f64 {
    unsafe { with(track, 0.0, |track| track.time_of_packet(index.max(0) as usize)) }
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn boom_track_seal(track: *const TrackBuffer) {
    unsafe { with(track, (), TrackBuffer::seal) }
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn boom_track_set_duration(track: *const TrackBuffer, duration: f64) {
    if duration.is_finite() && duration > 0.0 {
        unsafe { with(track, (), |track| track.set_duration(duration)) }
    }
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn boom_track_write(track: *const TrackBuffer, path: *const u8, path_length: i32) -> bool {
    unsafe { with(track, false, |track| text(path, path_length).is_some_and(|path| track.write_to(Path::new(path)))) }
}

// Demuxers

pub struct CDemuxer(Mutex<AudioDemuxer>);

/// 0 for a kind of stream this library does not read.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn boom_demuxer_create(mime_type: *const u8, length: i32) -> *mut CDemuxer {
    guard(std::ptr::null_mut(), || {
        unsafe { text(mime_type, length) }
            .and_then(AudioDemuxer::for_mime_type)
            .map_or(std::ptr::null_mut(), |demuxer| Box::into_raw(Box::new(CDemuxer(Mutex::new(demuxer)))))
    })
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn boom_demuxer_release(demuxer: *mut CDemuxer) {
    if !demuxer.is_null() {
        guard((), || drop(unsafe { Box::from_raw(demuxer) }));
    }
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn boom_demuxer_reset(demuxer: *const CDemuxer) {
    unsafe { with(demuxer, (), |demuxer| demuxer.0.lock().unwrap_or_else(PoisonError::into_inner).reset()) }
}

/// The next bytes of the stream into `track`. The number of packets that were new, or one of the `FEED_` codes;
/// what was read before a mistake in the stream is kept.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn boom_demuxer_feed(
    demuxer: *const CDemuxer,
    track: *const TrackBuffer,
    bytes: *const u8,
    length: i32,
) -> i32 {
    unsafe {
        with(demuxer, FEED_BAD_ARGUMENT, |demuxer| {
            let (Some(track), Some(bytes)) = (track.as_ref(), slice(bytes, length)) else { return FEED_BAD_ARGUMENT };
            let mut added = 0;
            let fed = demuxer.0.lock().unwrap_or_else(PoisonError::into_inner).feed_into(bytes, |event| match event {
                DemuxEventRef::Track(info) => track.set_track(info, None),
                DemuxEventRef::Packets(packets) => added += track.append(packets),
            });
            match fed {
                Ok(()) => int(added),
                Err(DemuxError::Corrupt(_)) => FEED_CORRUPT,
                Err(DemuxError::MissingHeader) => FEED_MISSING_HEADER,
                Err(DemuxError::Unsupported(_)) => FEED_UNSUPPORTED,
            }
        })
    }
}

// The engine, one per process

#[unsafe(no_mangle)]
pub extern "C" fn boom_engine_start_output() -> bool {
    guard(false, || desktop().start())
}

/// Returns once the device is let go.
#[unsafe(no_mangle)]
pub extern "C" fn boom_engine_stop_output() {
    guard((), || desktop().stop())
}

unsafe fn item(track: *const TrackBuffer, id: i64, item_gain: f32) -> Option<PipelineItem> {
    if track.is_null() {
        return None;
    }
    // The caller keeps its count; the engine gets one of its own.
    let buffer = unsafe {
        Arc::increment_strong_count(track);
        Arc::from_raw(track)
    };
    Some(PipelineItem { id: id as u64, buffer, gain: gain(item_gain) })
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn boom_engine_load(
    track: *const TrackBuffer,
    id: i64,
    at: f64,
    autoplay: bool,
    item_gain: f32,
) -> bool {
    guard(false, || match unsafe { item(track, id, item_gain) } {
        Some(item) => {
            desktop().pipeline.load(item, seconds(at), autoplay);
            true
        }
        None => false,
    })
}

/// The null handle takes the next song away.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn boom_engine_set_next(track: *const TrackBuffer, id: i64, item_gain: f32) {
    guard((), || desktop().pipeline.set_next(unsafe { item(track, id, item_gain) }))
}

#[unsafe(no_mangle)]
pub extern "C" fn boom_engine_play() {
    guard((), || desktop().pipeline.play())
}

#[unsafe(no_mangle)]
pub extern "C" fn boom_engine_pause() {
    guard((), || desktop().pipeline.pause())
}

#[unsafe(no_mangle)]
pub extern "C" fn boom_engine_seek(to: f64) {
    guard((), || desktop().pipeline.seek(seconds(to)))
}

#[unsafe(no_mangle)]
pub extern "C" fn boom_engine_stop() {
    guard((), || desktop().pipeline.stop())
}

#[unsafe(no_mangle)]
pub extern "C" fn boom_engine_set_item_gain(id: i64, item_gain: f32) {
    guard((), || desktop().pipeline.set_item_gain(id as u64, gain(item_gain)))
}

#[unsafe(no_mangle)]
pub extern "C" fn boom_engine_set_level(level: f32) {
    guard((), || desktop().pipeline.set_gain(gain(level)))
}

#[unsafe(no_mangle)]
pub extern "C" fn boom_engine_position() -> f64 {
    guard(0.0, || desktop().pipeline.position())
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn boom_engine_output_info(info: *mut COutputInfo) -> bool {
    let Some(out) = (unsafe { info.as_mut() }) else { return false };
    guard(false, || {
        let engine = desktop();
        let outlet = engine.outlet();
        let running = outlet != Outlet::Stopped;
        let (has_device, device) = match outlet {
            Outlet::Device(device) => (true, device),
            Outlet::Stopped | Outlet::Silent => Default::default(),
        };
        let mut name = [0; NAME_BYTES];
        let mut length = device.name.len().min(NAME_BYTES);
        while !device.name.is_char_boundary(length) {
            length -= 1;
        }
        name[..length].copy_from_slice(&device.name.as_bytes()[..length]);
        let count = |counter: &std::sync::atomic::AtomicU64| counter.load(Ordering::Relaxed) as i64;
        *out = COutputInfo {
            underruns: count(&engine.counters.underruns),
            frames: count(&engine.counters.frames),
            sounding_frames: count(&engine.counters.sounding),
            reopens: count(&engine.counters.reopens),
            sample_rate: SAMPLE_RATE as i32,
            native_rate: device.native_rate as i32,
            channels: device.native_channels as i32,
            buffer_frames: device.buffer_frames as i32,
            running: running.into(),
            has_device: has_device.into(),
            resampled: device.resampled.into(),
            own_speakers: device.own_speakers.into(),
            name_length: length as i32,
            name,
        };
        true
    })
}

/// Waits up to `timeout_ms` for the first event, then answers how many were written. -1 when there is no room for
/// `MOST_EVENTS`; nothing is taken from the queue then.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn boom_engine_poll_events(timeout_ms: i32, events: *mut CEvent, capacity: i32) -> i32 {
    guard(-1, || {
        let Some(out) = (unsafe { slice_mut(events, capacity) }).filter(|out| out.len() >= MOST_EVENTS) else {
            return -1;
        };
        let drained = desktop().events.drain(Duration::from_millis(timeout_ms.max(0) as u64));
        for (place, event) in out.iter_mut().zip(&drained) {
            let (kind, item) = match *event {
                PipelineEvent::Playing(id) => (1, id),
                PipelineEvent::Advanced(id) => (2, id),
                PipelineEvent::Waiting(id) => (3, id),
                PipelineEvent::Ended(id) => (4, id),
                PipelineEvent::Failed(id, FailReason::Unsupported) => (5, id),
                PipelineEvent::Failed(id, FailReason::Undecodable) => (6, id),
            };
            *place = CEvent { item: item as i64, kind, reserved: 0 };
        }
        int(drained.len())
    })
}

// Sound

#[unsafe(no_mangle)]
pub unsafe extern "C" fn boom_engine_apply_sound(sound: *const Sound) -> bool {
    unsafe {
        with(sound, false, |sound| {
            desktop().dsp.set_sound(sound);
            true
        })
    }
}

/// Keeps left and right apart, 0 (off) ... 1, for loudspeakers this many degrees to each side of the listener (8 to 30).
/// Heard only while the sound goes to the computer's own loudspeakers, whatever is asked for here. What is no number
/// changes nothing.
#[unsafe(no_mangle)]
pub extern "C" fn boom_engine_set_separation(amount: f32, degrees: f32) -> bool {
    guard(false, || {
        let fits = amount.is_finite() && degrees.is_finite();
        if fits {
            desktop().set_separation(amount, degrees);
        }
        fits
    })
}

/// The loudest since the last call.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn boom_engine_take_levels(levels: *mut Levels) -> bool {
    let Some(out) = (unsafe { levels.as_mut() }) else { return false };
    guard(false, || {
        *out = desktop().dsp.take_levels();
        true
    })
}

/// False until enough has been heard to say.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn boom_engine_loudness(before: *mut f32, after: *mut f32) -> bool {
    let (Some(before), Some(after)) = (unsafe { before.as_mut() }, unsafe { after.as_mut() }) else { return false };
    guard(false, || match desktop().dsp.loudness() {
        Some(heard) => {
            (*before, *after) = (heard.before, heard.after);
            true
        }
        None => false,
    })
}

/// Decibels in `bands` equal steps of pitch from 20 Hz to 20 kHz.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn boom_engine_spectrum(decibels: *mut f32, bands: i32) -> bool {
    guard(false, || match unsafe { slice_mut(decibels, bands) } {
        Some(out) if !out.is_empty() => {
            out.copy_from_slice(&desktop().dsp.spectrum(out.len(), 20.0, 20_000.0));
            true
        }
        _ => false,
    })
}

/// The curve of `sound` at `count` frequencies.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn boom_curve_response(
    sound: *const Sound,
    frequencies: *const f64,
    decibels: *mut f64,
    count: i32,
) -> bool {
    unsafe {
        with(sound, false, |sound| match (slice(frequencies, count), slice_mut(decibels, count)) {
            (Some(frequencies), Some(decibels)) => {
                decibels.copy_from_slice(&ffi::response(sound, SAMPLE_RATE, frequencies));
                true
            }
            _ => false,
        })
    }
}

/// The highest point of the curve, in decibels.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn boom_curve_peak(sound: *const Sound) -> f64 {
    unsafe { with(sound, 0.0, |sound| ffi::peak_response(sound, SAMPLE_RATE)) }
}
