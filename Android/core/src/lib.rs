//! BoomBoom's audio engine for Android, a port of the iPhone app's `BoomAudio`: stream parsing (WebM/Opus,
//! fragmented MP4/AAC), the packet store, decoding to 48 kHz stereo float, the playback pipeline, the sound processor
//! shared with the iPhone app (C, compiled in), AAudio output and the JNI surface (`API.md`).

#[cfg(target_os = "android")]
pub mod aaudio;
#[cfg(any(windows, feature = "c-api"))]
pub mod c_api;
pub mod decode;
pub mod demux;
#[cfg(any(windows, feature = "c-api"))]
pub mod desktop;
pub mod engine;
pub mod ffi;
#[cfg(any(windows, feature = "c-api"))]
pub mod full_sound;
#[cfg(not(windows))]
pub mod jni_api;
pub mod output;
#[cfg(any(windows, feature = "c-api"))]
pub mod own_speakers;
pub mod pipeline;
pub mod track;
#[cfg(windows)]
pub mod wasapi;
