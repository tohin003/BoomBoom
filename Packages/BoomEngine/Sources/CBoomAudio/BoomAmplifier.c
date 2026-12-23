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
static const double kFavourDb[PARTS] = {3.7, 0.9, 1.7, 3.5, -1.4};
/// How far those shares follow the listener's curve, where it differs from its own mean over the parts.
static const double kCurveShare = 0.9;
/// Where the curve is read for each part, in hertz.
#define PLACES 3
static const double kPlaces[PARTS * PLACES] = {35, 60, 100, 150, 220, 330, 500, 750, 1100, 1600, 2300, 3400, 5000, 8000, 12500};
/// The level of each part is ridden: what its peaks need on average is taken away for good, over this long. A peak that needs
/// more is turned down for its own moment only. That keeps the sound dense and the voice in its place.
static const double kRideDownSeconds = 0.15, kRideUpSeconds = 1.2, kRideShare = 1.05;
/// After a peak a part comes back with this time constant. Without one the gain follows the wave itself and the words come
/// out rough.
static const double kReleaseSeconds[PARTS] = {0.050, 0.050, 0.200, 0.200, 0.200};
/// The bass goes further down for a single peak than it must, so that a kick makes its own room and does not take the voice's.
static const double kMomentShare[PARTS] = {1.35, 1.35, 1, 1, 1};
/// This much of a single peak the parts above leave to the rounding and the limiter; what they need on average is ridden in full.
static const double kStandsDb[PARTS] = {0, 0, 4.5, 4.5, 4.5};
/// How much more than fits the parts may add up to, and how much more for every decibel of boost: the rounding and the limiter
/// take it off again, and the sound gets denser. A song that came loud has no room left near the top of the boost; there the
/// sound stays as loud as it can be clean.
static const double kExtraDb = 2.2, kExtraPerBoostDb = 0.23, kExtraPerSquareDb = 0;
/// The same with the limiter switched off: the level is ridden later, so a drum's start gets through and is rounded instead.
static const double kSoftExtraDb = 3.2, kSoftExtraPerBoostDb = 0.23, kSoftExtraPerSquareDb = 0;
static const double kSoftRide = 0.6;
/// The rounding cuts what stands over this share of the ceiling. What it changes is noise, so it is shaped by frequency until the
/// sound itself hides it, and what does not fit is left to the limiter. A sound hides noise this far under it in the same band
/// of the ear, a little less far down in the higher ones, and less by so much for every band above and below.
static const double kRoundTop = 0.98, kHidesDb = 13.3, kHidesPerBandDb = 6.0 / 23, kAboveDb = 10, kBelowDb = 25;
/// A piece is too short to see the gaps between steady tones, so a longer stretch of what went before is looked at too, and may
/// allow this many times what it hides. Where the piece alone promises more than `kDoubtful` times as much, it is wrong: there
/// the rounding holds back, by this power of the rest.
static const float kPastAllows = 1.5f, kDoubtful = 6, kHoldsBack = 5;
/// Cutting and shaping undo a little of each other, so they take turns; the last turns only shape. Each cut goes a bit too far.
enum { kTurns = 6, kLastTurns = 2 };
static const float kPush = 1.4f;
/// Steady tones stand 3 dB over their own power and cannot be made denser without being heard. Between these two it sets in.
static const double kTonalDb = 3.4, kDenseDb = 4.6;
static const double kPowerSeconds = 0.050, kDenseSeconds = 0.100;
/// The full sound: more level for everything, and the middle of the picture (where the voice is) lifted part by part: a little
/// at the bottom of a voice, more in its body, most where the words are, and nothing above. No narrow hump, so no honk.
/// With everything else off, `kAloneExtraDb` more may stick out, so that no part of a loud song ends up under the song itself.
static const double kFullDb = 1.5, kFullExtraDb = 0.3, kAloneExtraDb = 1.7, kFullMiddleDb[PARTS] = {0.5, 1.5, 2.5, 3, 0};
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
    double momentDb, rideDb;           // turned down for a moment; for good
    Highest peak;
    uint32_t peakSpan;                 // in groups
    int64_t *change, *middle;          // the gain less one, and what the middle gets beyond it: averaged over the look-ahead
    int64_t changeSum, middleSum;
} Part;

