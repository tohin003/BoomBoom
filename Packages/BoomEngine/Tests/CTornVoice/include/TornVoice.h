#ifndef TORN_VOICE_H
#define TORN_VOICE_H

#include "BoomSound.h"

/// The noise the made-up song may have at its worst, in decibels: under what the song hides, with some room.
#define TORN_VOICE_LIMIT -1.0
/// How loud it must come out, in LUFS, with the owner's sound and with the largest: a cure that turns the song down is none.
#define TORN_VOICE_LOUDNESS -4.4
#define TORN_VOICE_LARGEST_LOUDNESS -3.5

/// The check that the full processor does not tear a voice, for every platform: plain C, samples in, numbers out. The Swift
/// and the Rust tests call it; with -DTORN_VOICE_MAIN it is a program (see the end of TornVoice.c).
typedef struct {
    /// What the processor added that is not the song, against the level the song itself hides (its masking threshold), from
    /// 300 to 4400 Hz, in decibels: the worst half second, the level 95 of 100 stay under, and where the worst one is.
    /// Under 0 it is not heard. Apple's AAC encoder at 256 kbit/s comes to -4 at its worst, at 128 kbit/s to +6.
    double worst, most, worstAt;
    /// How far the voice goes down when a kick hits, in decibels: in the middle of all kicks.
    double pull;
    /// The highest point of the wave, between the samples too, in decibels.
    double peak;
    /// The loudness of the last three seconds, in LUFS.
    double loudness;
} TornVoice;

/// `frames` of a sound at 48 kHz through a full processor with `sound` set. `frames` is at least 4 seconds.
TornVoice torn_voice(const BoomSound *sound, const float *left, const float *right, uint32_t frames);

/// A made-up loud song: a kick, a bass, chords, a snare, cymbals, and a voice with syllables.
void torn_voice_song(float *left, float *right, uint32_t frames);

/// The setting the fault was found with, and the largest one the screen allows.
BoomSound torn_voice_owners_sound(bool limiter);
BoomSound torn_voice_largest_sound(bool limiter);

#endif
