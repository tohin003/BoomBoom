#include "BoomEqualizer.h"

#include <math.h>
#include <stdlib.h>
#include <string.h>

#define STEP BOOM_EQUALIZER_STEP
#define BASS BOOM_DSP_BANDS
#define TREBLE (BOOM_DSP_BANDS + 1)
#define POINTS (BOOM_DSP_BANDS + 2)    // where the points' places begin

static const double kPi = 3.14159265358979323846;
/// The sharpness of a band 1.4 octaves wide: 1 / (2 sinh(ln 2 / 2 * 1.4)).
static const double kBandQ = 0.9911464986227944;
static const double kShelfQ = 0.7071067811865476;
static const double kBassFrequency = 100, kTrebleFrequency = 10000;
/// A value glides to a new one with this time constant...
static const double kGlideSeconds = 0.030;
/// ...and a filter that has no value to start from (a cut, another kind, another point) is faded in or out in this time.
static const double kFadeSeconds = 0.025;

// ---- The design ------------------------------------------------------------------------------------------------

/// b0 + b1 z^-1 + b2 z^-2 over 1 + a1 z^-1 + a2 z^-2.
typedef struct { double b0, b1, b2, a1, a2; } Coef;

/// The analog filter, for a frequency of 1: n[0] + n[1] s + n[2] s^2 over the same in d.
static void analog(BoomPointKind kind, double gainDb, double q, double n[3], double d[3]) {
    double a = pow(10, gainDb / 40), root = sqrt(a);
    n[0] = n[2] = d[0] = d[2] = 1;
    n[1] = 0;
    d[1] = 1 / q;
    switch (kind) {
    case BoomPointBell: n[1] = a / q; d[1] = 1 / (a * q); break;
    case BoomPointLowShelf: n[0] = a * a; n[1] = a * root / q; n[2] = a; d[1] = root / q; d[2] = a; break;
    case BoomPointHighShelf: n[0] = a; n[1] = a * root / q; n[2] = a * a; d[0] = a; d[1] = root / q; break;
    case BoomPointLowCut: n[0] = 0; break;
    case BoomPointHighCut: n[2] = 0; break;
    case BoomPointNotch: break;
    }
}

/// The analog filter's power gain at `x` times its frequency.
static double analog_power(const double n[3], const double d[3], double x) {
    double nr = n[0] - n[2] * x * x, ni = n[1] * x, dr = d[0] - d[2] * x * x, di = d[1] * x;
    return (nr * nr + ni * ni) / (dr * dr + di * di);
}

static double square(double x) { return x * x; }

