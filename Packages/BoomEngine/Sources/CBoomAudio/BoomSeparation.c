#include "BoomSeparation.h"
#include "BoomSeparationFilters.h"

#include <math.h>
#include <stdatomic.h>
#include <stdlib.h>
#include <string.h>

// A loud song is pressed against the ceiling, and whatever turns the phase of its sides makes new peaks, for which the amplifier
// would turn the whole song down (0.6 dB, measured). So the filter gives way where it would raise the song's peaks by more
// than kOverPeak: it is down within kYieldSeconds and comes back over kReturnSeconds.
static const double kOverPeak = 1.13, kPeakSeconds = 0.015, kYieldSeconds = 0.0006, kReturnSeconds = 0.2;

struct BoomSeparation {
    _Atomic float wantedAmount, wantedDegrees;

    // The audio thread's.
    bool started;
    double amount, degrees;
    double peak, share;                // the song's own peaks, falling slowly; how much of the filter they leave, 0 ... 1
    double peakFall, yield, comeBack;
    uint32_t ahead, taps;              // frames every sample is held; the filters' length at this rate, a multiple of 4
    uint32_t size, at;                 // of the rings: a power of two
    double *heldLeft, *heldRight;
    float *sides;                      // half the difference of the sides, twice over, so the newest stretch is in one piece
    // Newest sample last, as `sides` is read: one filter per angle, then the one in use and the one before it.
    float *filters, *now, *before;
};

/// The filters for this rate, read off the band-limited wave through their taps at 48 kHz.
static void make_filters(BoomSeparation *s, double sampleRate) {
    const double pi = 3.14159265358979323846, reach = 24;
    const double step = SEPARATION_RATE / sampleRate, band = step > 1 ? 1 / step : 1;
    for (int angle = 0; angle < SEPARATION_ANGLES; angle++) {
        float *filter = s->filters + angle * s->taps;
        for (uint32_t tap = 0; tap < s->taps; tap++) {
            const double place = ((double)tap - s->ahead) * step + SEPARATION_AHEAD;
            double sum = 0;
            for (int from = 0; from < SEPARATION_TAPS; from++) {
                const double x = (place - from) * band;
                if (fabs(x) >= reach) continue;
                const double wave = fabs(x) < 1e-9 ? 1 : sin(pi * x) / (pi * x) * (0.5 + 0.5 * cos(pi * x / reach));
                sum += kFilters[angle][from] * wave * band;
            }
            filter[s->taps - 1 - tap] = (float)(sum * step);
        }
    }
}

/// The filter for an angle between the ones there are.
static void mix(const BoomSeparation *s, double degrees, float *result) {
    int first = 0;
    while (first < SEPARATION_ANGLES - 2 && degrees >= kAngles[first + 1]) first++;
    const float share = (float)((degrees - kAngles[first]) / (kAngles[first + 1] - kAngles[first]));
    const float *a = s->filters + first * s->taps, *b = a + s->taps;
    for (uint32_t tap = 0; tap < s->taps; tap++) result[tap] = a[tap] + (b[tap] - a[tap]) * share;
}

BoomSeparation *boom_separation_create(double sampleRate) {
    BoomSeparation *s = calloc(1, sizeof(BoomSeparation));
    if (!s) return NULL;
    s->ahead = (uint32_t)ceil(SEPARATION_AHEAD * sampleRate / SEPARATION_RATE);
    s->taps = ((uint32_t)ceil(SEPARATION_TAPS * sampleRate / SEPARATION_RATE) + 4) & ~3u;
    s->size = 1;
    while (s->size < s->taps) s->size <<= 1;
    s->heldLeft = calloc(s->size, sizeof(double));
    s->heldRight = calloc(s->size, sizeof(double));
    s->sides = calloc(2 * (size_t)s->size, sizeof(float));
    s->filters = calloc((SEPARATION_ANGLES + 2) * (size_t)s->taps, sizeof(float));
    if (!s->heldLeft || !s->heldRight || !s->sides || !s->filters) {
        boom_separation_destroy(s);
        return NULL;
    }
    s->now = s->filters + SEPARATION_ANGLES * s->taps;
    s->before = s->now + s->taps;
    s->share = 1;
    s->peakFall = exp(-1 / (kPeakSeconds * sampleRate));
    s->yield = 1 - exp(-1 / (kYieldSeconds * sampleRate));
    s->comeBack = 1 - exp(-1 / (kReturnSeconds * sampleRate));
    make_filters(s, sampleRate);
    atomic_store(&s->wantedDegrees, 14.0f);
    return s;
}

