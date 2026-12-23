//! Streams and kept files no real song makes: refused as what they are, and nothing panics, overflows or takes memory
//! without a bound. A port of the iPhone app's malformed-stream and damaged-file tests. Every stream goes on into the
//! packet store and the decoder, where a bad number that got through would do its harm.

mod common;

use boomcore::decode::PacketDecoder;
use boomcore::demux::{AudioDemuxer, Codec, DemuxError, DemuxEvent, PacketRef, TrackInfo};
use boomcore::track::TrackBuffer;
use common::*;

/// The latest place a packet can have in its stream, in timeline units: 46 years at 192 kHz.
const LATEST_MEDIA_TIME: i64 = 1 << 48;

/// Feeds a stream into a packet store, as the app does, and asks the store everything playback asks.
fn play_through(mut demuxer: AudioDemuxer, data: &[u8]) -> Result<TrackBuffer, DemuxError> {
    let buffer = TrackBuffer::new();
    let mut result = Ok(());
    for piece in data.chunks(4_096) {
        match demuxer.feed(piece) {
            Ok(events) => {
                for event in events {
                    match event {
                        DemuxEvent::Track(info) => buffer.set_track(&info, None),
                        DemuxEvent::Packets(packets) => append(&buffer, &packets),
                    }
                }
            }
            Err(error) => {
                result = Err(error);
                break;
            }
        }
    }
    use_everything(&buffer);
    result.map(|_| buffer)
}

fn use_everything(buffer: &TrackBuffer) {
    buffer.seal();
    for seconds in [0.0, 1.0, 1e300, f64::NAN] {
        let index = buffer.packet_index_at(seconds);
        assert!(buffer.time_of_packet(index).is_finite());
        buffer.packet_data(index, 4);
        buffer.first_gap(index);
    }
    assert!(buffer.covered_fraction().is_finite());
    if let Some(kept) = buffer.serialized() {
        assert!(TrackBuffer::from_serialized(&kept).is_some(), "a kept file that does not load again");
    }
    if let Some(info) = buffer.info() {
        let _ = PacketDecoder::new(&info);
    }
}

fn assert_corrupt(result: Result<TrackBuffer, DemuxError>, what: &str) {
    assert!(matches!(result, Err(DemuxError::Corrupt(_))), "{what}: {:?}", result.err());
}

// WebM

fn element(id: &[u8], body: &[u8]) -> Vec<u8> {
    let mut size = (body.len() as u64).to_be_bytes();
    size[0] = 0x01;
    [id, &size, body].concat()
}

fn unsigned(id: &[u8], value: u64) -> Vec<u8> {
    element(id, &value.to_be_bytes())
}

/// An element whose size is not known yet, as a live stream writes it.
fn open(id: &[u8]) -> Vec<u8> {
    [id, &[0x01, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF]].concat()
}

struct Header {
    timestamp_scale: u64,
    duration: f64,
    codec_delay: u64,
    head_channels: u8,
    channels: Option<u64>,
}

const REAL: Header =
    Header { timestamp_scale: 1_000_000, duration: 12_000.0, codec_delay: 6_500_000, head_channels: 2, channels: None };

fn header(h: Header) -> Vec<u8> {
    let head = [b"OpusHead".as_slice(), &[1, h.head_channels, 0x38, 0x01, 0x80, 0xBB, 0, 0, 0, 0, 0]].concat();
    let info = [unsigned(&[0x2A, 0xD7, 0xB1], h.timestamp_scale), element(&[0x44, 0x89], &h.duration.to_be_bytes())];
    let mut entry = [
        unsigned(&[0xD7], 1),
        unsigned(&[0x83], 2),
        element(&[0x86], b"A_OPUS"),
        element(&[0x63, 0xA2], &head),
        unsigned(&[0x56, 0xAA], h.codec_delay),
    ]
    .concat();
    if let Some(channels) = h.channels {
        entry.extend(element(&[0xE1], &unsigned(&[0x9F], channels)));
    }
    [
        element(&[0x1A, 0x45, 0xDF, 0xA3], &[]),
        open(&[0x18, 0x53, 0x80, 0x67]),
        element(&[0x15, 0x49, 0xA9, 0x66], &info.concat()),
        element(&[0x16, 0x54, 0xAE, 0x6B], &element(&[0xAE], &entry)),
    ]
    .concat()
}