/// A digital filter whose size follows the analog one up to 20 kHz. The usual design (the bilinear transform) squeezes
/// everything towards half the sample rate, where a 16 kHz band comes out up to 6 dB off. Here the poles are carried
/// over as they are, and the zeros are set so that the size is right at 0 Hz, at half the rate and near the filter's
/// own frequency (after M. Vicanek, "Matched Second Order Digital Filters"). A cut is a boost turned upside down, so
/// the two mirror each other; a high shelf the other way round, because its cut has the lower and calmer poles.
static Coef design(BoomPointKind kind, double frequency, double gainDb, double q, double sampleRate) {
    bool hasGain = kind == BoomPointBell || kind == BoomPointLowShelf || kind == BoomPointHighShelf;
    double designed = kind == BoomPointHighShelf ? -fabs(gainDb) : fabs(gainDb);
    bool isUpsideDown = hasGain && designed != gainDb;
    double n[3], d[3];
    analog(kind, hasGain ? designed : 0, q, n, d);
    double omega = 2 * kPi * frequency / sampleRate;
    double poleOmega = omega * sqrt(d[0] / d[2]), damping = d[1] / (2 * sqrt(d[0] * d[2]));
    double radius = exp(-damping * poleOmega);
    Coef c;
    c.a1 = damping <= 1 ? -2 * radius * cos(poleOmega * sqrt(1 - damping * damping))
                        : -2 * radius * cosh(poleOmega * sqrt(damping * damping - 1));
    c.a2 = radius * radius;
    double atZero = square(1 + c.a1 + c.a2), atHalf = square(1 - c.a1 + c.a2), between = -4 * c.a2;

    if (kind == BoomPointNotch) {
        // Its zeros sit on the frequency itself; the level is right at 0 Hz.
        double level = (1 + c.a1 + c.a2) / (4 * square(sin(omega / 2)));
        c.b0 = c.b2 = level;
        c.b1 = -2 * cos(omega) * level;
        return c;
    }
    if (kind == BoomPointLowCut) {
        // Its zeros sit at 0 Hz, so one number is left to choose: between what is right at the frequency itself and what
        // is right far below it. They differ (by up to 2.4 dB) only near the top of the range.
        double p1 = square(sin(omega / 2)), p0 = 1 - p1;
        double here = sqrt(atZero * p0 + atHalf * p1 + between * 4 * p0 * p1) * q / (4 * p1);
        double below = (1 + c.a1 + c.a2) / (omega * omega);
        c.b0 = c.b2 = here * pow(below / here, 0.3);
        c.b1 = -2 * c.b0;
        return c;
    }
    // Where the size is made right besides the two ends: the filter's own frequency, but for a wide bell near the top a
    // little lower, which spreads the error that must remain evenly over the range that can be heard.
    double match = omega;
    if (kind == BoomPointBell) match = fmin(match, kPi * (0.65 + 0.22 * log10(q)));
    double p1 = square(sin(match / 2)), p0 = 1 - p1, p2 = 4 * p0 * p1;
    double zero = analog_power(n, d, 0) * atZero, half = analog_power(n, d, sampleRate / 2 / frequency) * atHalf;
    double there = analog_power(n, d, match / omega) * (atZero * p0 + atHalf * p1 + between * p2);
    double middle = (there - zero * p0 - half * p1) / p2;
    double w = 0.5 * (sqrt(zero) + sqrt(half)), under = w * w + middle;
    c.b0 = 0.5 * (w + sqrt(under > 0 ? under : 0));
    c.b1 = 0.5 * (sqrt(zero) - sqrt(half));
    c.b2 = -middle / (4 * c.b0);
    if (isUpsideDown) return (Coef){1 / c.b0, c.a1 / c.b0, c.a2 / c.b0, c.b1 / c.b0, c.b2 / c.b0};
    return c;
}

/// A filter's power gain at the angle whose half has the squared sine `p1`. In this form nothing cancels out at the
/// lowest frequencies.
static double power_at(const Coef *c, double p1) {
    double p0 = 1 - p1, p2 = 4 * p0 * p1;
    double above = square(c->b0 + c->b1 + c->b2) * p0 + square(c->b0 - c->b1 + c->b2) * p1 - 4 * c->b0 * c->b2 * p2;
    double below = square(1 + c->a1 + c->a2) * p0 + square(1 - c->a1 + c->a2) * p1 - 4 * c->a2 * p2;
    return below > 0 && above > 0 ? above / below : 0;
}

static double half_sine_squared(double frequency, double sampleRate) {
    return square(sin(kPi * fmin(frequency, sampleRate / 2) / sampleRate));
}

static double decibels_of(double power) { return power > 1e-12 ? 10 * log10(power) : -120; }

static BoomFilter band_filter(int band, double gainDb) {
    return (BoomFilter){0, BoomPointBell, true, boom_dsp_band_frequency((uint32_t)band), gainDb, kBandQ};
}

static bool has_gain(BoomPointKind kind) { return kind <= BoomPointHighShelf; }

static bool changes_nothing(const BoomFilter *filter) {
    return !filter->on || (has_gain(filter->kind) && filter->gainDb == 0);
}

static Coef design_filter(const BoomFilter *filter, double sampleRate) {
    return design(filter->kind, filter->frequency, filter->gainDb, filter->q, sampleRate);
}

// ---- The plan --------------------------------------------------------------------------------------------------

