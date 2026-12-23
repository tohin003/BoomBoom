#!/usr/bin/env python3
"""Makes Packages/BoomEngine/Sources/CBoomAudio/BoomSeparationFilters.h from BoomHRIR.c.

    uv run --with numpy python Tools/HRIR/make_separation.py

One filter for each angle at which a device's own two loudspeakers may stand. It works on half the difference of the two
sides: added to the left and taken from the right, it silences the far loudspeaker at each ear of the dummy head. Each is the
least-squares answer over the head in its place and moved a little (5 cm aside, 10 cm nearer and farther, 3 degrees off),
held back at every frequency by two limits: the sides rise by at most 6 dB, and a sound on one side reaches its own ear
no more than 0.7 dB quieter and 3.4 dB louder than without the filter.
"""
import math, pathlib, re
import numpy as np

RATE, TAPS, AHEAD, SIZE = 48000, 192, 24, 4096
ANGLES = [8, 10, 12, 14, 16, 18, 20, 23, 26, 30]
MOST_SIDE, NEAR_LOW, NEAR_HIGH = 6.0, -0.7, 3.4      # dB
# Half the distance between the loudspeakers, in cm, for a phone, a 14 and a 16 inch laptop, an iMac and a pair on a desk.
HALF = ([8, 11, 14, 16, 19, 30], [7, 7, 14, 16, 20, 60])
SOURCE = pathlib.Path(__file__).resolve().parents[2] / "Packages/BoomEngine/Sources/CBoomAudio"
hertz = np.fft.rfftfreq(SIZE, 1 / RATE)


def recordings():
    text = (SOURCE / "BoomHRIR.c").read_text()
    text = re.sub(r"//.*", "", text[text.index("{", text.index("boom_hrir[")):])
    values = np.array([float(x) for x in re.findall(r"-?\d+\.\d+(?:e[-+]?\d+)?", text)])
    return np.fft.rfft(values.reshape(37, 2, 144), SIZE, axis=2)


recorded = recordings()


def paths(degrees):
    """From a loudspeaker so far to the right to the left and the right ear: between two recordings in size and delay."""
    place = abs(degrees) / 5
    first, share = int(place), place % 1
    ratio = recorded[first + 1] / recorded[first]
    far, near = recorded[first] * np.exp(share * (np.log(np.abs(ratio)) + 1j * np.unwrap(np.angle(ratio), axis=1)))
    return [far, near] if degrees >= 0 else [near, far]


def seated(degrees, aside=0.0, away=0.0):
    """Left loudspeaker to left and right ear, right loudspeaker to left and right ear, the head moved so many cm."""
    half = np.interp(degrees, *HALF)
    distance = half / math.tan(math.radians(degrees))
    result = []
    for x in (-half - aside, half - aside):
        way = math.hypot(x, distance + away)
        size = math.hypot(half, distance) / way * np.exp(-2j * np.pi * hertz * way / 34300)
        result += [path * size for path in paths(math.degrees(math.atan2(x, distance + away)))]
    return result


def held(values, low, high):
    return values / np.abs(values) * np.clip(np.abs(values), low, high)


def design(degrees):
    grid = np.concatenate([np.geomspace(25, 24000, 300), np.arange(100, 24000, 125)])
    grid = np.unique(np.searchsorted(hertz, grid).clip(1, len(hertz) - 1))
    f = hertz[grid]
    weight = np.gradient(np.log(f)) / 0.02           # every octave counts alike
    inside = 1 / (1 + (350 / f) ** 6) / (1 + (f / 5000) ** 10)
    waves = np.exp(-2j * np.pi * np.outer(f, np.arange(TAPS) - AHEAD) / RATE)
    places = [(1, seated(degrees)), (0.25, seated(degrees, 5)), (0.25, seated(degrees, -5)), (0.17, seated(degrees, 0, 10)),
              (0.17, seated(degrees, 0, -10)), (0.4, seated(degrees - 3)), (0.4, seated(degrees + 3))]
    rows, wanted = [], []
    for share, four in places:
        ll, lr, rl, rr = [path[grid] for path in four]
        scale = np.sqrt(share * inside * weight) / np.abs(ll)
        rows.append((scale * (lr - rr) / 2)[:, None] * waves)
        wanted.append(-scale * lr)
    # Outside of where it is needed the filter fades to nothing.
    rows.append(np.sqrt(weight * (0.002 + 0.2 / (1 + (f / 350) ** 6) + 0.5 * (1 - 1 / (1 + (f / 5000) ** 10))))[:, None] * waves)
    wanted.append(np.zeros(len(f), complex))
    ll, lr, rl, rr = [path[grid] for path in places[0][1]]
    reach = (ll - rl) / 2 / ll
    pull = np.sqrt(5 * weight)
    limited = np.vstack([(pull * reach)[:, None] * waves, pull[:, None] * waves])
    ends = 30 * (np.maximum(0, (np.arange(TAPS) - (TAPS - 48)) / 48) ** 2 + np.maximum(0, 1 - np.arange(TAPS) / AHEAD) ** 2) + 1e-3
    matrix, wanted = np.vstack(rows), np.concatenate(wanted)
    matrix = np.vstack([matrix.real, matrix.imag, limited.real, limited.imag, np.diag(ends)])
    solve = np.linalg.solve(matrix.T @ matrix, matrix.T)
    most = 10 ** ((1.5 + (MOST_SIDE - 1.5) / (1 + (f / 5000) ** 6)) / 20)
    low, high = 10 ** (NEAR_LOW / 20), 10 ** (NEAR_HIGH / 20)
    k, owedNear, owedSide = 0 * waves[:, 0], 0, 0
    for _ in range(3000):                            # alternating directions: the least squares, then the limits
        near, side = 1 + reach * k, 1 + k
        toNear, toSide = held(near + owedNear, low, high), held(side + owedSide, 0, most)
        owedNear, owedSide = owedNear + near - toNear, owedSide + side - toSide
        limits = np.concatenate([pull * (toNear - owedNear - 1), pull * (toSide - owedSide - 1)])
        taps = solve @ np.concatenate([wanted.real, wanted.imag, limits.real, limits.imag, np.zeros(TAPS)])
        k = waves @ taps
    return taps


if __name__ == "__main__":
    lines = ["// Made by Tools/HRIR/make_separation.py from the recordings in BoomHRIR.c. Not to be edited by hand.", "",
             "#define SEPARATION_RATE %d" % RATE, "#define SEPARATION_TAPS %d" % TAPS,
             "/// The tap that belongs to the present: those before it look ahead.", "#define SEPARATION_AHEAD %d" % AHEAD,
             "#define SEPARATION_ANGLES %d" % len(ANGLES), "",
             "static const float kAngles[SEPARATION_ANGLES] = {%s};" % ", ".join(map(str, ANGLES)), "",
             "static const float kFilters[SEPARATION_ANGLES][SEPARATION_TAPS] = {"]
    for angle in ANGLES:
        taps = design(angle)
        lines.append("    {   // %d degrees" % angle)
        for at in range(0, TAPS, 8):
            lines.append("        " + " ".join("%.8ef," % tap for tap in taps[at:at + 8]))
        lines.append("    },")
    (SOURCE / "BoomSeparationFilters.h").write_text("\n".join(lines + ["};", ""]))