fn cluster(timestamp: u64, blocks: &[i16]) -> Vec<u8> {
    let mut found = [open(&[0x1F, 0x43, 0xB6, 0x75]), unsigned(&[0xE7], timestamp)].concat();
    for block in blocks {
        let time = block.to_be_bytes();
        found.extend(element(&[0xA3], &[0x81, time[0], time[1], 0x80, 0xFC, 0xFF, 0xFE]));
    }
    found
}

#[test]
fn a_webm_stream_built_like_a_real_one_is_taken() {
    let data = [header(REAL), cluster(0, &[0, 20, 40]), cluster(60, &[0, 20])].concat();
    let found = demux(&mut webm(), &[&data]).unwrap();
    assert_eq!((found.track.lead_in, found.track.duration), (312, Some(12.0)));
    let times: Vec<i64> = found.packets.iter().map(|p| p.decode_time).collect();
    assert_eq!(times, [0, 960, 1920, 2880, 3840]);
    assert_eq!(play_through(webm(), &data).unwrap().held_packet_count(), 5);
}

#[test]
fn a_webm_header_with_impossible_numbers_is_refused() {
    let blocks = cluster(0, &[0]);
    for codec_delay in [u64::MAX, 60_000_000_000] {
        let data = [header(Header { codec_delay, ..REAL }), blocks.clone()].concat();
        assert_corrupt(play_through(webm(), &data), &format!("codec delay {codec_delay}"));
    }
    for channels in [1 << 32, 256] {
        let data = [header(Header { head_channels: 0, channels: Some(channels), ..REAL }), blocks.clone()].concat();
        assert_corrupt(play_through(webm(), &data), &format!("{channels} channels"));
    }
}

#[test]
fn a_webm_block_at_an_impossible_time_is_refused() {
    for (timestamp_scale, timestamp, block) in [
        (1_000_000, u64::MAX, 0),
        (1_000_000, i64::MAX as u64 - 10, 32_767),
        (u64::MAX, 1, 0),
        (u64::MAX, 0, -32_768),
        (1 << 40, 1 << 30, 0),
    ] {
        let data = [header(Header { timestamp_scale, ..REAL }), cluster(timestamp, &[block])].concat();
        assert_corrupt(play_through(webm(), &data), &format!("{timestamp_scale} × {timestamp} + {block}"));
    }
}

#[test]
fn a_webm_length_without_end_is_no_length() {
    for duration in [f64::INFINITY, f64::NAN] {
        let data = [header(Header { duration, ..REAL }), cluster(0, &[0])].concat();
        let buffer = play_through(webm(), &data).unwrap();
        // Over, it is as long as what it holds: one packet.
        assert_eq!(buffer.expected_packet_count(), Some(1), "length {duration}");
        assert!(buffer.duration().map_or(true, |seconds| seconds < 0.1), "{:?}", buffer.duration());
    }
}

// MP4: the test song with some of its numbers changed. Offsets are of the box's type in the file.

const TFDT: usize = 844;
const TRUN: usize = 864;
const MDHD: usize = 256;
const MP4A: usize = 417;
const FIRST_MOOF: usize = 784;

fn song() -> Vec<u8> {
    let song = fixture("sine-aac.frag.mp4");
    for (at, kind) in [(TFDT, b"tfdt"), (TRUN, b"trun"), (MDHD, b"mdhd"), (MP4A, b"mp4a"), (FIRST_MOOF, b"moof")] {
        assert_eq!(&song[at..at + 4], kind);
    }
    song
}

