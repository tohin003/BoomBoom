#ifndef BOOM_SEPARATION_H
#define BOOM_SEPARATION_H

#include <stdbool.h>
#include <stdint.h>

/// Keeps left and right apart on the two loudspeakers built into a laptop or a phone (inside the module). They stand so close
/// together that each ear hears both; what the far one would bring to an ear is taken away by the near one.
///
/// Only the difference of the two sides goes through a filter, so what they share, the voice in the middle, passes bit for
/// bit. The filter needs to see half a millisecond ahead: the stage holds every sample that long, on and off.
typedef struct BoomSeparation BoomSeparation;

BoomSeparation *boom_separation_create(double sampleRate);
void boom_separation_destroy(BoomSeparation *separation);
uint32_t boom_separation_latency(const BoomSeparation *separation);

/// Any one control thread. `amount` 0 (off) ... 1; `degrees`: how far each loudspeaker stands to the side, 8 to 30.
void boom_separation_set(BoomSeparation *separation, float amount, float degrees);

#define BOOM_SEPARATION_STEP 32
/// The audio thread, up to BOOM_SEPARATION_STEP frames, in place. `rests`: another stage has the sides now, so this one glides
/// off. `glide` is the share of its way a setting goes in this call. `room`: under this height a peak costs nobody any level;
/// over it the filter is held back for as long as it would raise a peak of the song. True when the sides were changed, not
/// only held.
bool boom_separation_process(
    BoomSeparation *separation, double *left, double *right, uint32_t frames, bool rests, double glide, double room);

#endif
