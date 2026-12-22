#include "BoomAmplifier.h"

#include <math.h>
#include <stdlib.h>
#include <string.h>

#define PARTS BOOM_AMPLIFIER_PARTS
#define CUTS (PARTS - 1)
#define GROUP 8                        // frames the level is worked out for at a time

/// Where the parts meet, in hertz.
static const double kCut[CUTS] = {120, 400, 1300, 4000};
/// How far ahead the stage looks. A part slides down in that time, so it is down before its peak arrives.
static const double kLookAheadSeconds = 0.0047;
/// A part's peak counts for this long. In the low parts it spans half a cycle of the lowest note, so that a sustained note is
/// turned down steadily instead of being reshaped wave by wave; and it is never less than the look-ahead.
static const double kPeakSeconds[PARTS] = {0.014, 0.017, 0.008, 0.0048, 0.005};
/// What a part may keep of the room when they compete for it, in decibels, with a flat curve: the
/// lowest bass and the words the most, so that neither gives way when a loud song is made louder still.
static const double kFavourDb[PARTS] = {3.4, 0.9, 0.8, 2.5, -1.4};
/// How far those shares follow the listener's curve, where it differs from its own mean over the parts.
static const double kCurveShare = 0.4;
/// Where the curve is read for each part, in hertz.
#define PLACES 3
static const double kPlaces[PARTS * PLACES] = {35, 60, 100, 150, 220, 330, 500, 750, 1100, 1600, 2300, 3400, 5000, 8000, 12500};
/// The level of each part is ridden: what its peaks need on average is taken away for good, over this long. A peak that needs
/// more is turned down for its own moment only. That keeps the sound dense and the voice in its place.
static const double kRideDownSeconds = 0.15, kRideUpSeconds = 2.5, kRideShare = 1.05;
/// Cymbals come back from a peak a little slower, or they would tremble.
static const double kTopReleaseSeconds = 0.080;
/// How much more than fits the parts may add up to, and how much more for every decibel of boost: the rounding takes it off
/// again, peak by peak, and the sound gets denser. So a boost is heard over its whole range, however loud the song came.
static const double kExtraDb = -0.55, kExtraPerBoostDb = 0.18, kExtraPerSquareDb = 0.0042;
/// The same with the limiter switched off: the level is ridden later, so a drum's start gets through and is rounded instead.
static const double kSoftExtraDb = -0.73, kSoftExtraPerBoostDb = 0.162, kSoftExtraPerSquareDb = 0.0046;
static const double kSoftRide = 0.6;
/// The rounding starts a decibel under this share of the ceiling and never passes it; its gain moves over this long.
static const double kRoundTop = 0.98, kRoundKneeDb = 1, kRoundSeconds = 0.0002;
/// Steady tones stand 3 dB over their own power, and rounding them would be heard. Between these two it sets in.
static const double kTonalDb = 3.4, kDenseDb = 4.6;
static const double kPowerSeconds = 0.050, kDenseSeconds = 0.100;
/// The full sound: more level for everything, and the middle of the picture (where the voice is) lifted part by part: a little
/// at the bottom of a voice, more in its body, most where the words are, and nothing above. No narrow hump, so no honk.
/// With everything else off, `kAloneExtraDb` more may stick out, so that no part of a loud song ends up under the song itself.
static const double kFullDb = 1.5, kFullExtraDb = 0.3, kAloneExtraDb = 0.7, kFullMiddleDb[PARTS] = {0.5, 1.5, 2.5, 3, 0};
/// It fades out from here to here, in decibels of the loudest part's peak, so that it lifts no hiss.
static const double kFullFromDb = -50, kFullWholeDb = -38;
static const double kNoticeSeconds = 0.010, kForgetSeconds = 0.300;
/// A switch glides with this time constant.
static const double kGlideSeconds = 0.030;

/// Both sides at once: as whole numbers, as they are added up; as numbers with a point, as they are heard.
typedef uint64_t Count __attribute__((vector_size(16)));
typedef int64_t Signed __attribute__((vector_size(16)));
typedef double Pair __attribute__((vector_size(16)));
typedef float Half __attribute__((vector_size(8)));

