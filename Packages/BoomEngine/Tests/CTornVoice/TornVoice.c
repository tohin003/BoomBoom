#include "TornVoice.h"

#include <math.h>
#include <stdlib.h>
#include <string.h>

#define RATE 48000
#define WINDOW 2048
#define HOP 1024
#define HALF (RATE / 2)                // frames in half a second
#define BINS (WINDOW / 2 + 1)
#define BANDS 24
#define FIRST 3                        // 300 Hz
#define LAST 17                        // up to 4400 Hz

static const double kPi = 3.14159265358979323846;
/// Where the ear's bands begin and end, in hertz (Zwicker).
static const double kEdge[BANDS + 1] = {0, 100, 200, 300, 400, 510, 630, 770, 920, 1080, 1270, 1480, 1720, 2000, 2320, 2700, 3150,
                                        3700, 4400, 5300, 6400, 7700, 9500, 12000, 15500};

typedef struct { double re, im; } Wave;
typedef struct { float *left, *right; uint32_t latency; } Sound;
/// One window: each band's noise against its threshold, the gain the song got in it, and the song's own level, in decibels.
typedef struct { double noise[BANDS], gain[BANDS], level[BANDS]; } Moment;

static double decibels(double power) { return 10 * log10(power + 1e-12); }
static double power_of(double value) { return pow(10, value / 10); }

static int rising(const void *a, const void *b) {
    const double x = *(const double *)a, y = *(const double *)b;
    return (x > y) - (x < y);
}

static void transform(Wave *a) {
    for (int i = 1, j = 0; i < WINDOW; i++) {
        int bit = WINDOW >> 1;
        for (; j & bit; bit >>= 1) j ^= bit;
        j ^= bit;
        if (i < j) { Wave t = a[i]; a[i] = a[j]; a[j] = t; }
    }
    for (int size = 2; size <= WINDOW; size <<= 1) {
        for (int k = 0; k < size / 2; k++) {
            const double c = cos(2 * kPi * k / size), s = -sin(2 * kPi * k / size);
            for (int at = k; at < WINDOW; at += size) {
                Wave *u = &a[at], *v = &a[at + size / 2];
                const Wave t = {v->re * c - v->im * s, v->re * s + v->im * c};
                *v = (Wave){u->re - t.re, u->im - t.im};
                *u = (Wave){u->re + t.re, u->im + t.im};
            }
        }
    }
}

/// The spectra of the middle and of the sides, from one transform.
static void spectra(const float *left, const float *right, Wave of[2][BINS]) {
    Wave z[WINDOW];
    for (int i = 0; i < WINDOW; i++) {
        const double hann = 0.5 - 0.5 * cos(2 * kPi * i / WINDOW);
        z[i] = (Wave){hann * 0.5 * (left[i] + right[i]), hann * 0.5 * (left[i] - right[i])};
    }
    transform(z);
    for (int k = 0; k < BINS; k++) {
        const Wave a = z[k], b = z[(WINDOW - k) & (WINDOW - 1)];
        of[0][k] = (Wave){(a.re + b.re) / 2, (a.im - b.im) / 2};
        of[1][k] = (Wave){(a.im + b.im) / 2, (b.re - a.re) / 2};
    }
}

