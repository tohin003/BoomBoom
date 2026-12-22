#include "BoomBands.h"

#include <math.h>
#include <stddef.h>
#include <stdlib.h>
#include <string.h>

// One second-order filter section (transposed direct form II).
typedef struct Section { float b0, b1, b2, a1, a2, s1, s2; } Section;

enum { lowSections = 3, bodySections = 2, crackSections = 2, topSections = 2, earSections = 2, centerSections = 2 };

// Two equal band passes after each other for each tone: b1 is 0 and b2 is -b0. Laid out so that the compiler can work on
// several tones at once.
typedef struct Tones {
    float b0[BOOM_HOP_TONES], a1[BOOM_HOP_TONES], a2[BOOM_HOP_TONES];
    float s1[2][BOOM_HOP_TONES], s2[2][BOOM_HOP_TONES];
} Tones;

struct BoomBands {
    Section low[lowSections];
    Section body[bodySections];
    Section crack[crackSections];
    Section top[topSections];
    Section ear[2][earSections];
    Section bars[BOOM_HOP_BARS];
    Section center[2][centerSections];
    Tones tones;
};

typedef enum Shape { lowPass, highPass, bandPass } Shape;

// The usual bilinear designs (R. Bristow-Johnson's cookbook).
static Section design(Shape shape, double hertz, double q) {
    double w = 2 * M_PI * hertz / 48000, c = cos(w), alpha = sin(w) / (2 * q), a0 = 1 + alpha;
    double b0, b1, b2;
    switch (shape) {
        case lowPass: b1 = 1 - c; b0 = b2 = b1 / 2; break;
        case highPass: b1 = -(1 + c); b0 = b2 = -b1 / 2; break;
        default: b0 = alpha; b1 = 0; b2 = -alpha; break;
    }
    return (Section){
        (float)(b0 / a0), (float)(b1 / a0), (float)(b2 / a0), (float)(-2 * c / a0), (float)((1 - alpha) / a0), 0, 0 };
}

// BS.1770's two filters at 48 kHz, as the standard prints them.
static const Section hearing[earSections] = {
    { 1.53512485958697f, -2.69169618940638f, 1.19839281085285f, -1.69065929318241f, 0.73248077421585f, 0, 0 },
    { 1, -2, 1, -1.99004745483398f, 0.99007225036621f, 0, 0 },
};

BoomBands *boom_bands_create(void) {
    BoomBands *b = calloc(1, sizeof(BoomBands));
    if (!b) return NULL;
    const double flat = M_SQRT1_2;
    b->low[0] = design(highPass, 35, flat);
    // Two sections make one fourth-order Butterworth low pass.
    b->low[1] = design(lowPass, 120, 0.5412);
    b->low[2] = design(lowPass, 120, 1.3066);
    b->body[0] = design(highPass, 150, flat);
    b->body[1] = design(lowPass, 400, flat);
    b->crack[0] = design(highPass, 2000, flat);
    b->crack[1] = design(lowPass, 6000, flat);
    b->top[0] = design(highPass, 7000, 0.5412);
    b->top[1] = design(highPass, 7000, 1.3066);
    for (int side = 0; side < 2; side++) memcpy(b->ear[side], hearing, sizeof(hearing));
    // Seven bands, each a little over an octave wide, side by side from 31 Hz to 13 kHz.
    const double step = pow(1000, 6.0 / 48);
    for (int bar = 0; bar < BOOM_HOP_BARS; bar++) {
        b->bars[bar] = design(bandPass, 20 * pow(1000, 3.0 / 48) * pow(step, bar + 0.5), sqrt(step) / (step - 1));
    }
    for (int part = 0; part < 2; part++) {
        b->center[part][0] = design(highPass, 250, flat);
        b->center[part][1] = design(lowPass, 4000, flat);
    }
    const double pitch = pow(14000.0 / 40, 1.0 / (BOOM_HOP_TONES - 1));
    for (int tone = 0; tone < BOOM_HOP_TONES; tone++) {
        Section s = design(bandPass, 40 * pow(pitch, tone), sqrt(pitch) / (pitch - 1));
        b->tones.b0[tone] = s.b0;
        b->tones.a1[tone] = s.a1;
        b->tones.a2[tone] = s.a2;
    }
    return b;
}

