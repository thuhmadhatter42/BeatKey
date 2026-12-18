import sys
import unittest
from pathlib import Path

import numpy as np

ROOT = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(ROOT))

import bpm  # noqa: E402

try:
    import essentia.standard  # noqa: F401
    HAVE_ESSENTIA = True
except ImportError:
    HAVE_ESSENTIA = False

SR = 44100
NAMES = ['C', 'Db', 'D', 'Eb', 'E', 'F', 'Gb', 'G', 'Ab', 'A', 'Bb', 'B']
FM, BBM = (5, 'minor'), (10, 'minor')


def chord_notes(spec):
    name, _, bass = spec.partition('/')
    root = NAMES.index(name.rstrip('m'))
    third = 3 if name.endswith('m') else 4
    return [36 + NAMES.index(bass or name.rstrip('m'))] + [60 + (root + x) % 12 for x in (0, third, 7)]


def progression(specs, secs=40, bar=2.5):
    t = np.arange(int(SR * bar)) / SR
    env = np.minimum(1, t * 20) * np.exp(-t * 0.6)
    out = []
    for i in range(int(secs / bar)):
        y = np.zeros_like(t)
        for n in chord_notes(specs[i % len(specs)]):
            f = 440 * 2 ** ((n - 69) / 12)
            for h in (1, 2, 3, 4):
                y += np.sin(2 * np.pi * f * h * t) * (0.25 / h)
        out.append(y * env)
    y = np.concatenate(out)
    y = y + 0.03 * np.abs(y).max() * np.random.default_rng(7).standard_normal(len(y))
    return (y / np.abs(y).max() * 0.5).astype(np.float32)


def reading(specs):
    peaks = []
    H = bpm.hpcp_frames(progression(specs), peaks)
    return bpm.key_reading(H, peaks)["keys"]


def scores_with(top, second, r1, r2):
    s = {(pc, mode): 0.0 for pc in range(12) for mode in ('major', 'minor')}
    s[top], s[second] = r1, r2
    return s


class FifthApartRule(unittest.TestCase):
    def ungated(self, **levels):
        u = np.full(12, 0.5, dtype=np.float32)
        u[5] = 1.0
        for name, v in levels.items():
            u[NAMES.index(name)] = v
        return u

    def test_the_note_only_the_lower_key_holds_takes_it(self):
        self.assertEqual(bpm.audio_key_winner(scores_with(FM, BBM, 0.79, 0.71), self.ungated(G=0.12, Gb=0.40)), BBM)

    def test_the_note_only_the_upper_key_holds_keeps_it(self):
        self.assertEqual(bpm.audio_key_winner(scores_with(BBM, FM, 0.79, 0.71), self.ungated(G=0.40, Gb=0.12)), FM)

    def test_both_notes_heard_keeps_the_profile(self):
        self.assertEqual(bpm.audio_key_winner(scores_with(FM, BBM, 0.79, 0.71), self.ungated(G=0.30, Gb=0.50)), FM)

    def test_a_decisive_profile_is_never_overruled(self):
        self.assertEqual(bpm.audio_key_winner(scores_with(FM, BBM, 0.80, 0.63), self.ungated(G=0.05, Gb=0.60)), FM)

    def test_keys_not_a_fifth_apart_are_left_alone(self):
        self.assertEqual(bpm.audio_key_winner(scores_with(FM, (0, 'minor'), 0.79, 0.71), self.ungated(G=0.05, Gb=0.60)), FM)

    def test_the_winner_is_named_first_with_its_own_confidence(self):
        keys = bpm.top3_with_confidence(scores_with(FM, BBM, 0.79, 0.71), BBM, np.full(12, 0.5))
        self.assertEqual([k for k, _ in keys[:2]], ["Bbm", "Fm"])
        self.assertLess(keys[0][1], keys[1][1])


CHAMP_WINDOW = [1.3355, 0.65612, 1.5953, 0.78439, 1.1874, 0.74779, 0.87827, 2.3031, 0.78651, 1.075, 0.67319, 1.7861]


class ParallelKeyInTheList(unittest.TestCase):
    def names(self, pcp, heard):
        scores = bpm.key_scores(np.array(pcp), bpm.BGATE)
        winner = max(scores, key=scores.get)
        return [k for k, _ in bpm.top3_with_confidence(scores, winner, np.array(heard))]

    def test_champ_window_drops_g_minor_when_b_is_heard_over_b_flat(self):
        self.assertEqual(self.names(CHAMP_WINDOW, CHAMP_WINDOW), ["G", "C", "Em"])

    def test_equal_thirds_keep_the_parallel_key(self):
        heard = list(CHAMP_WINDOW)
        heard[10] = heard[11]
        self.assertEqual(self.names(CHAMP_WINDOW, heard), ["G", "C", "Gm"])

    def test_the_winners_confidence_does_not_move(self):
        s = scores_with((0, 'minor'), (0, 'major'), 0.80, 0.78)
        s[(7, 'minor')], s[(3, 'major')] = 0.60, 0.55
        heard = np.array([1, 0.3, 0.5, 0.9, 0.3, 0.5, 0.3, 0.8, 0.5, 0.3, 0.5, 0.3])
        keys = bpm.top3_with_confidence(s, (0, 'minor'), heard)
        before = bpm.top3_with_confidence(s, (0, 'minor'), np.zeros(12))
        self.assertEqual([k for k, _ in keys], ["Cm", "Gm", "Eb"])
        self.assertEqual([k for k, _ in before], ["Cm", "C", "Gm"])
        self.assertEqual(keys[0][1], before[0][1])
        self.assertEqual(keys[1][1], before[2][1])


class OneDistribution(unittest.TestCase):
    def test_percentages_are_each_keys_share_and_mode_blind(self):
        scores = bpm.key_scores(np.array(CHAMP_WINDOW), bpm.BGATE)
        flipped = {(pc, 'minor' if m == 'major' else 'major'): v for (pc, m), v in scores.items()}
        major = bpm.top3_with_confidence(scores, (7, 'major'), np.zeros(12))
        minor = bpm.top3_with_confidence(flipped, (7, 'minor'), np.zeros(12))
        self.assertEqual(major[0][1], minor[0][1])
        p = bpm.softmax_probs(sorted(scores.items(), key=lambda kv: -kv[1]))
        self.assertEqual(major[0][1], round(100 * float(p[0]), 1))
        self.assertLessEqual(sum(v for _, v in major), 100.0)


@unittest.skipUnless(HAVE_ESSENTIA, "needs essentia (the bundled analyzer Python)")
class SyntheticSongs(unittest.TestCase):
    def test_bb_minor_with_no_i_chord_over_an_f_pedal_reads_bb_minor(self):
        self.assertEqual(reading(['Gb/F', 'Ab/F', 'Ebm/F', 'Fm'])[0][0], "Bbm")

    def test_bb_minor_with_no_i_chord_reads_bb_minor(self):
        self.assertEqual(reading(['Gb/F', 'Ab/C', 'Ebm/F', 'Fm'])[0][0], "Bbm")

    def test_f_minor_with_a_phrygian_flat_two_over_its_tonic_reads_f_minor(self):
        self.assertEqual(reading(['Fm', 'Gb/F', 'Fm', 'Ebm/F'])[0][0], "Fm")

    def test_f_minor_with_a_flat_two_and_its_natural_two_reads_f_minor(self):
        self.assertEqual(reading(['Fm', 'Gb', 'Fm', 'Eb'])[0][0], "Fm")


if __name__ == "__main__":
    unittest.main()