/// `song` is the sound as it should be but for its level. What fits it in a band with one gain is the song; the rest is noise.
static Moment listen(const float *songLeft, const float *songRight, const float *left, const float *right) {
    static _Thread_local Wave x[2][BINS], y[2][BINS];
    double wanted[2][BANDS] = {{0}}, noise[2][BANDS] = {{0}};
    Moment result;
    spectra(songLeft, songRight, x);
    spectra(left, right, y);
    for (int b = 0; b < BANDS; b++) {
        const int from = b == 0 ? 1 : (int)lround(kEdge[b] / RATE * WINDOW), to = (int)lround(kEdge[b + 1] / RATE * WINDOW);
        Wave gain[2];
        for (int c = 0; c < 2; c++) {
            Wave both = {0, 0};
            double own = 1e-30;
            for (int k = from; k < to; k++) {
                both.re += y[c][k].re * x[c][k].re + y[c][k].im * x[c][k].im;
                both.im += y[c][k].im * x[c][k].re - y[c][k].re * x[c][k].im;
                own += x[c][k].re * x[c][k].re + x[c][k].im * x[c][k].im;
            }
            gain[c] = (Wave){both.re / own, both.im / own};
            if (c == 0) {
                result.gain[b] = decibels(gain[0].re * gain[0].re + gain[0].im * gain[0].im);
                result.level[b] = decibels(own / (WINDOW * (double)WINDOW * 0.09375));
            }
        }
        for (int k = from; k < to; k++) {
            Wave song[2], rest[2];
            for (int c = 0; c < 2; c++) {
                song[c] = (Wave){gain[c].re * x[c][k].re - gain[c].im * x[c][k].im, gain[c].re * x[c][k].im + gain[c].im * x[c][k].re};
                rest[c] = (Wave){y[c][k].re - song[c].re, y[c][k].im - song[c].im};
            }
            for (int side = 0; side < 2; side++) {
                const double sign = side ? -1 : 1;
                wanted[side][b] += pow(song[0].re + sign * song[1].re, 2) + pow(song[0].im + sign * song[1].im, 2);
                noise[side][b] += pow(rest[0].re + sign * rest[1].re, 2) + pow(rest[0].im + sign * rest[1].im, 2);
            }
        }
    }
    // The song hides what lies 14 dB (low) to 20 dB (high) under it, less by 10 dB per band above it and 25 dB below.
    for (int b = 0; b < BANDS; b++) {
        result.noise[b] = -60;
        for (int side = 0; side < 2; side++) {
            double hidden = 0;
            for (int from = 0; from < BANDS; from++) {
                const int away = b - from;
                hidden += wanted[side][from] * power_of(-(14 + 6.0 * b / 23) - (away > 0 ? 10 * away : -25 * away));
            }
            if (wanted[side][b] > WINDOW * (double)WINDOW * 1e-8) result.noise[b] = fmax(result.noise[b], 10 * log10(noise[side][b] / hidden + 1e-6));
        }
    }
    return result;
}

static Sound process(const BoomSound *sound, const float *left, const float *right, uint32_t frames, float level, double *loudness) {
    BoomDSP *d = boom_dsp_create_full(RATE);
    boom_dsp_set_sound(d, sound);
    Sound out = {malloc(sizeof(float) * frames), malloc(sizeof(float) * frames), boom_dsp_latency(d)};
    for (uint32_t i = 0; i < frames; i++) { out.left[i] = left[i] * level; out.right[i] = right[i] * level; }
    for (uint32_t at = 0; at < frames; at += 512) {
        boom_dsp_process(d, out.left + at, out.right + at, frames - at < 512 ? frames - at : 512, false);
    }
    if (loudness) *loudness = boom_dsp_loudness(d).after;
    boom_dsp_destroy(d);
    return out;
}

static double true_peak(const float *x, uint32_t frames) {
    double weights[8][48], peak = 0;
    for (int step = 0; step < 8; step++) {
        for (int tap = 0; tap < 48; tap++) {
            const double t = tap - 23 - step / 8.0;
            weights[step][tap] = (fabs(t) < 1e-9 ? 1 : sin(kPi * t) / (kPi * t)) * (0.5 + 0.5 * cos(kPi * t / 24.5));
        }
    }
    for (uint32_t i = 23; i + 25 < frames; i++) {
        if (fabsf(x[i]) < 0.7f && fabsf(x[i + 1]) < 0.7f) continue;
        for (int step = 0; step < 8; step++) {
            double sum = 0;
            for (int tap = 0; tap < 48; tap++) sum += x[i - 23 + (uint32_t)tap] * weights[step][tap];
            peak = fmax(peak, fabs(sum));
        }
    }
    return 20 * log10(peak + 1e-9);
}

/// The voice's gain, or its level, over its bands.
static void voice_of(const Moment *m, double *gain, double *level) {
    double heard = 0, own = 1e-12;
    for (int b = FIRST + 2; b <= LAST; b++) {
        heard += power_of(m->level[b] + m->gain[b]);
        own += power_of(m->level[b]);
    }
    *gain = decibels(heard / own);
    *level = decibels(own);
}