fn boxed(kind: &[u8; 4], body: &[u8]) -> Vec<u8> {
    [&(body.len() as u32 + 8).to_be_bytes(), kind.as_slice(), body].concat()
}

/// Puts `more` in at `at`, and makes the boxes around it (the first of each kind) that much longer.
fn insert(data: &mut Vec<u8>, at: usize, more: &[u8], around: &[&[u8; 4]]) {
    for kind in around {
        let start = data.windows(4).position(|w| w == kind.as_slice()).unwrap() - 4;
        let size = u32::from_be_bytes(data[start..start + 4].try_into().unwrap()) + more.len() as u32;
        data[start..start + 4].copy_from_slice(&size.to_be_bytes());
    }
    data.splice(at..at, more.iter().copied());
}

#[test]
fn an_mp4_fragment_at_an_impossible_time_is_refused() {
    for time in [1 << 63, i64::MAX as u64 - 10, u64::MAX, LATEST_MEDIA_TIME as u64 - 500] {
        let mut data = song();
        data[TFDT + 8..TFDT + 16].copy_from_slice(&time.to_be_bytes());
        assert_corrupt(play_through(mp4(), &data), &format!("a fragment at {time}"));
    }
}

#[test]
fn an_mp4_header_with_impossible_numbers_is_refused() {
    let with_lead_in = |lead_in: u64| {
        let mut data = song();
        let edit = [&[1, 0, 0, 0, 0, 0, 0, 1], [0; 8].as_slice(), &lead_in.to_be_bytes(), &[0, 1, 0, 0]].concat();
        let at = data.windows(4).position(|w| w == b"trak").unwrap() + 4;
        insert(&mut data, at, &boxed(b"edts", &boxed(b"elst", &edit)), &[b"moov", b"trak"]);
        data
    };
    let taken = demux(&mut mp4(), &[&with_lead_in(2_112)]).unwrap();
    assert_eq!(taken.track.lead_in, 2_112);
    assert_corrupt(play_through(mp4(), &with_lead_in(44_100 * 60)), "a lead-in of a minute");
    assert_corrupt(play_through(mp4(), &with_lead_in(i64::MAX as u64)), "a lead-in without end");

    let with_channels = |channels: u16| {
        let mut data = song();
        data[MP4A + 20..MP4A + 22].copy_from_slice(&channels.to_be_bytes());
        // The AAC setup says "as stated elsewhere".
        let setup = data.windows(3).position(|w| w == [0x05, 0x12, 0x10]).unwrap();
        data[setup + 2] = 0;
        data
    };
    assert_eq!(demux(&mut mp4(), &[&with_channels(6)]).unwrap().track.channels, 6);
    assert_corrupt(play_through(mp4(), &with_channels(256)), "256 channels");
    assert_corrupt(play_through(mp4(), &with_channels(u16::MAX)), "65535 channels");
}

#[test]
fn an_mp4_fragment_of_more_than_a_million_samples_is_refused() {
    let mut one_run = song();
    one_run[TRUN + 8..TRUN + 12].copy_from_slice(&2_000_000u32.to_be_bytes());
    assert_corrupt(play_through(mp4(), &one_run), "a run of two million");
    // Each run within the limit, all of them together far past it.
    let mut many_runs = song();
    let run = boxed(b"trun", &[[0; 4], 1_000_000u32.to_be_bytes()].concat());
    insert(&mut many_runs, TRUN - 4, &run.repeat(500), &[b"moof", b"traf"]);
    let result = play_through(mp4(), &many_runs);
    assert!(matches!(&result, Err(DemuxError::Corrupt(why)) if why.contains("samples")), "{:?}", result.err());
}

