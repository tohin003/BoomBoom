//! Makes ../tone.webm: 20 seconds of our own, slow broken chords from sine waves, in stereo. Written the way the service sends its
//! songs (Opus at 48 kHz, 20 ms packets, WebM clusters), then read back with the engine's own demuxer and decoder.
//!
//!   cd Windows/tools/make-tone && cargo run --release --locked

use std::f64::consts::TAU;
use std::ffi::c_int;

use boomcore::decode::{PacketDecoder, Pcm};
use boomcore::demux::{AudioDemuxer, Codec, DemuxEvent};
use opusic_sys as opus;

const RATE: usize = 48_000;
const SECONDS: usize = 20;
const FRAME: usize = 960;
const BIT_RATE: c_int = 128_000;
const LARGEST: usize = 400_000;

fn main() {
    let (packets, lead_in) = encode(&music());
    let file = webm(&packets, lead_in);
    check(&file);
    assert!(file.len() < LARGEST, "{} bytes are too many", file.len());
    let path = concat!(env!("CARGO_MANIFEST_DIR"), "/../tone.webm");
    std::fs::write(path, &file).expect("tone.webm could not be written");
    println!("tone.webm: {} bytes, {} packets", file.len(), packets.len());
}

/// Four chords of five seconds, a note every quarter of a second, each one a little further to the other side.
fn music() -> Vec<f32> {
    const CHORDS: [[f64; 4]; 4] = [
        [220.00, 261.63, 329.63, 440.00],
        [174.61, 220.00, 261.63, 349.23],
        [130.81, 196.00, 261.63, 329.63],
        [196.00, 246.94, 293.66, 392.00],
    ];
    const NOTES: usize = SECONDS * 4;
    let mut samples = vec![0f64; RATE * SECONDS * 2];
    for note in 0..NOTES {
        let pitch = CHORDS[note / 20][[0, 1, 2, 3, 2, 1][note % 6]];
        let side = 0.5 + 0.4 * (TAU * note as f64 / 16.0).sin();
        let start = note * RATE / 4;
        for (at, frame) in samples[start * 2..].chunks_exact_mut(2).take(RATE * 3 / 2).enumerate() {
            let time = at as f64 / RATE as f64;
            let shape = (time / 0.01).min(1.0) * (-3.0 * time).exp() * 0.16;
            let wave = (TAU * pitch * time).sin() + 0.35 * (TAU * 2.0 * pitch * time).sin() + 0.12 * (TAU * 3.0 * pitch * time).sin();
            frame[0] += shape * wave * (1.0 - side).sqrt();
            frame[1] += shape * wave * side.sqrt();
        }
    }
    let end = samples.len() / 2;
    let fade = RATE;
    samples.iter().enumerate().map(|(i, sample)| (sample * ((end - i / 2) as f64 / fade as f64).min(1.0)) as f32).collect()
}

/// The packets, and how many samples of start-up the decoder must drop.
fn encode(samples: &[f32]) -> (Vec<Vec<u8>>, u16) {
    unsafe {
        let mut error = 0;
        let encoder = opus::opus_encoder_create(RATE as i32, 2, opus::OPUS_APPLICATION_AUDIO, &mut error);
        assert!(error == 0 && !encoder.is_null());
        let mut lead_in: c_int = 0;
        assert_eq!(opus::opus_encoder_ctl(encoder, opus::OPUS_SET_BITRATE_REQUEST, BIT_RATE), 0);
        assert_eq!(opus::opus_encoder_ctl(encoder, opus::OPUS_GET_LOOKAHEAD_REQUEST, &mut lead_in as *mut c_int), 0);
        let mut padded = samples.to_vec();
        padded.resize((samples.len() / 2 + lead_in as usize).next_multiple_of(FRAME) * 2, 0.0);
        let packets = padded
            .chunks_exact(FRAME * 2)
            .map(|frame| {
                let mut packet = vec![0u8; 4000];
                let size = opus::opus_encode_float(encoder, frame.as_ptr(), FRAME as c_int, packet.as_mut_ptr(), 4000);
                assert!(size > 0, "opus answered {size}");
                packet.truncate(size as usize);
                packet
            })
            .collect();
        opus::opus_encoder_destroy(encoder);
        (packets, lead_in as u16)
    }
}

fn element(id: &[u8], content: &[u8]) -> Vec<u8> {
    let size = (content.len() as u64 | 1 << 56).to_be_bytes();
    [id, &size, content].concat()
}

fn number(id: &[u8], value: u64) -> Vec<u8> {
    element(id, &value.to_be_bytes())
}

