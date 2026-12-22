#ifndef BOOM_EQUALIZER_H
#define BOOM_EQUALIZER_H

#include "BoomSound.h"

/// The filters of the full processor: ten bands, bass, treble and sixteen points in one chain (inside the module).
#define BOOM_FILTERS (BOOM_DSP_BANDS + 2 + BOOM_DSP_POINTS)

/// One place in the chain, as it was asked to be.
typedef struct {
    uint64_t owner;       // the point that has the place (0: a band, a shelf, or nobody)
    BoomPointKind kind;
    bool on;
    double frequency, gainDb, q;
} BoomFilter;

typedef struct { BoomFilter filters[BOOM_FILTERS]; } BoomFilterPlan;

typedef struct BoomEqualizer BoomEqualizer;

BoomEqualizer *boom_equalizer_create(double sampleRate);
void boom_equalizer_destroy(BoomEqualizer *equalizer);

/// The control thread: the plan for a sound. `before` is the plan made last (points keep their places in it).
void boom_equalizer_plan(const BoomSound *sound, double sampleRate, const BoomFilterPlan *before, BoomFilterPlan *plan);
/// True when no filter of the plan changes anything.
bool boom_equalizer_is_flat(const BoomFilterPlan *plan);

// The audio thread. A plan is reached by gliding, one step per call of `boom_equalizer_process`.
void boom_equalizer_aim(BoomEqualizer *equalizer, const BoomFilterPlan *plan, bool atOnce);
bool boom_equalizer_is_moving(const BoomEqualizer *equalizer);
/// True when there is anything to do, now or on the way to the plan.
bool boom_equalizer_is_active(const BoomEqualizer *equalizer);
/// At most BOOM_EQUALIZER_STEP frames, in place.
#define BOOM_EQUALIZER_STEP 32
void boom_equalizer_process(BoomEqualizer *equalizer, double *left, double *right, uint32_t frames);
/// Forgets the sound that went through, not the settings.
void boom_equalizer_clear(BoomEqualizer *equalizer);

/// Works out each band filter's own gain so that the ten together give exactly `wanted[i]` at band i's centre.
/// `respond` says what ten filters with given gains come to at the ten centres.
void boom_solve_bands(
    const float *wanted, double sampleRate, void (*respond)(const double *filterDb, double sampleRate, double *atCentres),
    double *filterDb);

#endif
