# -*- coding: utf-8 -*-
import imp_script
import os
import unittest

S = imp_script.load(os.path.join(os.path.dirname(os.path.abspath(__file__)),
                                 "../../Sources/BeatKey/Resources/BeatKeyAbleton.py"))
BBM = [1, 96, 0, u"", 58, 61, 65]
GB = [1, 96, 0, u"", 54, 58, 61]
AB = [1, 96, 0, u"", 56, 60, 63]
DB = [1, 96, 0, u"", 61, 65, 68]
ADDR = ("127.0.0.1", 50000)


class ClipView(object):
    grid_quantization = 8
    grid_is_triplet = False


class Clip(object):
    def __init__(self, notes=(), end=4.0, looping=True, start=0.0, sig=(4, 4), midi=True, ptr=1, name=u"clip",
                 arrangement=False):
        self.notes = list(notes)
        self.selected = []
        self.view = ClipView()
        self.looping = looping
        self.start_marker = start
        self.end_marker = end
        self.loop_end = end
        self.signature_numerator, self.signature_denominator = sig
        self.is_midi_clip = midi
        self.is_audio_clip = not midi
        self.is_arrangement_clip = arrangement
        self.file_path = u"/x/b\u00e9at.wav"
        self.name = name
        self._live_ptr = ptr

    def state(self):
        return list(self.notes), list(self.selected), self.end_marker, self.loop_end

    def restore(self, state):
        self.notes, self.selected, self.end_marker, self.loop_end = list(state[0]), list(state[1]), state[2], state[3]

    def get_notes(self, time, pitch, span, pitches):
        return tuple(n for n in self.notes if time <= n[1] < time + span and pitch <= n[0] < pitch + pitches)

    def get_selected_notes(self):
        return tuple(self.selected)

    def deselect_all_notes(self):
        self.selected = []

    def replace_selected_notes(self, notes):
        self.notes = [n for n in self.notes if n not in self.selected] + list(notes)
        self.selected = list(notes)


class NewNote(object):
    def __init__(self, pitch, start_time, duration, velocity=100, mute=False):
        self.pitch, self.start_time, self.duration, self.velocity, self.mute = pitch, start_time, duration, velocity, mute


imp_script.fake_live(NewNote)


class NewClip(Clip):
    def _old(self, *_):
        raise AssertionError("Live 11 and up asks the user when a script calls this")

    get_notes = get_selected_notes = replace_selected_notes = _old

    def get_notes_extended(self, pitch, pitches, time, span):
        return [NewNote(*n) for n in Clip.get_notes(self, time, pitch, span, pitches)]

    def get_selected_notes_extended(self):
        return [NewNote(*n) for n in self.selected]

    def add_new_notes(self, specs):
        first = len(self.notes)
        self.notes += [(s.pitch, s.start_time, s.duration, s.velocity, s.mute) for s in specs]
        return tuple(range(first, len(self.notes)))

    def select_notes_by_id(self, ids):
        self.selected += [self.notes[i] for i in ids]


class DeafClip(Clip):
    def replace_selected_notes(self, notes):
        pass


class SongView(object):
    def __init__(self, clip):
        self.detail_clip = clip
        self.draw_mode = False


class Song(object):
    def __init__(self, clip):
        self.view = SongView(clip)
        self.tracks = [1, 2]
        self.last_event_time = 8.0
        self.tempo = 120.0
        self.history = []
        self.open = None

    def begin_undo_step(self):
        assert self.open is None
        self.open = self.view.detail_clip.state()

    def end_undo_step(self):
        self.history.append(self.open)
        self.open = None

    def undo(self):
        self.view.detail_clip.restore(self.history.pop())


class App(object):
    def __init__(self, shown=True, dialogs=0):
        self.shown = shown
        self.open_dialog_count = dialogs
        self.view = self

    def is_view_visible(self, name):
        return self.shown and name == "Detail/Clip"


class Rig(object):
    def __init__(self, clip, app=None):
        self.clip, self.song, self.app, self.desk = clip, Song(clip), app or App(), S.ChordDesk()

    def ask(self, address, args=()):
        return S.osc_decode(self.desk.handle(self.app, self.song, address, list(args)))

    def paste(self, chord, at):
        reply = self.ask("/beatkey/chord", chord)
        if reply[0] == "/beatkey/staged":
            copied = list(self.clip.selected)
            self.ask("/beatkey/unstage")
            self.song.begin_undo_step()
            first = min(n[1] for n in copied)
            self.clip.selected = [(n[0], n[1] - first + at) + n[2:] for n in copied]
            self.clip.notes += self.clip.selected
            self.song.end_undo_step()
        return reply

    def starts(self):
        return sorted(set(n[1] for n in self.clip.notes))