/// The middle of how far the voice's gain falls when a kick comes in. A kick that comes together with a louder word does not
/// count: there the word itself is turned down.
static double pull_of(const Moment *m, uint32_t count) {
    double *falls = malloc(sizeof(double) * count), result = 0;
    size_t kicks = 0;
    for (uint32_t i = 4; i + 4 < count; i++) {
        if (m[i].level[0] - m[i - 2].level[0] < 6 || m[i].level[0] < -20 || m[i - 1].level[0] - m[i - 3].level[0] >= 6) continue;
        double before = 0, word = 0, lowest = 99, loudest = -99, gain, level;
        for (uint32_t j = i - 4; j < i - 1; j++) { voice_of(&m[j], &gain, &level); before += gain / 3; word += power_of(level) / 3; }
        for (uint32_t j = i - 1; j <= i + 3; j++) { voice_of(&m[j], &gain, &level); lowest = fmin(lowest, gain); loudest = fmax(loudest, level); }
        if (loudest - decibels(word) < 3 && decibels(word) > -40) falls[kicks++] = before - lowest;
    }
    qsort(falls, kicks, sizeof(double), rising);
    if (kicks > 0) result = falls[kicks / 2];
    free(falls);
    return result;
}

TornVoice torn_voice(const BoomSound *sound, const float *left, const float *right, uint32_t frames) {
    // The song as it should be: the same curve and width, 50 dB down, where nothing has to give way.
    BoomSound plain = *sound;
    plain.full = false;
    plain.params.boost_db = plain.params.preamp_db = 0;
    TornVoice result = {0};
    Sound song = process(&plain, left, right, frames, 0.003f, NULL);
    Sound out = process(sound, left, right, frames, 1, &result.loudness);
    const uint32_t late = out.latency, count = (frames - late - WINDOW) / HOP;
    for (uint32_t i = 0; i < frames; i++) { song.left[i] /= 0.003f; song.right[i] /= 0.003f; }
    Moment *moments = malloc(sizeof(Moment) * count);
    for (uint32_t i = 0; i < count; i++) {
        const uint32_t at = late + i * HOP;
        moments[i] = listen(song.left + at, song.right + at, out.left + at, out.right + at);
    }
    const uint32_t halves = count * HOP / HALF;
    double *noise = malloc(sizeof(double) * halves);
    result.worst = -99;
    for (uint32_t h = 0; h < halves; h++) {
        double sum = 0;
        uint32_t cells = 0;
        for (uint32_t i = h * HALF / HOP; i < (h + 1) * HALF / HOP; i++) {
            for (int b = FIRST; b <= LAST; b++, cells++) sum += power_of(moments[i].noise[b]);
        }
        noise[h] = decibels(sum / cells);
        if (noise[h] > result.worst) { result.worst = noise[h]; result.worstAt = h / 2.0; }
    }
    qsort(noise, halves, sizeof(double), rising);
    result.most = noise[halves - 1 - halves / 20];
    result.pull = pull_of(moments, count);
    result.peak = fmax(true_peak(out.left, frames), true_peak(out.right, frames));
    free(noise); free(moments);
    free(song.left); free(song.right); free(out.left); free(out.right);
    return result;
}

void torn_voice_song(float *left, float *right, uint32_t frames) {
    static const double chords[4][3] = {{110, 164.8, 220}, {98, 146.8, 246.9}, {130.8, 196, 329.6}, {87.3, 174.6, 261.6}};
    uint64_t state = 88172645463325252u;
    double past[3] = {0}, phase = 0;
    for (uint32_t i = 0; i < frames; i++) {
        const double t = (double)i / RATE, beat = fmod(t, 0.5), off = fmod(t + 0.25, 0.5);
        const double *chord = chords[(int)(t / 2) & 3];
        state ^= state << 13; state ^= state >> 7; state ^= state << 17;
        // As in a record from the network there is next to nothing at the very top: the mean of two samples, twice.
        const double fresh = (double)(state >> 11) / 4503599627370496.0 - 1, soft = (fresh + past[0]) / 2, noise = (soft + past[1]) / 2;
        const double hiss = noise - past[2];
        past[0] = fresh; past[1] = soft; past[2] = noise;
        const double kick = 0.9 * exp(-beat * 14) * sin(2 * kPi * (48 * beat + 1.2 * (1 - exp(-beat * 35))));
        const double bass = 0.25 * sin(2 * kPi * chord[0] / 2 * t) + 0.1 * sin(2 * kPi * chord[0] * t);
        const double snare = fmod(t, 1) >= 0.5 ? 0.35 * exp(-beat * 22) * noise : 0, cymbal = 0.12 * exp(-off * 16) * hiss;
        double wall[2] = {0, 0}, voice = 0;
        for (int n = 0; n < 3; n++) {
            for (int h = 1; h <= 8; h++) {
                const double angle = 2 * kPi * chord[n] * h * t;
                wall[0] += sin(angle * 1.002 + n + h * h) / h;
                wall[1] += sin(angle * 0.998 + 2 * n + h * h) / h;
            }
        }
        phase += 2 * kPi * (196 + 6 * sin(2 * kPi * 5.5 * t) + 30 * sin(2 * kPi * 0.4 * t)) / RATE;
        for (int h = 1; h <= 18; h++) voice += sin(h * phase + h * h) * (1 / (h + 2.0) + 0.25 * exp(-pow((h - 5) / 2.0, 2)) + 0.12 * exp(-pow((h - 13) / 2.0, 2)));
        voice *= 0.7 * pow(fabs(sin(2 * kPi * 1.7 * t)), 0.6);
        const double middle = kick + bass + snare + voice;
        // The master: everything into a soft clip, as a loud record is made.
        left[i] = (float)(0.98 * tanh(0.5 * (middle + 0.015 * wall[0] + cymbal)));
        right[i] = (float)(0.98 * tanh(0.5 * (middle + 0.015 * wall[1] - 0.6 * cymbal)));
    }
}

