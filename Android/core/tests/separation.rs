//! Speaker separation in the shared C, as the engine drives it: the whole chain rendered offline.

mod common;

use std::sync::Arc;
use std::time::{Duration, Instant};

use boomcore::ffi::{Dsp, SoundParams};
use boomcore::output::OfflineOutput;
use boomcore::pipeline::{PipelineItem, PlaybackPipeline};
use common::*;

const RATE: f64 = 48_000.0;
/// Past the latency and the glide of the amount.
const SETTLED: usize = 24_000;

/// Two seconds of the fixture, which has another tone on each side, and the processor's latency.
fn rendered(amount: Option<f32>) -> (Vec<f32>, Vec<f32>, u32) {
    let (buffer, _) = fixture_buffer("sine-opus.webm", true);
    let pipeline = Arc::new(PlaybackPipeline::new());
    let output = OfflineOutput::new(pipeline.clone());
    output.dsp.set_sound(&SoundParams::default().into());
    if let Some(amount) = amount {
        output.dsp.set_separation(amount, 11.0);
    }
    pipeline.load(PipelineItem { id: 1, buffer: Arc::new(buffer), gain: 1.0 }, 0.0, true);
    let wanted = (2.0 * RATE) as usize;
    let (mut left, mut right) = (Vec::new(), Vec::new());
    let (mut l, mut r) = (vec![0f32; 480], vec![0f32; 480]);
    let deadline = Instant::now() + Duration::from_secs(10);
    while left.len() < wanted && Instant::now() < deadline {
        output.render(&mut l, &mut r);
        if left.is_empty() && l.iter().chain(&r).all(|&s| s == 0.0) {
            std::thread::sleep(Duration::from_millis(2));
            continue;
        }
        left.extend_from_slice(&l);
        right.extend_from_slice(&r);
        std::thread::sleep(Duration::from_micros(600));
    }
    assert!(left.len() >= wanted);
    let latency = output.dsp.latency();
    (left, right, latency)
}

fn furthest(a: &[f32], b: &[f32]) -> f32 {
    a.iter().zip(b).fold(0f32, |m, (a, b)| m.max((a - b).abs()))
}

#[test]
fn nothing_changes_at_zero_and_two_different_sides_change_at_one() {
    let (plain_left, plain_right, latency) = rendered(None);
    let again = rendered(Some(0.0));
    assert_eq!((&again.0, &again.1), (&plain_left, &plain_right));
    let (left, right, separated_latency) = rendered(Some(1.0));
    assert_eq!(separated_latency, latency);
    assert!(furthest(&left[SETTLED..], &plain_left[SETTLED..]) > 0.001);
    assert!(furthest(&right[SETTLED..], &plain_right[SETTLED..]) > 0.001);
}

#[test]
fn what_is_the_same_on_both_sides_stays_as_it_is() {
    let tone: Vec<f32> = (0..96_000).map(|n| (0.2 * (2.0 * std::f64::consts::PI * 440.0 * n as f64 / RATE).sin()) as f32).collect();
    let heard = |amount: f32| {
        let dsp = Dsp::new(RATE);
        dsp.set_separation(amount, 11.0);
        let (mut left, mut right) = (tone.clone(), tone.clone());
        for (l, r) in left.chunks_mut(480).zip(right.chunks_mut(480)) {
            dsp.process(l, r, false);
        }
        (left, right)
    };
    let (plain, separated) = (heard(0.0), heard(1.0));
    assert!(furthest(&separated.0[SETTLED..], &plain.0[SETTLED..]) < 1e-5);
    assert!(furthest(&separated.1[SETTLED..], &plain.1[SETTLED..]) < 1e-5);
}
