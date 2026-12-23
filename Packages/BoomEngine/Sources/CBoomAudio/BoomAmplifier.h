#ifndef BOOM_AMPLIFIER_H
#define BOOM_AMPLIFIER_H

#include "BoomSound.h"

/// The stage ahead of the limiter in the full processor (inside the module). It makes the sound denser: it splits it into five
/// parts by frequency, rides the level of each so that together they fit under the ceiling (the largest make room, the voice
/// stays where it is), and rounds the short peaks that still stick out, as far as the sound hides it. The rest is the limiter's.
///
/// While it changes nothing, the samples pass bit for bit, `boom_amplifier_latency` frames later.
typedef struct BoomAmplifier BoomAmplifier;

BoomAmplifier *boom_amplifier_create(double sampleRate, double ceiling);
void boom_amplifier_destroy(BoomAmplifier *amplifier);
uint32_t boom_amplifier_latency(const BoomAmplifier *amplifier);

#define BOOM_AMPLIFIER_PARTS 5
/// The control thread: what each part may keep of the room when they compete for it, in decibels. It follows the listener's
/// curve, so that the curve is still heard when there is no room left.
void boom_amplifier_shares(const BoomSound *sound, double sampleRate, double *favourDb);
/// The audio thread: the shares are glided to, or taken at once. Before the first `boom_amplifier_process`.
void boom_amplifier_aim(BoomAmplifier *amplifier, const double *favourDb, bool atOnce);

typedef enum {
    /// Whatever is still changed comes back, then nothing is done.
    BoomAmplifierOff,
    /// Peaks are turned down ahead of time: the limiter is on.
    BoomAmplifierSmooth,
    /// The same for the full sound with everything else off: a little more room, so that no part of a loud song loses.
    BoomAmplifierAlone,
    /// More of a drum's start gets through and is rounded off: the limiter is switched off.
    BoomAmplifierSoft,
} BoomAmplifierMode;

/// The audio thread. In place. `full`: the full sound as well (never with the mode off). `boostDb` is how much of the level
/// is the listener's boost; it is in the samples already, and says how dense the sound may get.
/// Returns the most any part is turned down now, in decibels.
double boom_amplifier_process(
    BoomAmplifier *amplifier, float *left, float *right, uint32_t frames, BoomAmplifierMode mode, bool full, double boostDb);
/// Forgets everything that went through.
void boom_amplifier_clear(BoomAmplifier *amplifier);

#endif
