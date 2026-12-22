#include "BoomLoudness.h"

#include <math.h>
#include <stdatomic.h>
#include <stdlib.h>
#include <string.h>

#define TENTHS 30                      // three seconds, counted by the tenth of a second

typedef double Pair __attribute__((vector_size(16)));
typedef struct { double b0, b1, b2, a1, a2; } Coef;

/// One place where the sound is measured: the K weighting (a shelf for the head, a cut for the lowest notes) and the
/// energy of every tenth of a second.
typedef struct {
    Pair shelf1, shelf2, cut1, cut2;
    uint32_t frames, tenth;            // frames counted in this tenth; tenths counted in all
    double energy;
    double tenths[TENTHS + 1];         // one more than is read: "before" is ahead of "after" by the delay
} Tap;

struct BoomLoudnessMeter {
    uint32_t delay, waiting, perTenth;
    Coef shelf, cut;
    Tap before, after;
    /// The reading in one piece: two floats side by side, so no thread sees half of one. Not valid: no numbers.
    _Atomic uint64_t reading;
};

static const uint64_t kNothing = UINT64_MAX;

BoomLoudnessMeter *boom_loudness_create(double sampleRate, uint32_t delay) {
    BoomLoudnessMeter *m = calloc(1, sizeof(BoomLoudnessMeter));
    if (!m) return NULL;
    m->delay = delay;
    m->perTenth = (uint32_t)lround(sampleRate / 10);
    // The two filters of ITU-R BS.1770, which gives them for 48 kHz only: the same analog filters at any rate.
    double k = tan(3.14159265358979323846 * 1681.974450955533 / sampleRate), q = 0.7071752369554196;
    double high = pow(10, 3.999843853973347 / 20), middle = pow(high, 0.4996667741545416), a0 = 1 + k / q + k * k;
    m->shelf = (Coef){(high + middle * k / q + k * k) / a0, 2 * (k * k - high) / a0, (high - middle * k / q + k * k) / a0,
                      2 * (k * k - 1) / a0, (1 - k / q + k * k) / a0};
    k = tan(3.14159265358979323846 * 38.13547087602444 / sampleRate);
    q = 0.5003270373238773;
    a0 = 1 + k / q + k * k;
    m->cut = (Coef){1, -2, 1, 2 * (k * k - 1) / a0, (1 - k / q + k * k) / a0};
    boom_loudness_restart(m);
    return m;
}

void boom_loudness_destroy(BoomLoudnessMeter *m) { free(m); }

void boom_loudness_restart(BoomLoudnessMeter *m) {
    memset(&m->before, 0, sizeof m->before);
    memset(&m->after, 0, sizeof m->after);
    m->waiting = m->delay;
    atomic_store_explicit(&m->reading, kNothing, memory_order_relaxed);
}

static inline Pair run(const Coef *c, Pair *s1, Pair *s2, Pair x) {
    Pair y = c->b0 * x + *s1;
    *s1 = c->b1 * x - c->a1 * y + *s2;
    *s2 = c->b2 * x - c->a2 * y;
    return y;
}

/// Returns true when a tenth of a second became full.
static bool measure(
    const BoomLoudnessMeter *m, Tap *t, const float *left, const float *right, uint32_t frames, double scale) {
    bool isFull = false;
    for (uint32_t done = 0; done < frames;) {
        uint32_t count = m->perTenth - t->frames < frames - done ? m->perTenth - t->frames : frames - done;
        Pair shelf1 = t->shelf1, shelf2 = t->shelf2, cut1 = t->cut1, cut2 = t->cut2, sum = {0, 0};
        for (uint32_t n = done; n < done + count; n++) {
            Pair y = run(&m->cut, &cut1, &cut2, run(&m->shelf, &shelf1, &shelf2, (Pair){left[n], right[n]}));
            sum += y * y;
        }
        t->shelf1 = shelf1; t->shelf2 = shelf2; t->cut1 = cut1; t->cut2 = cut2;
        t->energy += (sum[0] + sum[1]) * scale;
        t->frames += count;
        done += count;
        if (t->frames == m->perTenth) {
            t->tenths[t->tenth % (TENTHS + 1)] = t->energy / m->perTenth;
            t->tenth += 1;
            t->frames = 0;
            t->energy = 0;
            isFull = true;
        }
    }
    return isFull;
}

void boom_loudness_before(BoomLoudnessMeter *m, const float *left, const float *right, uint32_t frames, double gain) {
    measure(m, &m->before, left, right, frames, 1 / (gain * gain));
}

/// The loudness of the three seconds that end with tenth number `last`.
static float loudness(const Tap *t, uint32_t last) {
    double sum = 0;
    for (uint32_t i = 0; i < TENTHS; i++) sum += t->tenths[(last - i) % (TENTHS + 1)];
    return (float)(-0.691 + 10 * log10(sum / TENTHS + 1e-20));
}

void boom_loudness_after(BoomLoudnessMeter *m, const float *left, const float *right, uint32_t frames) {
    uint32_t skipped = m->waiting < frames ? m->waiting : frames;
    m->waiting -= skipped;
    if (!measure(m, &m->after, left + skipped, right + skipped, frames - skipped, 1)) return;
    uint64_t reading = kNothing;
    if (m->after.tenth >= TENTHS) {
        float pair[2] = {loudness(&m->before, m->after.tenth - 1), loudness(&m->after, m->after.tenth - 1)};
        // Quieter than broadcasters count as sound: the difference would say nothing.
        if (pair[0] > -70 && pair[1] > -70) memcpy(&reading, pair, sizeof reading);
    }
    atomic_store_explicit(&m->reading, reading, memory_order_relaxed);
}

BoomLoudness boom_loudness_read(BoomLoudnessMeter *m) {
    uint64_t reading = atomic_load_explicit(&m->reading, memory_order_relaxed);
    if (reading == kNothing) return (BoomLoudness){0, 0, false};
    float pair[2];
    memcpy(pair, &reading, sizeof reading);
    return (BoomLoudness){pair[0], pair[1], true};
}
