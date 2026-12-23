// The shared C's structs have the places that `ffi.rs` gives them, for every processor this library is built for.
// Only the compiler reads this file: a difference ends the build.
#include <stddef.h>
#include "BoomSound.h"

_Static_assert(sizeof(BoomSoundParams) == 92, "BoomSoundParams");
_Static_assert(offsetof(BoomSoundParams, band_gain_db) == 4, "band_gain_db");
_Static_assert(offsetof(BoomSoundParams, preamp_db) == 44, "preamp_db");
_Static_assert(offsetof(BoomSoundParams, headroom_db) == 48, "headroom_db");
_Static_assert(offsetof(BoomSoundParams, bass_db) == 52, "bass_db");
_Static_assert(offsetof(BoomSoundParams, treble_db) == 56, "treble_db");
_Static_assert(offsetof(BoomSoundParams, boost_db) == 60, "boost_db");
_Static_assert(offsetof(BoomSoundParams, limiter) == 64, "limiter");
_Static_assert(offsetof(BoomSoundParams, balance) == 68, "balance");
_Static_assert(offsetof(BoomSoundParams, width) == 72, "width");
_Static_assert(offsetof(BoomSoundParams, deep_bass) == 76, "deep_bass");
_Static_assert(offsetof(BoomSoundParams, air) == 80, "air");
_Static_assert(offsetof(BoomSoundParams, crossfeed) == 84, "crossfeed");
_Static_assert(offsetof(BoomSoundParams, spatial) == 88, "spatial");

_Static_assert(sizeof(BoomPoint) == 40 && _Alignof(BoomPoint) == 8, "BoomPoint");
_Static_assert(offsetof(BoomPoint, id) == 0 && offsetof(BoomPoint, kind) == 8 && offsetof(BoomPoint, enabled) == 12, "BoomPoint");
_Static_assert(offsetof(BoomPoint, frequency) == 16 && offsetof(BoomPoint, gain_db) == 24 && offsetof(BoomPoint, q) == 32, "BoomPoint");
_Static_assert(sizeof(BoomPointKind) == 4 && sizeof(BoomEqualizerMode) == 4, "enums");
_Static_assert(BoomPointNotch == 5 && BoomEqualizerParametric == 1 && BOOM_DSP_POINTS == 16, "values");

_Static_assert(sizeof(BoomSound) == 752, "BoomSound");
_Static_assert(offsetof(BoomSound, mode) == 92 && offsetof(BoomSound, point_count) == 96, "BoomSound");
_Static_assert(offsetof(BoomSound, points) == 104 && offsetof(BoomSound, full) == 744, "BoomSound");

_Static_assert(sizeof(BoomLoudness) == 12 && offsetof(BoomLoudness, after) == 4 && offsetof(BoomLoudness, valid) == 8, "BoomLoudness");
_Static_assert(sizeof(BoomLevels) == 20 && offsetof(BoomLevels, gain_reduction_db) == 16, "BoomLevels");