/// A low-pass that delays every frequency alike: three running averages in a row. It adds up whole numbers, so nothing is
/// rounded and the sums never drift, however long the music plays (they may wrap around on the way; the difference
/// that comes out does not).
typedef struct {
    uint32_t length, at, delay;
    double scale;
    Count sum[3];
    Count *past;                       // three samples per frame, one for each average
} LowPass;

/// The highest value of the last `span` groups: a queue in falling order, so its head is the highest.
typedef struct { uint32_t head, count; double *value; uint64_t *group; } Highest;

typedef struct {
    double momentDb, rideDb, release;  // turned down for a moment; for good; what is left of the first after a group
    Highest peak;
    uint32_t peakSpan;                 // in groups
    int64_t *change, *middle;          // the gain less one, and what the middle gets beyond it: averaged over the look-ahead
    int64_t changeSum, middleSum;
} Part;

#define ROUND 16                       // frames the rounding takes; at most twice its two averages
#define ROUND_RING 64                  // a power of two

/// Takes off what sticks out, as a gain that moves smoothly (the lowest of a few frames, averaged twice), never as a corner.
typedef struct {
    uint32_t span, wait;               // frames in each average; frames the measuring waits, so that the delay is ROUND
    double knee, room;
    Half sound[ROUND_RING];
    double needs[ROUND_RING];
    int64_t first[ROUND], second[ROUND], firstSum, secondSum;
    uint32_t at, firstAt, secondAt, quiet;
} Rounding;

struct BoomAmplifier {
    double fixed;                      // whole numbers per unit of sound
    double limit;                      // what the squares of the parts' peaks may add up to: the ceiling's square
    double rideDown, rideUp, notice, forget, glide, powerShare, denseShare;
    LowPass low[CUTS];
    uint32_t splitDelay, delay;        // frames until the parts are known; until the rounding
    uint32_t mask, at;
    Half *dry, *lowPast[CUTS];         // the sound and the low-passes, waiting
    uint32_t averageSpan, averageAt;   // the look-ahead, in groups
    uint32_t queueSize;
    uint32_t inGroup;
    uint64_t group;
    double highest[PARTS], energy, whole; // of the group being filled: each part's peak; the power and the peak of it all
    double from[PARTS], to[PARTS], middleFrom[PARTS], middleTo[PARTS]; // `change` and `middle` at both ends of this group
    Part parts[PARTS];
    double favourDb[PARTS], targetDb[PARTS]; // what each part may keep, gliding
    double soft, full, alone;          // 0 to 1, gliding: the character with the limiter off; the full sound; nothing but it
    double level, power, crest, dense; // the loudest part's peak; the power and the squared peaks; 0 to 1: how far it may be rounded
    Rounding rounding;
    uint32_t quietGroups, idleAfter;   // groups in a row that asked for nothing
    bool isSplitting;                  // the low-passes are running
    void *memory;
};

static double factor(double decibels) { return exp(decibels * 0.11512925464970228); }

static uint32_t groups(double seconds, double sampleRate) {
    uint32_t count = (uint32_t)lround(seconds * sampleRate / GROUP);
    return count > 0 ? count : 1;
}

/// The share of the way a value goes in one group, for a time constant.
static double share(double seconds, double sampleRate) { return 1 - exp(-GROUP / (seconds * sampleRate)); }

static uint32_t power_of_two_from(uint32_t value) {
    uint32_t result = 1;
    while (result < value) result <<= 1;
    return result;
}