void boom_bands_destroy(BoomBands *bands) { free(bands); }

void boom_bands_reset(BoomBands *b) {
    Section *sections = (Section *)b;
    for (size_t i = 0; i < offsetof(BoomBands, tones) / sizeof(Section); i++) sections[i].s1 = sections[i].s2 = 0;
    memset(b->tones.s1, 0, sizeof(b->tones.s1));
    memset(b->tones.s2, 0, sizeof(b->tones.s2));
}

// Runs one hop through a chain of sections and returns the mean power of what comes out.
static float power(Section *sections, int count, const float *x) {
    float y[BOOM_HOP_FRAMES];
    memcpy(y, x, sizeof(y));
    for (int n = 0; n < count; n++) {
        Section s = sections[n];
        for (int i = 0; i < BOOM_HOP_FRAMES; i++) {
            float in = y[i], out = s.b0 * in + s.s1;
            s.s1 = s.b1 * in - s.a1 * out + s.s2;
            s.s2 = s.b2 * in - s.a2 * out;
            y[i] = out;
        }
        // Too small to matter, and slow to compute with if left to shrink further.
        if (fabsf(s.s1) < 1e-15f) s.s1 = 0;
        if (fabsf(s.s2) < 1e-15f) s.s2 = 0;
        sections[n] = s;
    }
    float sum = 0;
    for (int i = 0; i < BOOM_HOP_FRAMES; i++) sum += y[i] * y[i];
    return sum / BOOM_HOP_FRAMES;
}

static void measure_tones(Tones *t, const float *x, float *powers) {
    float sum[BOOM_HOP_TONES] = { 0 };
    for (int i = 0; i < BOOM_HOP_FRAMES; i++) {
        for (int tone = 0; tone < BOOM_HOP_TONES; tone++) {
            float in = t->b0[tone] * x[i];
            float once = in + t->s1[0][tone];
            t->s1[0][tone] = t->s2[0][tone] - t->a1[tone] * once;
            t->s2[0][tone] = -in - t->a2[tone] * once;
            in = t->b0[tone] * once;
            float twice = in + t->s1[1][tone];
            t->s1[1][tone] = t->s2[1][tone] - t->a1[tone] * twice;
            t->s2[1][tone] = -in - t->a2[tone] * twice;
            sum[tone] += twice * twice;
        }
    }
    for (int tone = 0; tone < BOOM_HOP_TONES; tone++) {
        powers[tone] = sum[tone] / BOOM_HOP_FRAMES;
        for (int stage = 0; stage < 2; stage++) {
            if (fabsf(t->s1[stage][tone]) < 1e-15f) t->s1[stage][tone] = 0;
            if (fabsf(t->s2[stage][tone]) < 1e-15f) t->s2[stage][tone] = 0;
        }
    }
}

void boom_bands_measure(BoomBands *b, const float *left, const float *right, uint32_t hops, BoomHop *result) {
    for (uint32_t h = 0; h < hops; h++, left += BOOM_HOP_FRAMES, right += BOOM_HOP_FRAMES) {
        float middle[BOOM_HOP_FRAMES], side[BOOM_HOP_FRAMES];
        for (int i = 0; i < BOOM_HOP_FRAMES; i++) {
            middle[i] = 0.5f * (left[i] + right[i]);
            side[i] = 0.5f * (left[i] - right[i]);
        }
        BoomHop *hop = &result[h];
        hop->low = power(b->low, lowSections, middle);
        hop->body = power(b->body, bodySections, middle);
        hop->crack = power(b->crack, crackSections, middle);
        hop->top = power(b->top, topSections, middle);
        hop->left = power(b->ear[0], earSections, left);
        hop->right = power(b->ear[1], earSections, right);
        for (int bar = 0; bar < BOOM_HOP_BARS; bar++) hop->bars[bar] = power(&b->bars[bar], 1, middle);
        hop->center = fmaxf(0, power(b->center[0], centerSections, middle) - power(b->center[1], centerSections, side));
        measure_tones(&b->tones, middle, hop->tones);
    }
}