BoomSound torn_voice_owners_sound(bool limiter) {
    static const float bands[10] = {6, 5, 4, 2.5f, 1, 1, 2.5f, 4, 5, 6};
    BoomSound sound = {0};
    memcpy(sound.params.band_gain_db, bands, sizeof bands);
    sound.params.enabled = true;
    sound.params.limiter = limiter;
    sound.params.preamp_db = 6;
    sound.params.boost_db = 3.5f;
    sound.params.deep_bass = 0.2f;
    sound.params.width = 1.2f;
    sound.full = true;
    return sound;
}

BoomSound torn_voice_largest_sound(bool limiter) {
    BoomSound sound = torn_voice_owners_sound(limiter);
    for (int band = 0; band < 10; band++) sound.params.band_gain_db[band] = 12;
    sound.params.boost_db = 12;
    return sound;
}

#ifdef TORN_VOICE_MAIN
// cc -O2 -DTORN_VOICE_MAIN -I Tests/CTornVoice/include -I Sources/CBoomAudio/include Tests/CTornVoice/TornVoice.c Sources/CBoomAudio/*.c -lm
// Without arguments it plays the made-up song; otherwise each file: 48 kHz, stereo, 32-bit floats and nothing else.
#include <stdio.h>
int main(int count, char **names) {
    int failed = 0;
    for (int at = count > 1 ? 1 : 0; at < count; at++) {
        uint32_t frames = 12 * RATE;
        float *both = NULL;
        if (at > 0) {
            FILE *file = fopen(names[at], "rb");
            if (!file) { perror(names[at]); return 2; }
            fseek(file, 0, SEEK_END);
            frames = (uint32_t)(ftell(file) / 8);
            rewind(file);
            both = malloc(8 * (size_t)frames);
            if (fread(both, 8, frames, file) != frames || frames < 4 * RATE) { fprintf(stderr, "%s: too short\n", names[at]); return 2; }
            fclose(file);
        }
        float *left = malloc(sizeof(float) * frames), *right = malloc(sizeof(float) * frames);
        if (!both) torn_voice_song(left, right, frames);
        else for (uint32_t i = 0; i < frames; i++) { left[i] = both[2 * i]; right[i] = both[2 * i + 1]; }
        for (int way = 0; way < 4; way++) {
            const BoomSound sound = way < 2 ? torn_voice_owners_sound(way == 1) : torn_voice_largest_sound(way == 3);
            const TornVoice r = torn_voice(&sound, left, right, frames);
            // A recording stays under what is heard at the owner's setting. With everything at its most it may pass it by 3 dB
            // for a moment: a song that starts loud out of silence comes to 2.7 there.
            const bool bad = (at ? r.worst > (way < 2 ? 0 : 3) || r.most > 0
                : r.worst > TORN_VOICE_LIMIT || r.loudness < (way < 2 ? TORN_VOICE_LOUDNESS : TORN_VOICE_LARGEST_LOUDNESS)) || r.peak > -0.3;
            printf("%-7s limiter %-3s %s: noise in the voice %5.1f dB at %.1f s (95 of 100 under %5.1f), pull %.1f dB, peak %.2f dB, last 3 s %.1f LUFS  %s\n",
                   way < 2 ? "owner's" : "largest", way & 1 ? "on" : "off", at ? names[at] : "made-up song", r.worst, r.worstAt, r.most, r.pull, r.peak, r.loudness,
                   bad ? "BAD" : "good");
            failed |= bad;
        }
        free(left); free(right); free(both);
    }
    return failed;
}
#endif