BoomAmplifier *boom_amplifier_create(double sampleRate, double ceiling) {
    BoomAmplifier *a = calloc(1, sizeof(BoomAmplifier));
    if (!a) return NULL;
    a->limit = ceiling * ceiling;
    a->rideDown = share(kRideDownSeconds, sampleRate);
    a->rideUp = share(kRideUpSeconds, sampleRate);
    a->notice = share(kNoticeSeconds, sampleRate);
    a->forget = share(kForgetSeconds, sampleRate);
    a->glide = share(kGlideSeconds, sampleRate);
    a->powerShare = share(kPowerSeconds, sampleRate);
    a->denseShare = share(kDenseSeconds, sampleRate);
    Rounding *r = &a->rounding;
    long span = lround(kRoundSeconds * sampleRate / 2);
    r->span = span < 1 ? 1 : (span > ROUND / 2 ? ROUND / 2 : (uint32_t)span);
    r->wait = ROUND - 2 * (r->span - 1);
    r->knee = ceiling * kRoundTop * factor(-kRoundKneeDb);
    r->room = ceiling * kRoundTop - r->knee;
    r->quiet = 2 * ROUND;
    size_t frames = 0;
    for (int k = 0; k < CUTS; k++) {
        // Three averages of this length are 3 dB down at the cut. An odd length delays by a whole number of frames.
        uint32_t length = (uint32_t)lround(0.443 * sampleRate / (kCut[k] * 1.7320508075688772)) | 1;
        a->low[k].length = length;
        a->low[k].delay = 3 * (length - 1) / 2;
        if (a->low[k].delay > a->splitDelay) a->splitDelay = a->low[k].delay;
        frames += length;
    }
    // Room for sound sixty decibels over full scale in the largest sum.
    double largest = pow(a->low[0].length, 3);
    a->fixed = exp2(floor(62 - 10 - log2(largest)));
    for (int k = 0; k < CUTS; k++) a->low[k].scale = 1 / (a->fixed * pow(a->low[k].length, 3));

    a->averageSpan = groups(kLookAheadSeconds, sampleRate);
    uint32_t longest = 0;
    for (int b = 0; b < PARTS; b++) {
        uint32_t held = groups(kPeakSeconds[b], sampleRate);
        a->parts[b].peakSpan = held > a->averageSpan ? held : a->averageSpan + 1;
        if (a->parts[b].peakSpan > longest) longest = a->parts[b].peakSpan;
    }
    a->delay = a->splitDelay + (a->averageSpan + 1) * GROUP;
    a->idleAfter = a->averageSpan + 2;
    a->quietGroups = a->idleAfter;
    uint32_t size = power_of_two_from(a->delay + 1);
    a->mask = size - 1;
    a->queueSize = longest + 1;

    size_t bytes = sizeof(Count) * 3 * frames + sizeof(Half) * size * PARTS
        + PARTS * (a->queueSize * (sizeof(double) + sizeof(uint64_t)) + 2 * a->averageSpan * sizeof(int64_t));
    char *memory = a->memory = calloc(1, bytes);
    if (!memory) { free(a); return NULL; }
    for (int k = 0; k < CUTS; k++) { a->low[k].past = (Count *)(void *)memory; memory += sizeof(Count) * 3 * a->low[k].length; }
    a->dry = (Half *)(void *)memory; memory += sizeof(Half) * size;
    for (int k = 0; k < CUTS; k++) { a->lowPast[k] = (Half *)(void *)memory; memory += sizeof(Half) * size; }
    for (int b = 0; b < PARTS; b++) {
        Part *p = &a->parts[b];
        p->release = b == PARTS - 1 ? 1 - share(kTopReleaseSeconds, sampleRate) : 0;
        p->peak.value = (double *)(void *)memory; memory += sizeof(double) * a->queueSize;
        p->peak.group = (uint64_t *)(void *)memory; memory += sizeof(uint64_t) * a->queueSize;
        p->change = (int64_t *)(void *)memory; memory += sizeof(int64_t) * a->averageSpan;
        p->middle = (int64_t *)(void *)memory; memory += sizeof(int64_t) * a->averageSpan;
    }
    return a;
}

void boom_amplifier_destroy(BoomAmplifier *a) {
    if (!a) return;
    free(a->memory);
    free(a);
}

uint32_t boom_amplifier_latency(const BoomAmplifier *a) { return a->delay + ROUND; }

void boom_amplifier_shares(const BoomSound *sound, double sampleRate, double *favourDb) {
    double curve[PARTS * PLACES], of[PARTS] = {0}, mean = 0;
    boom_sound_response(sound, sampleRate, kPlaces, PARTS * PLACES, curve);
    for (int i = 0; i < PARTS * PLACES; i++) {
        of[i / PLACES] += curve[i] / PLACES;
        mean += curve[i] / (PARTS * PLACES);
    }
    for (int b = 0; b < PARTS; b++) favourDb[b] = kFavourDb[b] + kCurveShare * (of[b] - mean);
}