#[test]
fn mp4_runs_cannot_claim_the_same_bytes_again() {
    let mut data = song();
    let length = u32::from_be_bytes(data[TRUN - 4..TRUN].try_into().unwrap());
    let offset = u32::from_be_bytes(data[TRUN + 12..TRUN + 16].try_into().unwrap()) + length;
    data[TRUN + 12..TRUN + 16].copy_from_slice(&offset.to_be_bytes());
    let run = data[TRUN - 4..TRUN - 4 + length as usize].to_vec();
    insert(&mut data, TRUN - 4, &run, &[b"moof", b"traf"]);
    assert_corrupt(play_through(mp4(), &data), "the same samples twice");
}

#[test]
fn boxes_nested_without_end_do_not_run_out_of_stack() {
    let mut data = song();
    let mut nest = Vec::new();
    for level in (1..=100_000u32).rev() {
        nest.extend_from_slice(&(level * 8).to_be_bytes());
        nest.extend_from_slice(b"wave");
    }
    let around = [b"moov", b"trak", b"mdia", b"minf", b"stbl", b"stsd", b"mp4a"];
    insert(&mut data, MP4A + 32, &nest, &around);
    assert_eq!(demux(&mut mp4(), &[&data]).unwrap().packets.len(), 518);
}

/// Thousands of streams with a few bytes changed: each is played or refused, and none does harm.
#[test]
fn streams_with_bytes_changed_do_no_harm() {
    let mut state = 7u64;
    let mut next = |below: usize| {
        state = state.wrapping_mul(6_364_136_223_846_793_005).wrapping_add(1_442_695_040_888_963_407);
        (state >> 33) as usize % below
    };
    for (name, make) in [("sine-opus.webm", webm as fn() -> AudioDemuxer), ("sine-aac.frag.mp4", mp4)] {
        let whole = fixture(name);
        for _ in 0..3_000 {
            let mut data = whole[..40_000].to_vec();
            for _ in 0..1 + next(4) {
                // Mostly in the headers, where the numbers are.
                let at = if next(4) > 0 { next(1_300) } else { next(data.len()) };
                data[at] = [0x00, 0xFF, 0x7F, 0x80, next(256) as u8][next(5)];
            }
            let _ = play_through(make(), &data);
        }
    }
    let kept = fixture_buffer("sine-opus.webm", true).0.serialized().unwrap();
    for _ in 0..3_000 {
        let mut data = kept.clone();
        for _ in 0..1 + next(4) {
            data[next(120)] = [0x00, 0xFF, 0x7F, 0x80, next(256) as u8][next(5)];
        }
        data.truncate(if next(4) == 0 { next(kept.len()) } else { kept.len() });
        if let Some(buffer) = TrackBuffer::from_serialized(&data) {
            use_everything(&buffer);
        }
    }
}

// The packet store

fn opus_track(duration: Option<f64>) -> TrackInfo {
    let mut info = demux(&mut webm(), &[&header(REAL)]).unwrap().track;
    info.default_packet_duration = Some(960);
    info.duration = duration;
    info
}

const ABSURD: [f64; 7] =
    [u64::MAX as f64 - 1.0, f64::INFINITY, f64::NEG_INFINITY, f64::NAN, 0.0, -5.0, 700_000.0];

#[test]
fn an_absurd_length_is_no_length() {
    for length in ABSURD {
        let buffer = TrackBuffer::new();
        buffer.set_track(&opus_track(Some(length)), None);
        assert_eq!((buffer.duration(), buffer.expected_packet_count()), (None, None), "from the stream: {length}");
        buffer.set_duration(200.0);
        assert_eq!((buffer.duration(), buffer.expected_packet_count()), (Some(200.0), Some(10_000)));
        buffer.set_duration(length);
        assert_eq!(buffer.duration(), Some(200.0), "a later {length} takes the place of a good length");
    }
}

#[test]
fn a_place_is_found_for_any_number_of_seconds() {
    let buffer = TrackBuffer::new();
    buffer.set_track(&opus_track(None), None);
    assert_eq!(buffer.packet_index_at(1.0), 50);
    for seconds in [f64::NAN, f64::NEG_INFINITY, -1.0] {
        assert_eq!(buffer.packet_index_at(seconds), 0);
    }
    for seconds in [9e18, 1e300, f64::INFINITY] {
        assert!(buffer.packet_index_at(seconds) > 10_000);
    }
}

