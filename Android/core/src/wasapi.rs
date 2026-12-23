//! Windows sound output: WASAPI in shared mode, woken by the device, 48 kHz stereo float. Windows converts when the
//! device runs at something else. Everything here belongs to the output thread of `desktop.rs`.

use std::sync::Arc;
use std::sync::atomic::{AtomicBool, Ordering};

use windows::Win32::Devices::FunctionDiscovery::{
    PKEY_Device_EnumeratorName, PKEY_Device_FriendlyName, PKEY_DeviceInterface_FriendlyName,
};
use windows::Win32::Foundation::{CloseHandle, HANDLE, PROPERTYKEY, WAIT_OBJECT_0};
use windows::Win32::Media::Audio::{
    AUDCLNT_BUFFERFLAGS_SILENT, AUDCLNT_SHAREMODE_SHARED, AUDCLNT_STREAMFLAGS_AUTOCONVERTPCM,
    AUDCLNT_STREAMFLAGS_EVENTCALLBACK, AUDCLNT_STREAMFLAGS_SRC_DEFAULT_QUALITY, DEVICE_STATE,
    DEVICE_STATE_ACTIVE, DEVICE_STATE_DISABLED, DEVICE_STATE_UNPLUGGED, EDataFlow, ERole, IAudioClient,
    IAudioRenderClient, IDeviceTopology, IMMDevice, IMMDeviceEnumerator, IMMNotificationClient,
    IMMNotificationClient_Impl, IPart, MMDeviceEnumerator, PKEY_AudioEndpoint_FormFactor, WAVEFORMATEX, eConsole,
    eRender,
};
use windows::Win32::Media::KernelStreaming::{IKsJackDescription, KSJACK_DESCRIPTION};
use windows::Win32::System::Com::{
    CLSCTX_ALL, CLSCTX_INPROC_SERVER, COINIT_MULTITHREADED, CoCreateInstance, CoInitializeEx, CoTaskMemFree,
    CoUninitialize, STGM_READ,
};
use windows::Win32::System::Power::{
    POWER_PLATFORM_ROLE_V2, PlatformRoleMobile, PlatformRoleSlate, PowerDeterminePlatformRoleEx,
};
use windows::Win32::System::Threading::{
    AvRevertMmThreadCharacteristics, AvSetMmThreadCharacteristicsW, CreateEventW, WaitForSingleObject,
};
use windows::core::{Interface, PCWSTR, Result, implement, w};

use crate::desktop::{self, Device, Puller};
use crate::own_speakers::{self, Endpoint, Jack};
use crate::pipeline::SAMPLE_RATE;

const CHANNELS: u16 = 2;
const WAVE_FORMAT_IEEE_FLOAT: u16 = 3;
/// Sixty milliseconds, in the 100 ns units WASAPI counts in: music has no need to be quick, only never to stutter.
const BUFFER_TIME: i64 = 600_000;
/// The device asks every ten milliseconds or so. This many waits of 100 ms without a word, and it is gone.
const QUIET_WAITS: u32 = 20;

/// COM for this thread, given back when dropped.
struct Com;

impl Com {
    fn enter() -> Result<Com> {
        unsafe { CoInitializeEx(None, COINIT_MULTITHREADED).ok()? };
        Ok(Com)
    }
}

impl Drop for Com {
    fn drop(&mut self) {
        unsafe { CoUninitialize() }
    }
}

/// Windows' scheduling class for music players; without it a busy machine makes the sound stutter.
struct AudioPriority(HANDLE);

impl AudioPriority {
    fn enter() -> Option<AudioPriority> {
        let mut task = 0;
        unsafe { AvSetMmThreadCharacteristicsW(w!("Pro Audio"), &mut task) }
            .or_else(|_| unsafe { AvSetMmThreadCharacteristicsW(w!("Audio"), &mut task) })
            .ok()
            .map(AudioPriority)
    }
}

impl Drop for AudioPriority {
    fn drop(&mut self) {
        let _ = unsafe { AvRevertMmThreadCharacteristics(self.0) };
    }
}

struct Event(HANDLE);

impl Drop for Event {
    fn drop(&mut self) {
        let _ = unsafe { CloseHandle(self.0) };
    }
}

/// Hears from Windows, on a thread of Windows' own, that another device became the default.
#[implement(IMMNotificationClient)]
struct Watcher {
    changed: Arc<AtomicBool>,
}

