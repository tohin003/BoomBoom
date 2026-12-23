#ifndef BOOM_SOUND_H
#define BOOM_SOUND_H

#include "BoomDSP.h"

#ifdef __cplusplus
extern "C" {
#endif

/// The full processor of the iPhone and Mac apps. It is a `BoomDSP` made by `boom_dsp_create_full`, and everything in
/// BoomDSP.h works on it; what it has beyond the one `boom_dsp_create` makes:
///
///     in → bands or points, bass, treble → enhancers, stereo, separation, level → amplifier → limiter → out
///
///   - its filters follow the analog curves they stand for up to 20 kHz;
///   - a parametric equaliser can take the place of the ten bands;
///   - ahead of the limiter, the amplifier rides the level of five parts of the spectrum and rounds the short peaks as far as the
///     sound hides it, so a boost is heard for as far as the song has room, and a kick drum hardly pulls the voice down;
///   - the sound stays under full scale with `params.limiter` off, too. The switch chooses the character: on, peaks are
///     turned down ahead of time (smoothest); off, more of a drum's start gets through and is rounded off (more punch);
///   - the full sound: a fuller voice and more level, with or without the listener's own settings;
///   - the two loudspeakers of a laptop or a phone are kept apart (`boom_dsp_set_separation`);
///   - it measures what the amplifier gives, in loudness;
///   - a sample that is no number, coming in, is taken as silence.
///
/// With nothing set the samples still leave bit for bit as they came, `boom_dsp_latency` frames later.
BoomDSP *_Nullable boom_dsp_create_full(double sampleRate);

#define BOOM_DSP_POINTS 16

/// What one point of the parametric equaliser does.
typedef enum {
    BoomPointBell = 0,
    BoomPointLowShelf = 1,
    BoomPointHighShelf = 2,
    /// Takes away what lies below its frequency (a high-pass).
    BoomPointLowCut = 3,
    /// Takes away what lies above its frequency (a low-pass).
    BoomPointHighCut = 4,
    BoomPointNotch = 5,
} BoomPointKind;

typedef struct {
    /// Tells the point from the others for as long as it lives. While it stays the same, a change of the point's
    /// values glides; another point in its place is faded over to.
    uint64_t id;
    BoomPointKind kind;
    bool enabled;
    /// Hertz, 20 to 20,000.
    double frequency;
    /// Decibels, -18 to +18. Cuts and notches have none.
    double gain_db;
    /// How sharp it is: 0.1 (wide) to 12 (narrow).
    double q;
} BoomPoint;

typedef enum {
    /// The ten bands of `params`.
    BoomEqualizerGraphic = 0,
    /// The points; the ten bands are left out.
    BoomEqualizerParametric = 1,
} BoomEqualizerMode;

/// The whole sound. Bass, treble and all that follows them in `params` apply in both modes.
typedef struct {
    BoomSoundParams params;
    BoomEqualizerMode mode;
    uint32_t point_count;
    BoomPoint points[BOOM_DSP_POINTS];
    /// The app's own sound: a fuller voice and more level, never past full scale. It applies with `params.enabled` off, too.
    bool full;
} BoomSound;

/// Sets everything at once: the audio thread takes all of it or none. Values out of range are brought into it, and
/// what is no number is left out. One control thread at a time. Only for a processor made by `boom_dsp_create_full`
/// (on which `boom_dsp_set_params` means the same with the mode graphic).
void boom_dsp_set_sound(BoomDSP *_Nonnull dsp, const BoomSound *_Nonnull sound);

/// `boom_dsp_response` for the full processor: the gain in decibels that the bands or points, bass and treble give.
void boom_sound_response(
    const BoomSound *_Nonnull sound, double sampleRate,
    const double *_Nonnull frequencies, uint32_t count, double *_Nonnull decibels);

/// The largest gain of that curve between 20 Hz and 20 kHz, in decibels, and never below 0.
double boom_sound_peak_response(const BoomSound *_Nonnull sound, double sampleRate);

/// Keeps left and right apart on the two loudspeakers built into the device: only while the sound goes there, never over
/// headphones or other speakers. `amount`: 0 (off) ... 1. `degrees`: how far each loudspeaker stands to the side of straight
/// ahead, 8 to 30 (a phone held sideways about 11, a laptop 14 to 16). Any one control thread; both glide. It works with
/// `params.enabled` off, too, and rests while crossfeed or spatial are on. What both sides share passes bit for bit. Only for
/// a processor made by `boom_dsp_create_full`.
void boom_dsp_set_separation(BoomDSP *_Nonnull dsp, float amount, float degrees);

/// Loudness of the last three seconds as broadcasters measure it (ITU-R BS.1770, K-weighted, short-term), in LUFS.
typedef struct {
    /// What went into the amplifier, as loud as it would have been without the boost and without the full sound.
    float before;
    /// What came out of the limiter: the same three seconds.
    float after;
    /// False until three seconds have been heard, while the sound and the full sound are off, and when they were as good
    /// as silent.
    bool valid;
} BoomLoudness;

/// Any thread. A new value ten times a second.
BoomLoudness boom_dsp_loudness(BoomDSP *_Nonnull dsp);

#ifdef __cplusplus
}
#endif

#endif