void boom_separation_destroy(BoomSeparation *s) {
    if (!s) return;
    free(s->heldLeft);
    free(s->heldRight);
    free(s->sides);
    free(s->filters);
    free(s);
}

uint32_t boom_separation_latency(const BoomSeparation *s) { return s->ahead; }

void boom_separation_set(BoomSeparation *s, float amount, float degrees) {
    const float least = kAngles[0], most = kAngles[SEPARATION_ANGLES - 1];
    if (isfinite(degrees)) {
        atomic_store_explicit(&s->wantedDegrees, fminf(fmaxf(degrees, least), most), memory_order_relaxed);
    }
    atomic_store_explicit(&s->wantedAmount, isfinite(amount) ? fminf(fmaxf(amount, 0), 1) : 0, memory_order_relaxed);
}

static double toward(double value, double target, double share, double near) {
    const double next = value + (target - value) * share;
    return fabs(target - next) < near ? target : next;
}

/// The sum of the products, in four strands so that it can be done four at a time.
static inline float dot(const float *a, const float *b, uint32_t count) {
    float s0 = 0, s1 = 0, s2 = 0, s3 = 0;
    for (uint32_t i = 0; i < count; i += 4) {
        s0 += a[i] * b[i];
        s1 += a[i + 1] * b[i + 1];
        s2 += a[i + 2] * b[i + 2];
        s3 += a[i + 3] * b[i + 3];
    }
    return (s0 + s1) + (s2 + s3);
}

/// How much of `across` can go to the left and from the right before one of them passes `top`.
static double fitting(double left, double right, double across, double top) {
    const double size = fabs(across);
    if (fabs(left + across) <= top && fabs(right - across) <= top) return 1;
    const double leftRoom = top - (across > 0 ? left : -left), rightRoom = top - (across > 0 ? -right : right);
    return fmin(fmax(fmin(leftRoom, rightRoom) / size, 0), 1);
}

bool boom_separation_process(
    BoomSeparation *s, double *left, double *right, uint32_t frames, bool rests, double glide, double room) {
    const double wanted = rests ? 0 : atomic_load_explicit(&s->wantedAmount, memory_order_relaxed);
    const double degrees = atomic_load_explicit(&s->wantedDegrees, memory_order_relaxed);
    double amount = s->amount;
    // What is not heard yet has nothing to glide from.
    const bool wasOff = amount == 0;
    if (!s->started) amount = wanted;
    s->amount = s->started ? toward(amount, wanted, glide, 1e-5) : wanted;
    s->started = true;
    const bool isOn = amount != 0 || s->amount != 0;
    bool turns = false;
    if (isOn && (wasOff || degrees != s->degrees)) {
        turns = !wasOff;
        if (turns) memcpy(s->before, s->now, s->taps * sizeof(float));
        s->degrees = turns ? toward(s->degrees, degrees, glide, 1e-3) : degrees;
        mix(s, s->degrees, s->now);
    }

    const uint32_t mask = s->size - 1;
    const double step = (s->amount - amount) / frames;
    bool changed = false;
    for (uint32_t n = 0; n < frames; n++) {
        const uint32_t at = s->at, from = (at - s->ahead) & mask;
        s->at = (at + 1) & mask;
        s->heldLeft[at] = left[n];
        s->heldRight[at] = right[n];
        s->sides[at] = s->sides[at + s->size] = (float)((left[n] - right[n]) * 0.5);
        left[n] = s->heldLeft[from];
        right[n] = s->heldRight[from];
        if (!isOn) continue;
        const float *newest = &s->sides[at + s->size + 1 - s->taps];
        double across = dot(s->now, newest, s->taps);
        if (turns) {
            const double old = dot(s->before, newest, s->taps);
            across = old + (across - old) * (n + 1) / frames;
        }
        amount += step;
        across *= amount;
        s->peak = fmax(s->peak * s->peakFall, fmax(fabs(left[n]), fabs(right[n])));
        const double fits = fitting(left[n], right[n], across, fmax(s->peak, room) * kOverPeak);
        s->share += (fits - s->share) * (fits < s->share ? s->yield : s->comeBack);
        across *= s->share;
        changed |= across != 0;
        left[n] += across;
        right[n] -= across;
    }
    return changed;
}
