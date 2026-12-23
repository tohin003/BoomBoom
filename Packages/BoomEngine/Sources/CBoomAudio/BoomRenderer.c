#include "BoomRenderer.h"

#include <stdatomic.h>
#include <stdlib.h>
#include <string.h>

enum { markSlots = 1024, dryFadeFrames = 256 };

struct BoomRenderer {
    _Atomic(BoomRing *) ring;
    _Atomic bool playing;
    _Atomic float gain;
    _Atomic uint64_t renders;
    _Atomic bool idle;
    // Render thread only: the level reached at the end of the last render call, and its last frame.
    float level;
    float lastLeft, lastRight;
    // A queue of its own from the render thread to whoever takes the marks; the counts never wrap in practice.
    BoomMark marks[markSlots];
    _Atomic uint64_t marksWritten;
    _Atomic uint64_t marksTaken;
};

BoomRenderer *boom_renderer_create(void) {
    BoomRenderer *renderer = calloc(1, sizeof(BoomRenderer));
    if (!renderer) return NULL;
    atomic_init(&renderer->ring, NULL);
    atomic_init(&renderer->playing, false);
    atomic_init(&renderer->gain, 1.0f);
    atomic_init(&renderer->renders, 0);
    atomic_init(&renderer->idle, true);
    atomic_init(&renderer->marksWritten, 0);
    atomic_init(&renderer->marksTaken, 0);
    renderer->level = 0;
    return renderer;
}

void boom_renderer_destroy(BoomRenderer *renderer) {
    free(renderer);
}

BoomRing *boom_renderer_swap_ring(BoomRenderer *renderer, BoomRing *ring) {
    return atomic_exchange_explicit(&renderer->ring, ring, memory_order_acq_rel);
}

void boom_renderer_set_playing(BoomRenderer *renderer, bool playing) {
    atomic_store_explicit(&renderer->playing, playing, memory_order_release);
    if (playing) atomic_store_explicit(&renderer->idle, false, memory_order_release);
}

bool boom_renderer_is_playing(const BoomRenderer *renderer) {
    return atomic_load_explicit(&renderer->playing, memory_order_acquire);
}

void boom_renderer_set_gain(BoomRenderer *renderer, float gain) {
    if (!(gain >= 0)) gain = 0;
    if (gain > 64) gain = 64;
    atomic_store_explicit(&renderer->gain, gain, memory_order_release);
}

uint64_t boom_renderer_render_count(const BoomRenderer *renderer) {
    return atomic_load_explicit(&renderer->renders, memory_order_acquire);
}

bool boom_renderer_is_idle(const BoomRenderer *renderer) {
    return atomic_load_explicit(&renderer->idle, memory_order_acquire);
}

static void leave_mark(BoomRenderer *renderer, BoomMark mark) {
    uint64_t written = atomic_load_explicit(&renderer->marksWritten, memory_order_relaxed);
    uint64_t taken = atomic_load_explicit(&renderer->marksTaken, memory_order_acquire);
    if (written - taken >= markSlots) return;
    renderer->marks[written % markSlots] = mark;
    atomic_store_explicit(&renderer->marksWritten, written + 1, memory_order_release);
}

uint32_t boom_renderer_take_marks(BoomRenderer *renderer, BoomMark *marks, uint32_t capacity) {
    uint64_t taken = atomic_load_explicit(&renderer->marksTaken, memory_order_relaxed);
    uint64_t written = atomic_load_explicit(&renderer->marksWritten, memory_order_acquire);
    uint32_t count = written - taken < capacity ? (uint32_t)(written - taken) : capacity;
    for (uint32_t i = 0; i < count; i++) marks[i] = renderer->marks[(taken + i) % markSlots];
    atomic_store_explicit(&renderer->marksTaken, taken + count, memory_order_release);
    return count;
}

bool boom_renderer_render(BoomRenderer *renderer, float *left, float *right, uint32_t frames) {
    return boom_renderer_render_at(renderer, left, right, frames, 0);
}

bool boom_renderer_render_at(BoomRenderer *renderer, float *left, float *right, uint32_t frames, double time) {
    BoomRing *ring = atomic_load_explicit(&renderer->ring, memory_order_acquire);
    bool playing = atomic_load_explicit(&renderer->playing, memory_order_acquire);
    float target = playing ? atomic_load_explicit(&renderer->gain, memory_order_acquire) : 0;
    float level = renderer->level;
    bool silent = true, fades = false;
    uint32_t got = 0;

    // Holding and already faded out: take nothing, so the place in the ring is kept.
    if (ring && boom_ring_channels(ring) == 2 && (playing || level > 0)) {
        float *planes[2] = { left, right };
        uint64_t from = boom_ring_frames_read(ring);
        got = boom_ring_read(ring, planes, frames);
        if (got > 0) leave_mark(renderer, (BoomMark){ boom_ring_id(ring), from, got, time });
    }

    if (got > 0) {
        if (level == target) {
            if (target != 1.0f) {
                for (uint32_t i = 0; i < got; i++) { left[i] *= target; right[i] *= target; }
            }
        } else {
            // Glide from the last level to the wanted one across this call.
            float step = (target - level) / (float)got;
            float current = level;
            for (uint32_t i = 0; i < got; i++) {
                current += step;
                left[i] *= current;
                right[i] *= current;
            }
        }
        level = target;
        silent = target == 0 && renderer->level == 0;
        renderer->lastLeft = left[got - 1];
        renderer->lastRight = right[got - 1];
    }
    if (got < frames) {
        memset(left + got, 0, (frames - got) * sizeof(float));
        memset(right + got, 0, (frames - got) * sizeof(float));
        // Ran dry in the middle of a song: a cut would tap, so what is left goes out. Where that is too short for a fade, the
        // last frame is held for the rest of it. A song's own end is played as it is.
        if (ring && playing && level > 0 && !boom_ring_is_finished(ring)) {
            const uint32_t length = frames < dryFadeFrames ? frames : dryFadeFrames;
            const uint32_t start = got > length ? got - length : 0;
            for (uint32_t i = 0; i < length; i++) {
                const uint32_t at = start + i;
                const float share = 1 - (float)(i + 1) / (float)length;
                left[at] = (at < got ? left[at] : renderer->lastLeft) * share;
                right[at] = (at < got ? right[at] : renderer->lastRight) * share;
            }
            fades = true;
        }
        // The audio ran out mid-call (or there was none): come back in with a fade, not a step.
        level = 0;
    }

    renderer->level = level;
    if (!playing && level == 0) atomic_store_explicit(&renderer->idle, true, memory_order_release);
    atomic_fetch_add_explicit(&renderer->renders, 1, memory_order_release);
    (void)silent;
    return got == 0 && !fades;
}
