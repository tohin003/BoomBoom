#ifndef BOOM_LOUDNESS_H
#define BOOM_LOUDNESS_H

#include "BoomSound.h"

/// The loudness of the sound before and after the amplifier, over the same three seconds (inside the module).
typedef struct BoomLoudnessMeter BoomLoudnessMeter;

/// `delay` is how many frames later the sound arrives after the amplifier.
BoomLoudnessMeter *boom_loudness_create(double sampleRate, uint32_t delay);
void boom_loudness_destroy(BoomLoudnessMeter *meter);

// The audio thread. For every stretch first `before`, then `after`.
/// `gain` is the boost still to come out of the reading, as a factor.
void boom_loudness_before(BoomLoudnessMeter *meter, const float *left, const float *right, uint32_t frames, double gain);
void boom_loudness_after(BoomLoudnessMeter *meter, const float *left, const float *right, uint32_t frames);
/// Starts again from nothing.
void boom_loudness_restart(BoomLoudnessMeter *meter);

/// Any thread.
BoomLoudness boom_loudness_read(BoomLoudnessMeter *meter);

#endif