void boom_amplifier_aim(BoomAmplifier *a, const double *favourDb, bool atOnce) {
    for (int b = 0; b < PARTS; b++) {
        a->targetDb[b] = favourDb[b];
        if (atOnce) a->favourDb[b] = favourDb[b];
    }
}

/// The low-passes start from silence.
static void start_splitting(BoomAmplifier *a) {
    for (int k = 0; k < CUTS; k++) {
        memset(a->low[k].past, 0, sizeof(Count) * 3 * a->low[k].length);
        memset(a->low[k].sum, 0, sizeof a->low[k].sum);
        a->low[k].at = 0;
        memset(a->lowPast[k], 0, sizeof(Half) * (a->mask + 1));
    }
    a->isSplitting = true;
}

/// Nothing is turned down or lifted and nothing is about to be.
static void come_to_rest(BoomAmplifier *a) {
    for (int b = 0; b < PARTS; b++) {
        Part *p = &a->parts[b];
        p->momentDb = p->rideDb = 0;
        p->peak.count = 0;
        memset(p->change, 0, sizeof(int64_t) * a->averageSpan);
        memset(p->middle, 0, sizeof(int64_t) * a->averageSpan);
        p->changeSum = p->middleSum = 0;
        a->highest[b] = a->from[b] = a->to[b] = a->middleFrom[b] = a->middleTo[b] = 0;
    }
    a->energy = a->whole = a->level = a->power = a->crest = a->dense = 0;
    a->quietGroups = a->idleAfter;
}

void boom_amplifier_clear(BoomAmplifier *a) {
    memset(a->dry, 0, sizeof(Half) * (a->mask + 1));
    a->isSplitting = false;
    come_to_rest(a);
    Rounding *r = &a->rounding;
    memset(r->sound, 0, sizeof r->sound);
    memset(r->needs, 0, sizeof r->needs);
    memset(r->first, 0, sizeof r->first);
    memset(r->second, 0, sizeof r->second);
    r->firstSum = r->secondSum = 0;
    r->quiet = 2 * ROUND;
}

static inline Pair low_pass(LowPass *f, Count x) {
    Count *past = f->past + 3 * f->at;
    for (int i = 0; i < 3; i++) {
        f->sum[i] += x - past[i];
        past[i] = x;
        x = f->sum[i];
    }
    f->at = f->at + 1 == f->length ? 0 : f->at + 1;
    return __builtin_convertvector((Signed)x, Pair) * f->scale;
}

static double highest_of(Highest *q, double value, uint64_t group, uint32_t span, uint32_t size) {
    while (q->count > 0 && q->value[(q->head + q->count - 1) % size] <= value) q->count -= 1;
    uint32_t slot = (q->head + q->count) % size;
    q->value[slot] = value;
    q->group[slot] = group;
    q->count += 1;
    if (q->group[q->head] + span <= group) {
        q->head = (q->head + 1) % size;
        q->count -= 1;
    }
    return q->value[q->head];
}

/// The level all parts are poured down to so that they fit under the ceiling together: what is lower stays, what is higher
/// comes down to it. `peaks` are in shares of what each part may keep, `keeps`. Infinite when they fit as they are.
static double level_that_fits(const double *peaks, const double *keeps, double limit) {
    double squares[PARTS], weights[PARTS], total = 0, weight = 0;
    for (int b = 0; b < PARTS; b++) {
        double square = peaks[b] * peaks[b], own = keeps[b] * keeps[b];
        total += square * own;
        weight += own;
        int at = b;
        while (at > 0 && squares[at - 1] > square) { squares[at] = squares[at - 1]; weights[at] = weights[at - 1]; at -= 1; }
        squares[at] = square;
        weights[at] = own;
    }
    if (total <= limit) return INFINITY;
    for (int b = 0; b < PARTS; b++) {
        if (squares[b] * weight > limit) return sqrt(limit / weight);
        limit -= squares[b] * weights[b];
        weight -= weights[b];
    }
    return INFINITY;
}

static double toward(double value, double target, double share) {
    value += (target - value) * share;
    return fabs(value - target) < 1e-4 ? target : value;
}