#[test]
fn packets_at_impossible_times_are_left_out() {
    let buffer = TrackBuffer::new();
    buffer.set_track(&opus_track(None), None);
    for decode_time in [i64::MAX, i64::MAX - 100, LATEST_MEDIA_TIME + 1, i64::MIN, 960] {
        buffer.append(&[PacketRef { decode_time, duration: 960, data: &[1] }]);
    }
    assert_eq!(buffer.held_packet_count(), 1);
    assert_eq!(buffer.packet_data(1, 4), vec![vec![1]]);
}

/// "BOOMTRKA", the header's length, then the header: where its numbers lie in the file.
#[test]
fn a_damaged_kept_song_is_refused() {
    let kept = fixture_buffer("sine-opus.webm", true).0.serialized().unwrap();
    let loads = |at: usize, bytes: &[u8]| {
        let mut file = kept.clone();
        file[at..at + bytes.len()].copy_from_slice(bytes);
        let buffer = TrackBuffer::from_serialized(&file);
        buffer.iter().for_each(use_everything);
        buffer.is_some()
    };
    assert!(loads(0, b"B"));
    assert!(!loads(13, &0u32.to_le_bytes()), "timescale 0");
    for rate in [0.0f64, -48_000.0, f64::NAN, f64::INFINITY] {
        assert!(!loads(17, &rate.to_le_bytes()), "sample rate {rate}");
    }
    assert!(loads(25, &255u32.to_le_bytes()));
    assert!(!loads(25, &256u32.to_le_bytes()), "256 channels");
    assert!(loads(29, &2_879_999i64.to_le_bytes()));
    for lead_in in [-1i64, 2_880_000, i64::MAX, i64::MIN] {
        assert!(!loads(29, &lead_in.to_le_bytes()), "lead-in {lead_in}");
    }
    loads(37, &u32::MAX.to_le_bytes());
    for length in ABSURD {
        let mut file = kept.clone();
        file[45..53].copy_from_slice(&length.to_le_bytes());
        let duration = TrackBuffer::from_serialized(&file).and_then(|b| b.duration());
        assert!(duration.map_or(true, |d| (d - 12.0).abs() < 0.1), "length {length} became {duration:?}");
    }
    // A packet count the file has no room for, and a file that ends early.
    let count = kept.windows(4).position(|w| w == 601u32.to_le_bytes()).unwrap();
    assert!(!loads(count, &u32::MAX.to_le_bytes()));
    for length in [0, 8, 11, 12, 60, kept.len() - 1] {
        assert!(TrackBuffer::from_serialized(&kept[..length]).is_none(), "cut at {length}");
    }
}

// The decoder

#[test]
fn the_decoder_refuses_a_setup_it_cannot_play() {
    for packet in [0, 5_761, u32::MAX] {
        let info = TrackInfo { default_packet_duration: Some(packet), ..opus_track(None) };
        assert!(PacketDecoder::new(&info).is_err(), "Opus packets of {packet}");
    }
    let aac = fixture_buffer("sine-aac.frag.mp4", false).0.info().unwrap();
    assert_eq!(aac.codec, Codec::Aac);
    // AAC-LC, two channels, with the rate spelt out instead of taken from the table.
    let at_rate = |rate: u64| {
        let bits: u64 = 2 << 35 | 15 << 31 | rate << 7 | 2 << 3;
        TrackInfo { audio_specific_config: bits.to_be_bytes()[3..].to_vec(), ..aac.clone() }
    };
    assert!(PacketDecoder::new(&at_rate(44_100)).is_ok());
    for rate in [0, 1, 7_349, 96_001, 0xFF_FFFF] {
        assert!(PacketDecoder::new(&at_rate(rate)).is_err(), "AAC at {rate} Hz");
    }
}
