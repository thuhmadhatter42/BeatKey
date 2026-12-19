import json
import sys

SAME = {"C#": "Db", "Db": "C#", "F#": "Gb", "Gb": "F#", "G#": "Ab", "Ab": "G#", "D#": "Eb", "Eb": "D#",
        "A#": "Bb", "Bb": "A#"}


def split_key(k):
    k = k.strip()
    if " " in k:
        root, mode = k.split()
        return root, "m" if mode == "minor" else ""
    return (k[:-1], "m") if k.endswith("m") else (k, "")


def same_key(a, b):
    (ra, ma), (rb, mb) = split_key(a), split_key(b)
    return ma == mb and (ra == rb or SAME.get(ra) == rb)


def score(path, tsv):
    truth = [l.rstrip("\n").split("\t") for l in open(tsv) if l.strip()]
    ev = [json.loads(l) for l in open(path)]
    songs = [e for e in ev if e["ev"] == "song"]
    starts = [s["t"] for s in songs]
    splits = [e for e in ev if e["ev"] in ("boundary", "reset")]
    used, missed, late = set(), [], []
    for i, s in enumerate(songs[1:], 1):
        t, gap = starts[i], s["gap_before"]
        hit = [k for k, e in enumerate(splits)
               if (e["ev"] == "boundary" and t - 1 <= e["t"] <= t + 15)
               or (e["ev"] == "reset" and t - max(gap, 12) - 1 <= e["t"] <= t + 15)]
        used.update(hit[:1])
        if gap >= 3:
            continue
        if hit:
            late.append(round(splits[hit[0]]["t"] - t, 1))
        else:
            missed.append(f"{i}:{truth[i - 1][0]}->{truth[i][0]}")

    def song_at(t):
        return max(i for i, s in enumerate(starts) if s <= t + 1e-9)

    false = [f"{song_at(e['t'])}:{truth[song_at(e['t'])][0]}@{e['t'] - starts[song_at(e['t'])]:.1f}s"
             for k, e in enumerate(splits) if k not in used and e["ev"] == "boundary"]
    n = bpm_ok = key_ok = flips = 0
    prev = None
    for e in ev:
        if e["ev"] in ("boundary", "reset"):
            prev = None
        if e["ev"] != "reading":
            continue
        if prev is not None and e["key"] != prev:
            flips += 1
        prev = e["key"]
        i = song_at(e["t"])
        if e["t"] - starts[i] < 30:
            continue
        n += 1
        tb = float(truth[i][2])
        bpm_ok += bool(e["bpm"]) and abs(float(e["bpm"]) - tb) <= 0.04 * tb
        key_ok += same_key(e["key"], truth[i][3])
    return {"changes": len(late) + len(missed), "missed": len(missed), "false_splits": len(false),
            "bpm_right_30s": round(100 * bpm_ok / max(n, 1), 1), "key_right_30s": round(100 * key_ok / max(n, 1), 1),
            "key_flips": flips, "readings_30s": n, "missed_list": missed, "false_list": false, "late_s": late}


if __name__ == "__main__":
    for p in sys.argv[2:]:
        print(p, json.dumps(score(p, sys.argv[1])))