void boom_solve_bands(
    const float *wanted, double sampleRate, void (*respond)(const double *, double, double *), double *filterDb) {
    bool flat = true;
    for (int i = 0; i < BOOM_DSP_BANDS; i++) {
        filterDb[i] = wanted[i];
        if (wanted[i] != 0) flat = false;
    }
    if (flat) return;
    for (int pass = 0; pass < 48; pass++) {
        double response[BOOM_DSP_BANDS], next[BOOM_DSP_BANDS], worst = 0;
        respond(filterDb, sampleRate, response);
        for (int i = 0; i < BOOM_DSP_BANDS; i++) {
            double error = wanted[i] - response[i];
            if (fabs(error) > worst) worst = fabs(error);
            double value = filterDb[i] + 0.7 * error;
            next[i] = value > 36 ? 36 : (value < -36 ? -36 : value);
        }
        if (worst < 0.002) break;
        memcpy(filterDb, next, sizeof next);
    }
}

static void respond(const double *filterDb, double sampleRate, double *atCentres) {
    double places[BOOM_DSP_BANDS];
    for (int i = 0; i < BOOM_DSP_BANDS; i++) {
        places[i] = half_sine_squared(boom_dsp_band_frequency((uint32_t)i), sampleRate);
        atCentres[i] = 0;
    }
    for (int j = 0; j < BOOM_DSP_BANDS; j++) {
        if (filterDb[j] == 0) continue;
        BoomFilter filter = band_filter(j, filterDb[j]);
        Coef c = design_filter(&filter, sampleRate);
        for (int i = 0; i < BOOM_DSP_BANDS; i++) atCentres[i] += decibels_of(power_at(&c, places[i]));
    }
}

static double within(double value, double low, double high, double otherwise) {
    if (!isfinite(value)) return otherwise;
    return value < low ? low : (value > high ? high : value);
}

void boom_equalizer_plan(const BoomSound *sound, double sampleRate, const BoomFilterPlan *before, BoomFilterPlan *plan) {
    const BoomSoundParams *params = &sound->params;
    bool graphic = sound->mode != BoomEqualizerParametric;
    float wanted[BOOM_DSP_BANDS];
    double filterDb[BOOM_DSP_BANDS];
    for (int i = 0; i < BOOM_DSP_BANDS; i++) {
        wanted[i] = params->enabled && graphic ? (float)within(params->band_gain_db[i], -24, 24, 0) : 0;
    }
    boom_solve_bands(wanted, sampleRate, respond, filterDb);
    for (int i = 0; i < BOOM_DSP_BANDS; i++) plan->filters[i] = band_filter(i, filterDb[i]);
    double bass = params->enabled ? within(params->bass_db, -24, 24, 0) : 0;
    double treble = params->enabled ? within(params->treble_db, -24, 24, 0) : 0;
    plan->filters[BASS] = (BoomFilter){0, BoomPointLowShelf, true, kBassFrequency, bass, kShelfQ};
    plan->filters[TREBLE] = (BoomFilter){0, BoomPointHighShelf, true, kTrebleFrequency, treble, kShelfQ};

    // The points: one that had a place keeps it, a new one takes a free place.
    BoomFilter *places = plan->filters + POINTS;
    const BoomFilter *old = before->filters + POINTS;
    memcpy(places, old, sizeof(BoomFilter) * BOOM_DSP_POINTS);
    for (int i = 0; i < BOOM_DSP_POINTS; i++) places[i].on = false;
    if (!params->enabled || graphic) return;
    bool taken[BOOM_DSP_POINTS] = {false}, placed[BOOM_DSP_POINTS] = {false};
    uint32_t count = sound->point_count < BOOM_DSP_POINTS ? sound->point_count : BOOM_DSP_POINTS;
    for (int round = 0; round < 2; round++) {
        for (uint32_t p = 0; p < count; p++) {
            const BoomPoint *point = &sound->points[p];
            bool sensible = isfinite(point->frequency) && isfinite(point->gain_db) && isfinite(point->q)
                && (int)point->kind >= BoomPointBell && (int)point->kind <= BoomPointNotch;
            if (placed[p] || !sensible) continue;
            for (int i = 0; i < BOOM_DSP_POINTS; i++) {
                if (taken[i] || (round == 0 && old[i].owner != point->id)) continue;
                taken[i] = placed[p] = true;
                places[i] = (BoomFilter){
                    point->id, point->kind, point->enabled, within(point->frequency, 20, fmin(20000, 0.45 * sampleRate), 1000),
                    has_gain(point->kind) ? within(point->gain_db, -18, 18, 0) : 0, within(point->q, 0.1, 12, 1)};
                break;
            }
        }
    }
}