def note(pitch, time, length):
    return (pitch, time, length, 100, False)


class Staging(unittest.TestCase):
    def test_the_chord_waits_selected_past_everything_then_goes_away(self):
        r = Rig(Clip([note(60, 0.0, 1.0)]))
        self.assertEqual(r.ask("/beatkey/chord", BBM), ("/beatkey/staged", [68.0]))
        self.assertEqual(sorted(r.clip.selected), [(58, 68.0, 4.0, 96, False), (61, 68.0, 4.0, 96, False), (65, 68.0, 4.0, 96, False)])
        self.assertEqual(r.clip.loop_end, 4.0)
        self.assertEqual(r.ask("/beatkey/unstage"), ("/beatkey/unstaged", []))
        self.assertEqual((r.clip.notes, r.clip.selected), ([note(60, 0.0, 1.0)], []))
        self.assertEqual(r.song.history, [])

    def test_it_never_lands_on_far_notes(self):
        r = Rig(Clip([note(60, 100.0, 6.0)], end=128.0))
        self.assertEqual(r.ask("/beatkey/chord", BBM)[1], [132.0])

    def test_a_bar_is_the_clips_own(self):
        r = Rig(Clip(sig=(6, 8)))
        r.ask("/beatkey/chord", [2] + BBM[1:])
        self.assertEqual(set(n[2] for n in r.clip.selected), set([6.0]))

    def test_a_forgotten_chord_removes_itself(self):
        r = Rig(Clip())
        r.ask("/beatkey/chord", BBM)
        for _ in range(S.HELD_TICKS):
            r.desk.tick(r.app, r.song)
        self.assertEqual(r.clip.notes, [])
        self.assertEqual(r.ask("/beatkey/unstage")[0], "/beatkey/error")

    def test_asking_twice_leaves_one(self):
        r = Rig(Clip())
        r.ask("/beatkey/chord", BBM)
        r.ask("/beatkey/chord", GB)
        self.assertEqual(sorted(n[0] for n in r.clip.notes), [54, 58, 61])
        r.ask("/beatkey/unstage")
        self.assertEqual(r.clip.notes, [])


class Place(unittest.TestCase):
    def at(self, place, sig=(4, 4), grid=8, triplet=False):
        clip = Clip(sig=sig)
        clip.view.grid_quantization, clip.view.grid_is_triplet = grid, triplet
        return S.beats_at(clip, place)

    def test_bars_beats_sixteenths(self):
        self.assertEqual([self.at(p) for p in (u"1", u"1.3", u"2.1", u"18.2.3", u"-1", u"-1.2")], [0.0, 2.0, 4.0, 69.5, -4.0, -3.0])
        self.assertEqual(self.at(u"2.3", sig=(6, 8)), 4.0)

    def test_between_sixteenths_it_follows_the_grid(self):
        self.assertEqual(self.at(u"1.1.2+", grid=9), 0.375)
        self.assertAlmostEqual(self.at(u"1.1.2+", grid=7, triplet=True), 1 / 3.0)
        self.assertEqual(self.at(u"1.1.2+", grid=6), 0.25)

    def test_the_chord_goes_there(self):
        for kind in (Clip, NewClip):
            r = Rig(kind(end=16.0))
            self.assertEqual(r.ask("/beatkey/chord", [1, 96, 0, u"2.3", 60]), ("/beatkey/added", [6.0]))
            self.assertEqual(r.starts(), [6.0])

    def test_after_an_undo_the_next_chord_follows_what_is_left(self):
        r = Rig(NewClip(end=16.0))
        for pitch in (60, 64, 67):
            r.ask("/beatkey/chord", [1, 96, 0, u"1", pitch])
        r.song.undo()
        r.clip.selected = []
        self.assertEqual(r.ask("/beatkey/chord", [1, 96, 0, u"1", 72])[1], [8.0])
        r.clip.notes, r.clip.selected = [], []
        self.assertEqual(r.ask("/beatkey/chord", [1, 96, 0, u"1", 72])[1], [0.0])

    def test_a_drop_lands_where_it_was_dropped(self):
        r = Rig(NewClip(end=16.0))
        r.ask("/beatkey/chord", [1, 96, 0, u"1", 60])
        r.clip.selected = []
        self.assertEqual(r.ask("/beatkey/chord", [1, 96, 1, u"1", 64])[1], [0.0])

    def test_selected_notes_come_first(self):
        r = Rig(Clip([note(60, 0.0, 1.0)]))
        r.clip.selected = list(r.clip.notes)
        self.assertEqual(r.ask("/beatkey/chord", [1, 96, 0, u"1", 64])[1], [1.0])