impl IMMNotificationClient_Impl for Watcher_Impl {
    fn OnDeviceStateChanged(&self, _: &PCWSTR, _: DEVICE_STATE) -> Result<()> {
        Ok(())
    }
    fn OnDeviceAdded(&self, _: &PCWSTR) -> Result<()> {
        Ok(())
    }
    fn OnDeviceRemoved(&self, _: &PCWSTR) -> Result<()> {
        Ok(())
    }
    fn OnDefaultDeviceChanged(&self, flow: EDataFlow, role: ERole, _: &PCWSTR) -> Result<()> {
        if flow == eRender && role == eConsole {
            self.changed.store(true, Ordering::Release);
        }
        Ok(())
    }
    fn OnPropertyValueChanged(&self, _: &PCWSTR, _: &PROPERTYKEY) -> Result<()> {
        Ok(())
    }
}

/// The way to the default device. Fields drop in order, so COM leaves last.
pub struct DefaultDevice {
    enumerator: IMMDeviceEnumerator,
    watcher: IMMNotificationClient,
    changed: Arc<AtomicBool>,
    _priority: Option<AudioPriority>,
    _com: Com,
}

impl DefaultDevice {
    pub fn new() -> Result<DefaultDevice> {
        let com = Com::enter()?;
        let enumerator: IMMDeviceEnumerator = unsafe { CoCreateInstance(&MMDeviceEnumerator, None, CLSCTX_ALL)? };
        let changed = Arc::new(AtomicBool::new(false));
        let watcher: IMMNotificationClient = Watcher { changed: changed.clone() }.into();
        unsafe { enumerator.RegisterEndpointNotificationCallback(&watcher)? };
        Ok(DefaultDevice { enumerator, watcher, changed, _priority: AudioPriority::enter(), _com: com })
    }

    /// An error when there is no device, or when it refuses.
    fn stream(&self) -> Result<Stream> {
        // Before the question, so that a change during it is not lost.
        self.changed.store(false, Ordering::Release);
        unsafe {
            let device = self.enumerator.GetDefaultAudioEndpoint(eRender, eConsole)?;
            let client: IAudioClient = device.Activate(CLSCTX_ALL, None)?;
            let mix = client.GetMixFormat()?;
            let (native_rate, native_channels) = ((*mix).nSamplesPerSec, (*mix).nChannels);
            CoTaskMemFree(Some(mix as *const _));

            let rate = SAMPLE_RATE as u32;
            let resampled = native_rate != rate;
            let mut flags = AUDCLNT_STREAMFLAGS_EVENTCALLBACK;
            if resampled || native_channels != CHANNELS {
                flags |= AUDCLNT_STREAMFLAGS_AUTOCONVERTPCM | AUDCLNT_STREAMFLAGS_SRC_DEFAULT_QUALITY;
            }
            let frame_bytes = CHANNELS * size_of::<f32>() as u16;
            let format = WAVEFORMATEX {
                wFormatTag: WAVE_FORMAT_IEEE_FLOAT,
                nChannels: CHANNELS,
                nSamplesPerSec: rate,
                nAvgBytesPerSec: rate * frame_bytes as u32,
                nBlockAlign: frame_bytes,
                wBitsPerSample: 32,
                cbSize: 0,
            };
            client.Initialize(AUDCLNT_SHAREMODE_SHARED, flags, BUFFER_TIME, 0, &format, None)?;
            let wake = Event(CreateEventW(None, false, false, None)?);
            client.SetEventHandle(wake.0)?;
            let frames = client.GetBufferSize()?;
            let render = client.GetService()?;
            Ok(Stream {
                client,
                render,
                wake,
                device: Device {
                    name: text(&device, &PKEY_Device_FriendlyName).unwrap_or_default(),
                    native_rate,
                    native_channels: native_channels.into(),
                    resampled,
                    buffer_frames: frames,
                    own_speakers: self.describe(&device).is_ok_and(|endpoint| own_speakers::are_own_speakers(&endpoint)),
                },
            })
        }
    }

    /// What `own_speakers.rs` decides on. An error when Windows leaves one of the answers out.
    fn describe(&self, device: &IMMDevice) -> Result<Endpoint> {
        let role = unsafe { PowerDeterminePlatformRoleEx(POWER_PLATFORM_ROLE_V2) };
        Ok(Endpoint {
            is_laptop: role == PlatformRoleMobile || role == PlatformRoleSlate,
            form_factor: Some(form_factor(device)?),
            bus: text(device, &PKEY_Device_EnumeratorName)?,
            jacks: jacks(device)?,
            has_headphones_apart: self.has_headphones_apart(&text(device, &PKEY_DeviceInterface_FriendlyName)?)?,
        })
    }