bool boom_equalizer_is_flat(const BoomFilterPlan *plan) {
    for (int i = 0; i < BOOM_FILTERS; i++) if (!changes_nothing(&plan->filters[i])) return false;
    return true;
}

/// The plan of a sound by itself, and the filters in it that do something.
static int design_all(const BoomSound *sound, double sampleRate, BoomFilterPlan *plan, Coef *coefs) {
    BoomFilterPlan none;
    memset(&none, 0, sizeof none);
    boom_equalizer_plan(sound, sampleRate, &none, plan);
    int used = 0;
    for (int i = 0; i < BOOM_FILTERS; i++) {
        if (!changes_nothing(&plan->filters[i])) coefs[used++] = design_filter(&plan->filters[i], sampleRate);
    }
    return used;
}

static double total_at(const Coef *coefs, int used, double frequency, double sampleRate) {
    double place = half_sine_squared(frequency, sampleRate), total = 0;
    for (int j = 0; j < used; j++) total += decibels_of(power_at(&coefs[j], place));
    return total;
}

void boom_sound_response(
    const BoomSound *sound, double sampleRate, const double *frequencies, uint32_t count, double *decibels) {
    BoomFilterPlan plan;
    Coef coefs[BOOM_FILTERS];
    int used = design_all(sound, sampleRate, &plan, coefs);
    for (uint32_t i = 0; i < count; i++) decibels[i] = total_at(coefs, used, frequencies[i], sampleRate);
}

double boom_sound_peak_response(const BoomSound *sound, double sampleRate) {
    BoomFilterPlan plan;
    Coef coefs[BOOM_FILTERS];
    int used = design_all(sound, sampleRate, &plan, coefs);
    double peak = 0;
    for (int i = 0; i <= 120; i++) peak = fmax(peak, total_at(coefs, used, 20 * pow(1000, i / 120.0), sampleRate));
    // A narrow point can stand between two of those.
    for (int i = POINTS; i < BOOM_FILTERS; i++) {
        if (plan.filters[i].on) peak = fmax(peak, total_at(coefs, used, plan.filters[i].frequency, sampleRate));
    }
    return peak;
}

// ---- The chain -------------------------------------------------------------------------------------------------

/// Both sides at once.
typedef double Pair __attribute__((vector_size(16)));

/// The same filter as a state variable filter: what it stores is the sound itself rather than a mixture of the sound
/// and the settings, so it can be moved while music runs through it.
typedef struct { double g, k, high, band, low; } Shape;
typedef struct { double a1, a2, a3, m0, m1, m2; } Run;

static Shape shape_of(const Coef *c) {
    double zero = 1 + c->a1 + c->a2, half = 1 - c->a1 + c->a2;
    double g = sqrt(zero / half);
    return (Shape){
        g, 2 * (1 - c->a2) / (half * g), (c->b0 - c->b1 + c->b2) / half, 2 * (c->b0 - c->b2) / (half * g),
        (c->b0 + c->b1 + c->b2) / zero};
}

static inline Run run_of(const Shape *s) {
    double a1 = 1 / (1 + s->g * (s->g + s->k));
    return (Run){a1, s->g * a1, s->g * s->g * a1, s->high, s->band - s->high * s->k, s->low - s->high};
}