class Landing(unittest.TestCase):
    def test_at_the_spot(self):
        r = Rig(Clip())
        r.paste(BBM, 2.0)
        self.assertEqual(r.ask("/beatkey/landed")[0], "/beatkey/landed")

    def test_far_away_is_taken_back(self):
        r = Rig(Clip())
        r.paste(BBM, 68.0)
        self.assertIn("lost the spot", r.ask("/beatkey/landed")[1][0])
        self.assertEqual(r.clip.notes, [])


class LiveElevenAndUp(unittest.TestCase):
    def test_four_pastes_make_four_bars(self):
        r = Rig(NewClip())
        replies = [r.paste(c, 0.0)[0] for c in (BBM, GB, AB, DB)]
        self.assertEqual(replies, ["/beatkey/staged"] + ["/beatkey/added"] * 3)
        self.assertEqual((r.starts(), r.clip.loop_end), ([0.0, 4.0, 8.0, 12.0], 16.0))


class Progression(unittest.TestCase):
    def test_four_pastes_make_four_bars_and_the_clip_grows(self):
        r = Rig(Clip())
        replies = [r.paste(c, 0.0)[0] for c in (BBM, GB, AB, DB)]
        self.assertEqual(replies, ["/beatkey/staged"] + ["/beatkey/added"] * 3)
        self.assertEqual(r.starts(), [0.0, 4.0, 8.0, 12.0])
        self.assertEqual((r.clip.loop_end, r.clip.end_marker), (16.0, 16.0))

    def test_one_undo_takes_one_chord(self):
        r = Rig(Clip())
        for c in (BBM, GB):
            r.paste(c, 0.0)
        r.song.undo()
        self.assertEqual((r.starts(), r.clip.loop_end), ([0.0], 4.0))
        r.song.undo()
        self.assertEqual((r.clip.notes, r.song.history), ([], []))

    def test_a_click_elsewhere_moves_it(self):
        r = Rig(Clip(end=32.0))
        r.paste(BBM, 0.0)
        r.clip.selected = []
        r.paste(GB, 16.0)
        r.paste(AB, 0.0)
        self.assertEqual(r.starts(), [0.0, 16.0, 20.0])

    def test_an_arrangement_clip_keeps_its_length_and_loops_the_whole_progression(self):
        for looping, loop_end in ((True, 8.0), (False, 4.0)):
            r = Rig(Clip(arrangement=True, looping=looping))
            for c in (BBM, GB):
                r.paste(c, 0.0)
            self.assertEqual((r.starts(), r.clip.end_marker, r.clip.loop_end), ([0.0, 4.0], 4.0, loop_end))

    def test_one_shot_clip_grows_by_its_end_marker(self):
        r = Rig(Clip(looping=False))
        for c in (BBM, GB):
            r.paste(c, 0.0)
        self.assertEqual((r.clip.end_marker, r.clip.loop_end), (8.0, 4.0))


class View(unittest.TestCase):
    def test_open_clip(self):
        r = Rig(Clip())
        _, (is_open, draw, chosen, _, why) = r.ask("/beatkey/view")
        self.assertEqual((is_open, draw, chosen, why), (1, 0, 0, u""))
        r.clip.selected = [note(60, 0.0, 1.0)]
        self.assertEqual(r.ask("/beatkey/view")[1][2], 1)

    def test_it_says_when_live_last_made_something(self):
        for change in (lambda r: setattr(r.song.view, "detail_clip", Clip(ptr=9)), lambda r: r.song.tracks.append(3),
                       lambda r: setattr(r.song, "last_event_time", 99.0), lambda r: setattr(r.app, "open_dialog_count", 1)):
            r = Rig(Clip())
            r.desk.tick(r.app, r.song)
            r.desk._marked -= 60
            self.assertGreater(r.ask("/beatkey/view")[1][3], 59)
            change(r)
            self.assertLess(r.ask("/beatkey/view")[1][3], 1)

    def test_draw_mode(self):
        r = Rig(Clip())
        r.ask("/beatkey/draw", [1])
        self.assertEqual(r.ask("/beatkey/view")[1][1], 1)
        r.ask("/beatkey/draw", [0])
        self.assertEqual(r.song.view.draw_mode, False)

    def test_nothing_open(self):
        _, (is_open, _, _, _, why) = Rig(None).ask("/beatkey/view")
        self.assertEqual(is_open, 0)
        self.assertIn("No clip is open", why)