fn webm(packets: &[Vec<u8>], lead_in: u16) -> Vec<u8> {
    let mut head = b"OpusHead\x01\x02".to_vec();
    head.extend(lead_in.to_le_bytes());
    head.extend((RATE as u32).to_le_bytes());
    head.extend([0, 0, 0]);
    let header = [
        number(&[0x42, 0x86], 1),
        number(&[0x42, 0xF7], 1),
        number(&[0x42, 0xF2], 4),
        number(&[0x42, 0xF3], 8),
        element(&[0x42, 0x82], b"webm"),
        number(&[0x42, 0x87], 4),
        number(&[0x42, 0x85], 2),
    ]
    .concat();
    let info = [
        number(&[0x2A, 0xD7, 0xB1], 1_000_000),
        element(&[0x44, 0x89], &(SECONDS as f64 * 1000.0).to_be_bytes()),
        element(&[0x4D, 0x80], b"make-tone"),
        element(&[0x57, 0x41], b"make-tone"),
    ]
    .concat();
    let audio = [element(&[0xB5], &(RATE as f64).to_be_bytes()), number(&[0x9F], 2)].concat();
    let track = [
        number(&[0xD7], 1),
        number(&[0x73, 0xC5], 1),
        number(&[0x83], 2),
        element(&[0x86], b"A_OPUS"),
        element(&[0x63, 0xA2], &head),
        number(&[0x56, 0xAA], u64::from(lead_in) * 1_000_000_000 / RATE as u64),
        number(&[0x56, 0xBB], 80_000_000),
        element(&[0xE1], &audio),
    ]
    .concat();
    let mut segment = [
        element(&[0x15, 0x49, 0xA9, 0x66], &info),
        element(&[0x16, 0x54, 0xAE, 0x6B], &element(&[0xAE], &track)),
    ]
    .concat();
    // Five seconds to a cluster.
    for (index, cluster) in packets.chunks(250).enumerate() {
        let mut content = number(&[0xE7], index as u64 * 5000);
        for (at, packet) in cluster.iter().enumerate() {
            let time = (at as i16 * 20).to_be_bytes();
            content.extend(element(&[0xA3], &[&[0x81, time[0], time[1], 0x80], packet.as_slice()].concat()));
        }
        segment.extend(element(&[0x1F, 0x43, 0xB6, 0x75], &content));
    }
    [element(&[0x1A, 0x45, 0xDF, 0xA3], &header), element(&[0x18, 0x53, 0x80, 0x67], &segment)].concat()
}

/// What the engine makes of the file: 20 seconds, never silent for a second, the two sides different, nothing near full scale.
fn check(file: &[u8]) {
    let mut demuxer = AudioDemuxer::for_mime_type("audio/webm; codecs=\"opus\"").expect("no demuxer");
    let (mut track, mut packets) = (None, Vec::new());
    for event in demuxer.feed(file).expect("the demuxer refuses the file") {
        match event {
            DemuxEvent::Track(info) => track = Some(info),
            DemuxEvent::Packets(more) => packets.extend(more),
        }
    }
    let track = track.expect("no track");
    assert!(track.codec == Codec::Opus && track.channels == 2);
    assert_eq!(track.duration, Some(SECONDS as f64));
    for (index, packet) in packets.iter().enumerate() {
        assert_eq!((packet.decode_time, packet.duration as usize), ((index * FRAME) as i64, FRAME));
    }
    let mut pcm = Pcm::default();
    PacketDecoder::new(&track).expect("no decoder").decode(packets.iter().map(|p| p.data.as_slice()), &mut pcm).expect("not decoded");
    assert!(pcm.len() >= SECONDS * RATE, "only {} samples", pcm.len());
    let loudness = |samples: &[f32]| 10.0 * (samples.iter().map(|s| f64::from(s * s)).sum::<f64>() / samples.len() as f64).log10();
    let quietest = pcm.left.chunks_exact(RATE).chain(pcm.right.chunks_exact(RATE)).take(SECONDS * 2).map(loudness).fold(0.0, f64::min);
    let peak = pcm.left.iter().chain(&pcm.right).fold(0f32, |most, s| most.max(s.abs()));
    let difference: Vec<f32> = pcm.left.iter().zip(&pcm.right).map(|(l, r)| l - r).collect();
    println!(
        "{:.2} s, quietest second {quietest:.1} dBFS, peak {peak:.2}, left minus right {:.1} dBFS",
        pcm.len() as f64 / RATE as f64,
        loudness(&difference)
    );
    assert!(quietest > -45.0 && peak < 0.9 && loudness(&difference) > -45.0);
}