static inline Pair tick(const Run *r, Pair *s1, Pair *s2, Pair x) {
    Pair above = x - *s2;
    Pair band = r->a1 * *s1 + r->a2 * above;
    Pair low = *s2 + r->a2 * *s1 + r->a3 * above;
    *s1 = 2 * band - *s1;
    *s2 = 2 * low - *s2;
    return r->m0 * x + r->m1 * band + r->m2 * low;
}

/// One place of the chain: where it is now on its way to what was asked.
typedef struct {
    bool isHeard;                 // false: the place rests, with nothing stored
    BoomFilter now, wanted;
    double pitch, sharpness;      // the logarithms of the frequency and of q, which glide
    double wet;                   // how much of a filter without a gain is heard, 0 to 1 (bells and shelves: always 1)
    Shape shape;
    Run run;
    Pair s1, s2;
} Place;

struct BoomEqualizer {
    double sampleRate, glide, fade;
    bool isMoving, isActive;      // some place is on its way; some place does something, or is about to
    Place places[BOOM_FILTERS];
};

BoomEqualizer *boom_equalizer_create(double sampleRate) {
    BoomEqualizer *e = calloc(1, sizeof(BoomEqualizer));
    if (!e) return NULL;
    e->sampleRate = sampleRate;
    e->glide = 1 - exp(-(double)STEP / (kGlideSeconds * sampleRate));
    e->fade = STEP / (kFadeSeconds * sampleRate);
    return e;
}

void boom_equalizer_destroy(BoomEqualizer *e) { free(e); }

static bool is_same_filter(const BoomFilter *a, const BoomFilter *b) {
    return a->owner == b->owner && a->kind == b->kind;
}

static bool has_arrived(const Place *p) {
    if (!p->isHeard) return changes_nothing(&p->wanted);
    return !changes_nothing(&p->wanted) && is_same_filter(&p->now, &p->wanted) && p->wet == 1
        && p->now.gainDb == p->wanted.gainDb && p->now.frequency == p->wanted.frequency && p->now.q == p->wanted.q;
}

static void settle(Place *p, double sampleRate) {
    Coef c = design_filter(&p->now, sampleRate);
    p->shape = shape_of(&c);
    p->run = run_of(&p->shape);
}

/// The wanted filter takes the place: as it is, or from where it does nothing yet.
static void enter(Place *p, bool atOnce, double sampleRate) {
    p->isHeard = true;
    p->now = p->wanted;
    p->pitch = log(p->now.frequency);
    p->sharpness = log(p->now.q);
    p->wet = 1;
    if (!atOnce) {
        if (has_gain(p->now.kind)) p->now.gainDb = 0; else p->wet = 0;
    }
    settle(p, sampleRate);
}

static void rest(Place *p) {
    p->isHeard = false;
    p->s1 = p->s2 = (Pair){0, 0};
}

static void look_around(BoomEqualizer *e) {
    e->isMoving = e->isActive = false;
    for (int i = 0; i < BOOM_FILTERS; i++) {
        bool arrived = has_arrived(&e->places[i]);
        if (!arrived) e->isMoving = true;
        if (!arrived || e->places[i].isHeard) e->isActive = true;
    }
}

void boom_equalizer_aim(BoomEqualizer *e, const BoomFilterPlan *plan, bool atOnce) {
    for (int i = 0; i < BOOM_FILTERS; i++) {
        Place *p = &e->places[i];
        p->wanted = plan->filters[i];
        if (!atOnce) continue;
        rest(p);
        if (!changes_nothing(&p->wanted)) enter(p, true, e->sampleRate);
    }
    look_around(e);
}

bool boom_equalizer_is_moving(const BoomEqualizer *e) { return e->isMoving; }
bool boom_equalizer_is_active(const BoomEqualizer *e) { return e->isActive; }

void boom_equalizer_clear(BoomEqualizer *e) {
    for (int i = 0; i < BOOM_FILTERS; i++) e->places[i].s1 = e->places[i].s2 = (Pair){0, 0};
}