#define ROUND 512                      // frames in one piece the rounding works on, which is also its delay; a power of two
#define HALF_ROUND (ROUND / 2)         // the pieces overlap by half
#define PAST 2048                      // frames of the longer look, which ends with the piece; a power of two
#define PAST_FALLS 384                 // its weight falls over the last of them
#define EARS 26                        // bands of the ear

typedef float Piece[2][ROUND];         // the two sides; as a spectrum, that of left + i right: its real and imaginary parts

/// Takes off what sticks out, shaped so that the sound itself hides what that changes.
typedef struct {
    float top;
    float weight[ROUND], cut[ROUND], ends[ROUND], pastWeight[PAST], cosine[PAST], sine[PAST];
    uint16_t swapped[PAST];
    uint32_t bands;                    // as many of the ear's as the spectrum tells apart
    uint16_t from[EARS + 1], pastFrom[EARS + 1];
    float hides[EARS][EARS];           // how much noise in one band the power in another hides
    float in[2][ROUND], past[2][PAST]; // the piece: its older half, then the newer
    float carried[2][HALF_ROUND], out[2][HALF_ROUND]; // what the last piece changes in this one's older half; what is finished
    float real[PAST], imaginary[PAST]; // room to work in
    uint32_t at;
    bool isCarrying;
    double took;                       // the share the last piece took off its highest peak
} Rounding;