class Refusals(unittest.TestCase):
    def said(self, rig, chord=BBM):
        address, args = rig.ask("/beatkey/chord", chord)
        self.assertEqual(address, "/beatkey/error")
        return args[0]

    def test_no_clip_open(self):
        self.assertIn("No clip is open", self.said(Rig(None)))
        self.assertIn("No clip is open", self.said(Rig(Clip(), App(shown=False))))

    def test_audio_clip(self):
        self.assertIn("audio", self.said(Rig(Clip(midi=False))))

    def test_live_dropped_the_notes(self):
        r = Rig(DeafClip())
        self.assertIn("did not take", self.said(r))
        self.assertEqual((r.song.open, r.song.history), (None, []))

    def test_bad_chords(self):
        for bad in ([], [1, 96], [0, 96, 0, u"", 60], [1, 96, 0, u"", 200], ["y", 96, 0, u"", 60]):
            self.assertTrue(self.said(Rig(Clip()), bad))


class Capabilities(unittest.TestCase):
    def test_live_picks_it_by_beat_keys_midi_port(self):
        got = S.get_capabilities()
        self.assertEqual((got["suggested_port_names"], got["auto_load"]), (["Beat Key"], True))
        self.assertEqual([p["direction"] for p in got["ports"]], ["in", "out"])


class OldMessages(unittest.TestCase):
    def ask(self, address, args=(), clip=None):
        return S.osc_decode(S.handle(Song(clip), address, list(args), 10))

    def test_ping_says_version_and_which_live(self):
        self.assertEqual(self.ask("/beatkey/ping"), ("/beatkey/pong", [u"2", 0, 10, os.getpid()]))

    def test_tempo(self):
        self.assertEqual(self.ask("/beatkey/set", [140.5, -1, u""]), ("/beatkey/ok", [140.5, -1, u""]))

    def test_selection_keeps_its_accents(self):
        self.assertEqual(self.ask("/beatkey/selection", clip=Clip(midi=False)), ("/beatkey/selection", [u"/x/b\u00e9at.wav"]))
        self.assertEqual(self.ask("/beatkey/selection")[0], "/beatkey/error")

    def test_unknown(self):
        self.assertEqual(self.ask("/nope"), ("/beatkey/error", [u"Unknown request /nope"]))


class Wire(unittest.TestCase):
    def test_round_trip(self):
        self.assertEqual(S.osc_decode(S.osc_encode("/beatkey/chord", BBM)), ("/beatkey/chord", BBM))
        self.assertEqual(S.osc_decode(S.osc_encode("/a", [u"café"])), ("/a", [u"café"]))

    def test_garbage(self):
        self.assertEqual(S.osc_decode(b"\x01\x02"), None)


class FakeSocket(object):
    def __init__(self, packets):
        self.packets, self.sent = list(packets), []

    def recvfrom(self, _):
        if not self.packets:
            raise S.socket.error("would block")
        return self.packets.pop(0), ADDR

    def sendto(self, packet, addr):
        self.sent.append((S.osc_decode(packet), addr))


class Surface(unittest.TestCase):
    def surface(self, packets, clip):
        desk = S.BeatKey.__new__(S.BeatKey)
        desk.logged, desk._sock, desk._chords, desk._major = [], FakeSocket(packets), S.ChordDesk(), 10
        song, app = Song(clip), App()
        desk.song, desk.application, desk.log_message = lambda: song, lambda: app, desk.logged.append
        return desk

    def test_a_chord_over_the_wire(self):
        d = self.surface([S.osc_encode("/beatkey/chord", BBM)], Clip())
        d.update_display()
        self.assertEqual(d._sock.sent, [(("/beatkey/staged", [68.0]), ADDR)])

    def test_the_old_messages_still_answer(self):
        d = self.surface([S.osc_encode("/beatkey/ping")], Clip())
        d.update_display()
        self.assertEqual(d._sock.sent[0][0][0], "/beatkey/pong")

    def test_a_failure_is_logged_and_answered(self):
        d = self.surface([S.osc_encode("/beatkey/chord", [1, 96, 0, u""])], Clip())
        d.update_display()
        self.assertEqual(d._sock.sent, [(("/beatkey/error", [u"The chord has no notes."]), ADDR)])
        self.assertEqual(d.logged, [u"Beat Key: The chord has no notes."])

    def test_a_broken_set_never_stops_the_script(self):
        d = self.surface([], Clip())
        d.song = lambda: 1 // 0
        d.update_display()
        self.assertEqual(len(d.logged), 1)

    def test_two_lives_listen_side_by_side(self):
        (a, first), (b, second) = S.open_port(), S.open_port()
        a.close()
        b.close()
        self.assertNotEqual(first, second)


if __name__ == "__main__":
    unittest.main()