static double toward(double value, double target, double share, double near) {
    double next = value + (target - value) * share;
    return fabs(target - next) < near ? target : next;
}

/// One step on the way. The wanted filter's values are glided to; a filter that was switched off, or whose place another
/// one is to take, goes first: a bell or a shelf by its gain, a cut or a notch by fading. Returns true when the place has
/// come to do nothing and may rest after this stretch.
static bool step(BoomEqualizer *e, Place *p) {
    bool leaves = !p->wanted.on || !is_same_filter(&p->now, &p->wanted), gone;
    if (has_gain(p->now.kind)) {
        double target = leaves ? 0 : p->wanted.gainDb;
        p->now.gainDb = toward(p->now.gainDb, target, e->glide, 0.002);
        gone = target == 0 && p->now.gainDb == 0;
    } else {
        p->wet = leaves ? fmax(0, p->wet - e->fade) : fmin(1, p->wet + e->fade);
        gone = leaves && p->wet == 0;
    }
    if (!leaves) {
        double pitch = log(p->wanted.frequency), sharpness = log(p->wanted.q);
        p->pitch = toward(p->pitch, pitch, e->glide, 1e-5);
        p->sharpness = toward(p->sharpness, sharpness, e->glide, 1e-4);
        p->now.frequency = p->pitch == pitch ? p->wanted.frequency : exp(p->pitch);
        p->now.q = p->sharpness == sharpness ? p->wanted.q : exp(p->sharpness);
    }
    settle(p, e->sampleRate);
    return gone;
}

/// Fading with soft ends.
static double heard(double wet) { return wet * wet * (3 - 2 * wet); }

/// From one shape to another, sample by sample.
static void run_moving(Place *p, Shape from, double wetFrom, Pair *x, uint32_t frames) {
    const Shape to = p->shape, by = {
        (to.g - from.g) / frames, (to.k - from.k) / frames, (to.high - from.high) / frames,
        (to.band - from.band) / frames, (to.low - from.low) / frames};
    double amount = heard(wetFrom);
    const double amountBy = (heard(p->wet) - amount) / frames;
    for (uint32_t n = 0; n < frames; n++) {
        from.g += by.g; from.k += by.k; from.high += by.high; from.band += by.band; from.low += by.low;
        amount += amountBy;
        Run run = run_of(&from);
        x[n] += (tick(&run, &p->s1, &p->s2, x[n]) - x[n]) * amount;
    }
}

static void run_still(Place *p, Pair *x, uint32_t frames) {
    const Run run = p->run;
    Pair s1 = p->s1, s2 = p->s2;
    for (uint32_t n = 0; n < frames; n++) x[n] = tick(&run, &s1, &s2, x[n]);
    p->s1 = s1;
    p->s2 = s2;
}

void boom_equalizer_process(BoomEqualizer *e, double *left, double *right, uint32_t frames) {
    Pair x[STEP];
    for (uint32_t n = 0; n < frames; n++) x[n] = (Pair){left[n], right[n]};
    for (int i = 0; i < BOOM_FILTERS; i++) {
        Place *p = &e->places[i];
        if (!e->isMoving || has_arrived(p)) {
            if (!p->isHeard) continue;
            run_still(p, x, frames);
        } else {
            if (!p->isHeard) enter(p, false, e->sampleRate);
            Shape from = p->shape;
            double wetFrom = p->wet;
            bool gone = step(e, p);
            run_moving(p, from, wetFrom, x, frames);
            if (gone) rest(p);
        }
        // Numbers too small to matter are dropped, so a long silence does not leave the filter grinding on them.
        for (int side = 0; side < 2; side++) {
            if (fabs(p->s1[side]) < 1e-25) p->s1[side] = 0;
            if (fabs(p->s2[side]) < 1e-25) p->s2[side] = 0;
        }
    }
    if (e->isMoving) look_around(e);
    for (uint32_t n = 0; n < frames; n++) { left[n] = x[n][0]; right[n] = x[n][1]; }
}