/// How far the sound may be rounded: peaks that stand out may, steady tones may not.
static double density(BoomAmplifier *a) {
    a->power += (a->energy / GROUP - a->power) * a->powerShare;
    a->crest = fmax(a->whole * a->whole, a->crest * (1 - a->powerShare));
    a->energy = a->whole = 0;
    if (a->power < 1e-12) { a->power = a->crest = 0; a->dense = 0; return 0; }
    double over = 10 * log10(a->crest / a->power + 1e-9);
    double wanted = fmin(fmax((over - kTonalDb) / (kDenseDb - kTonalDb), 0), 1);
    a->dense = toward(a->dense, wanted, a->denseShare);
    return a->dense;
}

/// A group is full: what the gain of each part is to be at the end of the next one.
static void work_out_levels(BoomAmplifier *a, BoomAmplifierMode mode, bool full, double boostDb) {
    const bool isOn = mode != BoomAmplifierOff;
    a->group += 1;
    if (isOn) a->soft = toward(a->soft, mode == BoomAmplifierSoft, a->glide);
    a->full = toward(a->full, full, a->glide);
    a->alone = toward(a->alone, mode == BoomAmplifierAlone, a->glide);

    double peaks[PARTS], loudest = 0;
    for (int b = 0; b < PARTS; b++) {
        loudest = fmax(loudest, a->highest[b]);
        peaks[b] = highest_of(&a->parts[b].peak, isOn ? a->highest[b] : 0, a->group, a->parts[b].peakSpan, a->queueSize);
        a->highest[b] = 0;
    }
    a->level += (loudest - a->level) * (loudest > a->level ? a->notice : a->forget);
    if (a->level < 1e-9) a->level = 0;
    const double dense = density(a);

    double all = 1, middle[PARTS] = {1, 1, 1, 1, 1};
    if (a->full > 0 && a->level > 0) {
        double amount = a->full * fmin(fmax((20 * log10(a->level) - kFullFromDb) / (kFullWholeDb - kFullFromDb), 0), 1);
        if (amount > 0) {
            all = factor(kFullDb * amount);
            for (int b = 0; b < PARTS; b++) middle[b] = factor(kFullMiddleDb[b] * amount);
        }
    }
    double keeps[PARTS];
    for (int b = 0; b < PARTS; b++) {
        a->favourDb[b] = toward(a->favourDb[b], a->targetDb[b], a->glide);
        keeps[b] = factor(a->favourDb[b]);
        peaks[b] *= all * middle[b] / keeps[b];
    }
    const double boost = fmax(boostDb, 0), hard = kExtraDb + (kExtraPerBoostDb + kExtraPerSquareDb * boost) * boost;
    const double soft = kSoftExtraDb + (kSoftExtraPerBoostDb + kSoftExtraPerSquareDb * boost) * boost;
    const double extra = hard + (soft - hard) * a->soft + (kFullExtraDb + kAloneExtraDb * a->alone) * a->full;
    const double level = level_that_fits(peaks, keeps, a->limit * factor(2 * (extra > 0 ? extra * dense : extra)));
    const double rideDown = a->rideDown * (1 + (kSoftRide - 1) * a->soft), rideUp = isOn ? a->rideUp : a->glide;
    bool isQuiet = true;
    for (int b = 0; b < PARTS; b++) {
        Part *p = &a->parts[b];
        double needed = peaks[b] > level ? 20 * log10(peaks[b] / level) : 0;
        double moment = p->momentDb * p->release;
        if (moment < 1e-3) moment = 0;
        if (needed > moment) moment = needed;
        p->momentDb = moment;
        p->rideDb += (moment - p->rideDb) * (moment > p->rideDb ? rideDown : rideUp);
        if (moment == 0 && p->rideDb < 1e-3) p->rideDb = 0;
        double reduction = fmax(moment, kRideShare * p->rideDb);
        double gain = reduction > 0 ? all * factor(-reduction) : all;
        double change = gain - 1, more = gain * (middle[b] - 1);
        if (change != 0 || more != 0) isQuiet = false;
        // Added up as whole numbers, for the same reason as in the low-pass.
        int64_t wholeChange = (int64_t)(0x1p40 * change), wholeMore = (int64_t)(0x1p40 * more);
        p->changeSum += wholeChange - p->change[a->averageAt];
        p->change[a->averageAt] = wholeChange;
        p->middleSum += wholeMore - p->middle[a->averageAt];
        p->middle[a->averageAt] = wholeMore;
        a->from[b] = a->to[b];
        a->to[b] = (double)p->changeSum * 0x1p-40 / a->averageSpan;
        a->middleFrom[b] = a->middleTo[b];
        a->middleTo[b] = (double)p->middleSum * 0x1p-40 / a->averageSpan;
    }
    a->averageAt = a->averageAt + 1 == a->averageSpan ? 0 : a->averageAt + 1;
    if (!isQuiet) a->quietGroups = 0;
    else if (a->quietGroups < a->idleAfter) a->quietGroups += 1;
}

