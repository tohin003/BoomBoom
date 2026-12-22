#ifndef BOOM_BANDS_H
#define BOOM_BANDS_H

#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

/// Cuts sound into hops of 5 ms and measures a few bands in each, for the light that follows the music. All values are
/// mean powers (1 = a full-scale square wave).
typedef struct BoomBands BoomBands;

enum {
    BOOM_HOP_FRAMES = 240,   // 5 ms at 48 kHz, the only rate it knows
    BOOM_HOP_BARS = 7,
    BOOM_HOP_TONES = 24,
};

typedef struct BoomHop {
    float low;               // 35 to 120 Hz: a kick's body
    float body;              // 150 to 400 Hz: a snare's body
    float crack;             // 2 to 6 kHz: a snare's or a clap's noise
    float top;               // above 7 kHz: hats and cymbals
    float left, right;       // each side, weighted as the ear hears loudness (ITU-R BS.1770)
    float bars[BOOM_HOP_BARS]; // 30 Hz to 13 kHz in equal steps of pitch
    float center;            // 250 Hz to 4 kHz: what both sides share less what they do not, where a voice usually is
    float tones[BOOM_HOP_TONES]; // narrow bands in equal steps of pitch, from 40 Hz to 14 kHz
} BoomHop;

BoomBands *_Nullable boom_bands_create(void);
void boom_bands_destroy(BoomBands *_Nullable bands);

/// Forgets the sound so far: what comes next does not follow on from it.
void boom_bands_reset(BoomBands *_Nonnull bands);

/// Measures `hops` hops (`hops * BOOM_HOP_FRAMES` frames of 48 kHz sound), which follow on from the last call's.
void boom_bands_measure(
    BoomBands *_Nonnull bands, const float *_Nonnull left, const float *_Nonnull right, uint32_t hops,
    BoomHop *_Nonnull result);

#ifdef __cplusplus
}
#endif

#endif