    /// Whether this adapter also has headphones, plugged in or not. One that is no longer there does not count.
    fn has_headphones_apart(&self, adapter: &str) -> Result<bool> {
        let here = DEVICE_STATE(DEVICE_STATE_ACTIVE.0 | DEVICE_STATE_DISABLED.0 | DEVICE_STATE_UNPLUGGED.0);
        let all = unsafe { self.enumerator.EnumAudioEndpoints(eRender, here)? };
        for index in 0..unsafe { all.GetCount()? } {
            let other = unsafe { all.Item(index)? };
            let is_headphones = form_factor(&other)
                .is_ok_and(|form| [own_speakers::FORM_HEADPHONES, own_speakers::FORM_HEADSET].contains(&form));
            if is_headphones && !adapter.is_empty() && text(&other, &PKEY_DeviceInterface_FriendlyName).is_ok_and(|name| name == adapter) {
                return Ok(true);
            }
        }
        Ok(false)
    }
}

impl desktop::Devices for DefaultDevice {
    fn open(&self) -> Option<Box<dyn desktop::Stream>> {
        self.stream().ok().map(|stream| Box::new(stream) as _)
    }

    fn changed(&self) -> bool {
        self.changed.load(Ordering::Acquire)
    }
}

impl Drop for DefaultDevice {
    fn drop(&mut self) {
        let _ = unsafe { self.enumerator.UnregisterEndpointNotificationCallback(&self.watcher) };
    }
}

fn text(device: &IMMDevice, key: &PROPERTYKEY) -> Result<String> {
    Ok(unsafe { device.OpenPropertyStore(STGM_READ)?.GetValue(key)? }.to_string())
}

fn form_factor(device: &IMMDevice) -> Result<u32> {
    u32::try_from(&unsafe { device.OpenPropertyStore(STGM_READ)?.GetValue(&PKEY_AudioEndpoint_FormFactor)? })
}

/// The pins of the adapter behind the endpoint, by way of the one connector every endpoint has.
fn jacks(device: &IMMDevice) -> Result<Vec<Jack>> {
    unsafe {
        let topology: IDeviceTopology = device.Activate(CLSCTX_ALL, None)?;
        let pin: IPart = topology.GetConnector(0)?.GetConnectedTo()?.cast()?;
        let mut found = std::ptr::null_mut();
        pin.Activate(CLSCTX_INPROC_SERVER.0, &IKsJackDescription::IID, Some(&mut found))?;
        // Activate gave one count of the interface asked for.
        let descriptions = IKsJackDescription::from_raw(found);
        (0..descriptions.GetJackCount()?)
            .map(|index| {
                let mut jack = KSJACK_DESCRIPTION::default();
                descriptions.GetJackDescription(index, &mut jack)?;
                Ok(Jack {
                    connection: jack.ConnectionType.0,
                    general_location: jack.GenLocation.0,
                    port: jack.PortConnection.0,
                    is_connected: jack.IsConnected.as_bool(),
                })
            })
            .collect()
    }
}

struct Stream {
    client: IAudioClient,
    render: IAudioRenderClient,
    wake: Event,
    device: Device,
}

impl desktop::Stream for Stream {
    fn device(&self) -> Device {
        self.device.clone()
    }

    fn play(&self, puller: &mut Puller, stop: &dyn Fn() -> bool) {
        let _ = self.play_until(puller, stop);
        let _ = unsafe { self.client.Stop() };
    }
}

impl Stream {
    fn play_until(&self, puller: &mut Puller, stop: &dyn Fn() -> bool) -> Result<()> {
        self.fill(puller, self.device.buffer_frames)?;
        unsafe { self.client.Start()? };
        let mut quiet = 0;
        while !stop() && quiet < QUIET_WAITS {
            if unsafe { WaitForSingleObject(self.wake.0, 100) } != WAIT_OBJECT_0 {
                quiet += 1;
                continue;
            }
            quiet = 0;
            let waiting = unsafe { self.client.GetCurrentPadding()? };
            if waiting == 0 {
                puller.underran();
            }
            self.fill(puller, self.device.buffer_frames.saturating_sub(waiting))?;
        }
        Ok(())
    }

    fn fill(&self, puller: &mut Puller, frames: u32) -> Result<()> {
        if frames == 0 {
            return Ok(());
        }
        let buffer = unsafe { self.render.GetBuffer(frames)? } as *mut f32;
        // Windows promises `frames` whole frames at `buffer` until ReleaseBuffer.
        let buffer = unsafe { std::slice::from_raw_parts_mut(buffer, frames as usize * CHANNELS as usize) };
        let mut places = buffer.chunks_exact_mut(CHANNELS as usize);
        let silent = puller.pull(frames as usize, |left, right| {
            // `places` comes last: a zip takes from its first side before it sees that the other has ended.
            for ((l, r), place) in left.iter().zip(right).zip(places.by_ref()) {
                place[0] = *l;
                place[1] = *r;
            }
        });
        let flags = if silent { AUDCLNT_BUFFERFLAGS_SILENT.0 as u32 } else { 0 };
        unsafe { self.render.ReleaseBuffer(frames, flags) }
    }
}