/// The rounding, in place, ROUND frames later. Returns the most it takes off, as a share.
static double round_peaks(Rounding *r, float *left, float *right, uint32_t frames, double dense) {
    const uint32_t mask = ROUND_RING - 1, span = r->span, window = 2 * span - 1;
    double most = 0;
    for (uint32_t n = 0; n < frames; n++) {
        const uint32_t at = r->at;
        r->at = (at + 1) & mask;
        r->sound[at] = (Half){left[n], right[n]};
        const Half measured = r->sound[(at - r->wait) & mask];
        const double peak = fmaxf(fabsf(measured[0]), fabsf(measured[1]));
        double need = 0;
        if (peak > r->knee && dense > 0) need = dense * (1 - (r->knee + r->room * tanh((peak - r->knee) / r->room)) / peak);
        r->needs[at] = need;
        r->quiet = need > 0 ? 0 : r->quiet + (r->quiet < 2 * ROUND);
        Half out = r->sound[(at - ROUND) & mask];
        if (r->quiet < 2 * ROUND) {
            double held = 0;
            for (uint32_t back = 0; back < window; back++) held = fmax(held, r->needs[(at - back) & mask]);
            int64_t whole = (int64_t)(0x1p40 * held);
            r->firstSum += whole - r->first[r->firstAt];
            r->first[r->firstAt] = whole;
            r->firstAt = r->firstAt + 1 == span ? 0 : r->firstAt + 1;
            r->secondSum += r->firstSum - r->second[r->secondAt];
            r->second[r->secondAt] = r->firstSum;
            r->secondAt = r->secondAt + 1 == span ? 0 : r->secondAt + 1;
            const double missing = (double)r->secondSum * 0x1p-40 / (span * span);
            if (missing > most) most = missing;
            out *= (float)(1 - missing);
        }
        left[n] = out[0];
        right[n] = out[1];
    }
    return most;
}

/// What a reduction to `1 - share` comes to in decibels.
static double decibels_off(double share) { return share > 0 ? -20 * log10(fmax(1 - share, 1e-6)) : 0; }

/// Per side: the first where the mask is set, else the second.
static inline Pair pick(Signed mask, Pair a, Pair b) { return (Pair)((mask & (Signed)a) | (~mask & (Signed)b)); }
static inline Pair higher(Pair a, Pair b) { return pick(a > b, a, b); }
static inline Pair magnitude(Pair x) { return (Pair)((Signed)x & INT64_MAX); }