struct BoomAmplifier {
    double fixed;                      // whole numbers per unit of sound
    double limit;                      // what the squares of the parts' peaks may add up to: the ceiling's square
    double release[PARTS], rideDown, rideUp, notice, forget, glide, powerShare, denseShare;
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
    uint32_t filling;                  // frames until they know all they need of a sound that was already playing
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

static void prepare_rounding(Rounding *r, double top, double sampleRate) {
    // Zwicker's bands, in hertz.
    static const double kEdges[EARS] = {0, 100, 200, 300, 400, 510, 630, 770, 920, 1080, 1270, 1480, 1720, 2000, 2320, 2700, 3150,
                                        3700, 4400, 5300, 6400, 7700, 9500, 12000, 15500, 20000};
    r->top = (float)top;
    for (uint32_t i = 0; i < ROUND; i++) {
        const double toEnd = fmin(i + 0.5, ROUND - i - 0.5) / ROUND, rises = pow(sin(M_PI / 2 * fmin(1, 4 * toEnd)), 2);
        r->weight[i] = (float)(0.5 - 0.5 * cos(2 * M_PI * i / ROUND));
        // In the older half the last piece has done its share already.
        r->cut[i] = i < HALF_ROUND ? (float)rises : r->weight[i];
        r->ends[i] = (float)(rises / ROUND);
    }
    for (uint32_t i = 0; i < PAST; i++) {
        const uint32_t rising = PAST - PAST_FALLS;
        r->pastWeight[i] = (float)pow(i < rising ? sin(M_PI / 2 * i / rising) : cos(M_PI / 2 * (i - rising) / PAST_FALLS), 2);
        uint32_t back = 0;
        for (uint32_t bit = 1, high = PAST / 2; high > 0; bit <<= 1, high >>= 1) if (i & bit) back |= high;
        r->swapped[i] = (uint16_t)back;
    }
    for (uint32_t half = 1; half < PAST; half <<= 1) {
        for (uint32_t k = 0; k < half; k++) {
            r->cosine[half + k] = (float)cos(M_PI * k / half);
            r->sine[half + k] = (float)-sin(M_PI * k / half);
        }
    }
    double place[EARS];
    uint32_t last = 0;
    for (int b = 0; b < EARS && last <= HALF_ROUND; b++) {
        uint32_t next = HALF_ROUND + 1;
        if (b + 1 < EARS) next = (uint32_t)fmin(fmax(lround(kEdges[b + 1] / sampleRate * ROUND), 1), next);
        if (next <= last) continue;
        r->from[r->bands] = (uint16_t)last;
        r->pastFrom[r->bands] = (uint16_t)lround(kEdges[b] / sampleRate * PAST);
        place[r->bands++] = b;
        last = next;
    }
    r->from[r->bands] = HALF_ROUND + 1;
    r->pastFrom[r->bands] = PAST / 2 + 1;
    for (uint32_t b = 0; b < r->bands; b++) {
        for (uint32_t by = 0; by < r->bands; by++) {
            const double away = place[b] - place[by];
            // Above 20 kHz nothing is changed: there the limiter could not see the peaks that makes.
            r->hides[b][by] = place[b] == EARS - 1 ? 0 : (float)pow(10, -(kHidesDb + kHidesPerBandDb * place[b] + (away > 0 ? kAboveDb : -kBelowDb) * away) / 10);
        }
    }
}

BoomAmplifier *boom_amplifier_create(double sampleRate, double ceiling) {
    BoomAmplifier *a = calloc(1, sizeof(BoomAmplifier));
    if (!a) return NULL;
    a->limit = ceiling * ceiling;
    for (int b = 0; b < PARTS; b++) a->release[b] = 1 - share(kReleaseSeconds[b], sampleRate);
    a->rideDown = share(kRideDownSeconds, sampleRate);
    a->rideUp = share(kRideUpSeconds, sampleRate);
    a->notice = share(kNoticeSeconds, sampleRate);
    a->forget = share(kForgetSeconds, sampleRate);
    a->glide = share(kGlideSeconds, sampleRate);
    a->powerShare = share(kPowerSeconds, sampleRate);
    a->denseShare = share(kDenseSeconds, sampleRate);
    prepare_rounding(&a->rounding, ceiling * kRoundTop, sampleRate);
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
    // In the middle of a song they are wrong until they are full, and whatever they did before that would click.
    a->filling = 0;
    for (uint32_t i = 0; i <= a->mask && a->filling == 0; i++) {
        if (a->dry[i][0] != 0 || a->dry[i][1] != 0) a->filling = 3 * a->low[0].length + a->delay - a->splitDelay;
    }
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
    memset(r->in, 0, sizeof r->in);
    memset(r->past, 0, sizeof r->past);
    memset(r->out, 0, sizeof r->out);
    r->at = 0;
    r->isCarrying = false;
    r->took = 0;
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

/// How much denser the sound may be made: where peaks stand out it may, steady tones may not.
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
        double moment = p->momentDb * a->release[b];
        if (moment < 1e-3) moment = 0;
        if (needed > moment) moment = needed;
        p->momentDb = moment;
        p->rideDb += (moment - p->rideDb) * (moment > p->rideDb ? rideDown : rideUp);
        if (moment == 0 && p->rideDb < 1e-3) p->rideDb = 0;
        double reduction = fmax(kMomentShare[b] * moment - kStandsDb[b], kRideShare * p->rideDb);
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

/// The spectrum, in place. With the two parts handed in swapped it goes back, `size` times too large.
static void transform(const Rounding *r, float *restrict real, float *restrict imaginary, uint32_t size) {
    for (uint32_t i = 0; i < size; i++) {
        const uint32_t j = r->swapped[i] / (PAST / size);
        if (i >= j) continue;
        const float a = real[i], b = imaginary[i];
        real[i] = real[j];
        imaginary[i] = imaginary[j];
        real[j] = a;
        imaginary[j] = b;
    }
    for (uint32_t half = 1; half < size; half <<= 1) {
        const float *restrict c = r->cosine + half, *restrict s = r->sine + half;
        for (uint32_t start = 0; start < size; start += 2 * half) {
            float *restrict ar = real + start, *restrict ai = imaginary + start, *restrict br = ar + half, *restrict bi = ai + half;
            for (uint32_t k = 0; k < half; k++) {
                const float tr = br[k] * c[k] - bi[k] * s[k], ti = br[k] * s[k] + bi[k] * c[k];
                br[k] = ar[k] - tr;
                bi[k] = ai[k] - ti;
                ar[k] += tr;
                ai[k] += ti;
            }
        }
    }
}

/// Each side's power in the ear's bands, from a spectrum of left + i right.
static void powers(const Rounding *r, const float *real, const float *imaginary, uint32_t size, float power[2][EARS]) {
    const uint16_t *from = size == PAST ? r->pastFrom : r->from;
    for (uint32_t b = 0; b < r->bands; b++) {
        float left = 0, right = 0;
        for (uint32_t k = from[b]; k < from[b + 1]; k++) {
            const uint32_t m = (size - k) & (size - 1);
            const float lr = real[k] + real[m], li = imaginary[k] - imaginary[m];
            const float rr = imaginary[k] + imaginary[m], ri = real[m] - real[k];
            left += lr * lr + li * li;
            right += rr * rr + ri * ri;
        }
        power[0][b] = left;
        power[1][b] = right;
    }
}

/// How much noise the piece hides in each band, on each side.
static void hidden_noise(Rounding *r, float room[2][EARS]) {
    float now[2][EARS], past[2][EARS];
    for (uint32_t i = 0; i < ROUND; i++) {
        r->real[i] = r->in[0][i] * r->weight[i];
        r->imaginary[i] = r->in[1][i] * r->weight[i];
    }
    transform(r, r->real, r->imaginary, ROUND);
    powers(r, r->real, r->imaginary, ROUND, now);
    for (uint32_t i = 0; i < PAST; i++) {
        r->real[i] = r->past[0][i] * r->pastWeight[i];
        r->imaginary[i] = r->past[1][i] * r->pastWeight[i];
    }
    transform(r, r->real, r->imaginary, PAST);
    powers(r, r->real, r->imaginary, PAST, past);
    for (int c = 0; c < 2; c++) {
        float allNow = 0, allPast = 1e-9f, doubt = 0;
        for (uint32_t b = 0; b < r->bands; b++) {
            allNow += now[c][b];
            allPast += past[c][b];
        }
        for (uint32_t b = 0; b < r->bands; b++) {
            float byNow = 0, byPast = 0;
            for (uint32_t by = 0; by < r->bands; by++) {
                byNow += r->hides[b][by] * now[c][by];
                byPast += r->hides[b][by] * past[c][by];
            }
            // A drum that has just begun is as loud in the longer look as it is now.
            byPast *= allNow / allPast;
            if (byPast > 0) doubt = fmaxf(doubt, byNow / byPast);
            room[c][b] = fminf(byNow, kPastAllows * byPast);
        }
        if (doubt <= kDoubtful) continue;
        const float less = powf(doubt / kDoubtful, -kHoldsBack);
        for (uint32_t b = 0; b < r->bands; b++) room[c][b] *= less;
    }
}

/// Shapes a change so that it stays under `room` in every band.
static void shape(const Rounding *r, Piece change, float room[2][EARS]) {
    float power[2][EARS];
    transform(r, change[0], change[1], ROUND);
    powers(r, change[0], change[1], ROUND, power);
    for (uint32_t b = 0; b < r->bands; b++) {
        const float left = power[0][b] > room[0][b] ? sqrtf(room[0][b] / power[0][b]) : 1;
        const float right = power[1][b] > room[1][b] ? sqrtf(room[1][b] / power[1][b]) : 1;
        const float same = (left + right) / 2, other = (left - right) / 2;
        for (uint32_t k = r->from[b]; k < r->from[b + 1]; k++) {
            const uint32_t m = (ROUND - k) & (ROUND - 1);
            const float kr = change[0][k], ki = change[1][k], mr = change[0][m], mi = change[1][m];
            change[0][k] = same * kr + other * mr;
            change[1][k] = same * ki - other * mi;
            change[0][m] = same * mr + other * kr;
            change[1][m] = same * mi - other * ki;
        }
    }
    transform(r, change[1], change[0], ROUND);
    for (int c = 0; c < 2; c++) for (uint32_t i = 0; i < ROUND; i++) change[c][i] *= r->ends[i];
}

/// What to add to the piece so that its peaks come down; less of it where the sound is not dense.
static void work_out_change(Rounding *r, Piece change, float dense) {
    float room[2][EARS], power[2][EARS], over = 0;
    hidden_noise(r, room);
    memset(change, 0, sizeof(Piece));
    for (int turn = 0; turn < kTurns; turn++) {
        for (int c = 0; c < 2 && turn < kTurns - kLastTurns; c++) {
            for (uint32_t i = 0; i < ROUND; i++) {
                const float is = r->in[c][i] + change[c][i];
                change[c][i] += kPush * (fminf(fmaxf(is, -r->top), r->top) - is) * r->cut[i];
            }
        }
        shape(r, change, room);
    }
    // Bringing its ends to nothing has spread the change a little again: where that is too much, all of it is turned down.
    memcpy(r->real, change[0], sizeof change[0]);
    memcpy(r->imaginary, change[1], sizeof change[1]);
    transform(r, r->real, r->imaginary, ROUND);
    powers(r, r->real, r->imaginary, ROUND, power);
    for (int c = 0; c < 2; c++) for (uint32_t b = 0; b < r->bands; b++) {
        if (room[c][b] > 0) over = fmaxf(over, power[c][b] / room[c][b]);
    }
    const float share = over > 1 ? dense / sqrtf(over) : dense;
    for (int c = 0; c < 2 && share < 1; c++) for (uint32_t i = 0; i < ROUND; i++) change[c][i] *= share;
}

/// Half a piece has come in: finishes the older half.
static void round_piece(Rounding *r, float dense) {
    const size_t half = HALF_ROUND * sizeof(float);
    float was = 0, peak = 0, is = 0;
    for (int c = 0; c < 2; c++) {
        memmove(r->past[c], r->past[c] + HALF_ROUND, sizeof r->past[c] - half);
        memcpy(r->past[c] + PAST - HALF_ROUND, r->in[c] + HALF_ROUND, half);
        for (uint32_t i = 0; i < HALF_ROUND; i++) was = fmaxf(was, fabsf(r->in[c][i]));
        for (uint32_t i = 0; i < HALF_ROUND && r->isCarrying; i++) r->in[c][i] += r->carried[c][i];
        for (uint32_t i = 0; i < ROUND; i++) peak = fmaxf(peak, fabsf(r->in[c][i]));
    }
    r->isCarrying = dense > 0 && peak > r->top;
    Piece change;
    if (r->isCarrying) work_out_change(r, change, dense);
    for (int c = 0; c < 2; c++) {
        memcpy(r->out[c], r->in[c], half);
        if (r->isCarrying) {
            for (uint32_t i = 0; i < HALF_ROUND; i++) r->out[c][i] += change[c][i];
            memcpy(r->carried[c], change[c] + HALF_ROUND, half);
        }
        for (uint32_t i = 0; i < HALF_ROUND; i++) is = fmaxf(is, fabsf(r->out[c][i]));
        memcpy(r->in[c], r->in[c] + HALF_ROUND, half);
    }
    r->took = is < was ? 1 - is / was : 0;
}

/// The rounding, in place, ROUND frames later. Returns the share it takes off the highest peak.
static double round_peaks(Rounding *r, float *left, float *right, uint32_t frames, double dense) {
    for (uint32_t n = 0; n < frames; n++) {
        r->in[0][HALF_ROUND + r->at] = left[n];
        r->in[1][HALF_ROUND + r->at] = right[n];
        left[n] = r->out[0][r->at];
        right[n] = r->out[1][r->at];
        if (++r->at < HALF_ROUND) continue;
        r->at = 0;
        // Only held notes must not be rounded; everything between them and a full band may.
        round_piece(r, (float)fmin(1, 3 * dense));
    }
    return r->took;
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
        a->group += 1;                 // something has been heard: from now on there is something to glide from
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
            a->filling -= a->filling < GROUP ? a->filling : GROUP;
            if (a->filling > 0) work_out_levels(a, BoomAmplifierOff, false, 0);
            else work_out_levels(a, mode, full, boostDb);
        }
    }
    return decibels_off(most) + decibels_off(round_peaks(&a->rounding, left, right, frames, a->dense));
}