double boom_amplifier_process(
    BoomAmplifier *a, float *left, float *right, uint32_t frames, BoomAmplifierMode mode, bool full, double boostDb) {
    const uint32_t mask = a->mask;
    if (a->group == 0) {
        // Nothing has been heard yet, so there is nothing to glide from.
        a->soft = mode == BoomAmplifierSoft;
        a->full = full;
        a->alone = mode == BoomAmplifierAlone;
    }
    if (mode == BoomAmplifierOff && !full && a->full == 0 && a->quietGroups >= a->idleAfter) {
        // Only the delay.
        a->isSplitting = false;
        for (uint32_t n = 0; n < frames; n++) {
            a->dry[a->at] = (Half){left[n], right[n]};
            Half out = a->dry[(a->at - a->delay) & mask];
            a->at = (a->at + 1) & mask;
            left[n] = out[0];
            right[n] = out[1];
        }
        a->dense = 0;
        return decibels_off(round_peaks(&a->rounding, left, right, frames, 0));
    }
    if (!a->isSplitting) start_splitting(a);

    const Pair fixed = {a->fixed, a->fixed}, lowest = {-1000, -1000};
    double most = 0;
    for (uint32_t done = 0; done < frames;) {
        uint32_t count = GROUP - a->inGroup;
        if (count > frames - done) count = frames - done;
        const bool changes = a->quietGroups < a->idleAfter;
        // out = dry + what changes in each part, with the parts written as differences of the low-passes.
        double share[PARTS], by[PARTS], middle[PARTS], middleBy[PARTS];
        for (int b = 0; b < PARTS; b++) {
            const bool isLast = b + 1 == PARTS;
            double start = a->from[b] - (isLast ? 0 : a->from[b + 1]), end = a->to[b] - (isLast ? 0 : a->to[b + 1]);
            by[b] = (end - start) / GROUP;
            share[b] = start + by[b] * a->inGroup;
            start = a->middleFrom[b] - (isLast ? 0 : a->middleFrom[b + 1]);
            end = a->middleTo[b] - (isLast ? 0 : a->middleTo[b + 1]);
            middleBy[b] = (end - start) / GROUP;
            middle[b] = start + middleBy[b] * a->inGroup;
            if (-a->to[b] > most) most = -a->to[b];
        }
        Pair energy = {0, 0}, tallest = {0, 0};
        Pair highest[PARTS];
        for (int b = 0; b < PARTS; b++) highest[b] = (Pair){0, 0};
        for (uint32_t n = done; n < done + count; n++) {
            const uint32_t at = a->at;
            a->at = (at + 1) & mask;
            const Half in = {left[n], right[n]};
            a->dry[at] = in;
            Pair wide = __builtin_convertvector(in, Pair);
            // Beyond sixty decibels over full scale the parts are not true any more; the sum of them still is.
            Pair bounded = -higher(-higher(wide, lowest), lowest);
            Count whole = (Count)__builtin_convertvector(bounded * fixed, Signed);
            Pair below = {0, 0};
            for (int k = 0; k < CUTS; k++) {
                a->lowPast[k][at] = __builtin_convertvector(low_pass(&a->low[k], whole), Half);
                Pair low = __builtin_convertvector(a->lowPast[k][(at - (a->splitDelay - a->low[k].delay)) & mask], Pair);
                highest[k] = higher(magnitude(low - below), highest[k]);
                below = low;
            }
            Pair known = __builtin_convertvector(a->dry[(at - a->splitDelay) & mask], Pair);
            energy += known * known;
            tallest = higher(magnitude(known), tallest);
            Pair rest = known - below;
            highest[CUTS] = higher(magnitude(rest), highest[CUTS]);

            Half out = a->dry[(at - a->delay) & mask];
            if (changes) {
                Pair dry = __builtin_convertvector(out, Pair), sum = dry, centre = {0, 0};
                for (int k = 0; k < PARTS; k++) {
                    Pair low = k == CUTS ? dry
                        : __builtin_convertvector(a->lowPast[k][(at - (a->delay - a->low[k].delay)) & mask], Pair);
                    share[k] += by[k];
                    middle[k] += middleBy[k];
                    sum += share[k] * low;
                    centre += middle[k] * low;
                }
                out = __builtin_convertvector(sum + 0.5 * (centre[0] + centre[1]), Half);
            }
            left[n] = out[0];
            right[n] = out[1];
        }
        for (int b = 0; b < PARTS; b++) a->highest[b] = fmax(a->highest[b], fmax(highest[b][0], highest[b][1]));
        a->energy += fmax(energy[0], energy[1]);
        a->whole = fmax(a->whole, fmax(tallest[0], tallest[1]));
        a->inGroup += count;
        done += count;
        if (a->inGroup == GROUP) {
            a->inGroup = 0;
            work_out_levels(a, mode, full, boostDb);
        }
    }
    return decibels_off(most) + decibels_off(round_peaks(&a->rounding, left, right, frames, a->dense));
}
