import collections
import os
import socket
import struct
import time

VERSION = "2"
PORTS = range(11041, 11049)
MIDI_PORT = "Beat Key"
HELD_TICKS = 30
FAR = 64.0


class Refused(Exception):
    pass


def _bytes(text):
    return text if isinstance(text, bytes) else (u"%s" % (text,)).encode("utf-8")


def _pad(b):
    b += b"\0"
    return b + b"\0" * (-len(b) % 4)


def osc_encode(address, args=()):
    tags = ","
    body = b""
    for a in args:
        if isinstance(a, bool):
            a = int(a)
        if isinstance(a, int):
            tags += "i"
            body += struct.pack(">i", a)
        elif isinstance(a, float):
            tags += "f"
            body += struct.pack(">f", a)
        else:
            tags += "s"
            body += _pad(_bytes(a))
    return _pad(_bytes(address)) + _pad(_bytes(tags)) + body


def _read_str(data, i):
    end = data.index(b"\0", i)
    return data[i:end].decode("utf-8", "replace"), (end + 4) & ~3


def osc_decode(data):
    try:
        address, i = _read_str(data, 0)
        if not address.startswith("/"):
            return None
        if i >= len(data):
            return address, []
        tags, i = _read_str(data, i)
        args = []
        for t in tags[1:]:
            if t == "i":
                args.append(struct.unpack(">i", data[i:i + 4])[0])
                i += 4
            elif t == "f":
                args.append(struct.unpack(">f", data[i:i + 4])[0])
                i += 4
            elif t == "s":
                s, i = _read_str(data, i)
                args.append(s)
            else:
                return None
        return address, args
    except (ValueError, struct.error, IndexError):
        return None


def error_text(e):
    try:
        return u"%s" % (e,)
    except UnicodeError:
        return repr(e)


def refusal(e):
    return osc_encode("/beatkey/error", [error_text(e)])


def has_scale(song):
    return hasattr(song, "scale_name") and hasattr(song, "root_note")


def pong(song, live_major):
    return osc_encode("/beatkey/pong", [VERSION, int(has_scale(song)), int(live_major), os.getpid()])


def set_song(song, args):
    tempo = float(args[0]) if len(args) > 0 else 0.0
    root = int(args[1]) if len(args) > 1 else -1
    scale = str(args[2]) if len(args) > 2 else ""
    if tempo > 0:
        song.tempo = max(20.0, min(999.0, tempo))
    if has_scale(song):
        if 0 <= root <= 11:
            song.root_note = root
        if scale:
            song.scale_name = scale
        return osc_encode("/beatkey/ok", [float(song.tempo), int(song.root_note), song.scale_name])
    return osc_encode("/beatkey/ok", [float(song.tempo), -1, ""])


def selected_audio(song):
    clip = song.view.detail_clip
    if clip is None:
        raise Refused("No clip is open in the Detail View. Click an audio clip first.")
    if not getattr(clip, "is_audio_clip", False):
        raise Refused("The selected clip is MIDI. Select an audio clip.")
    if not clip.file_path:
        raise Refused("Live gave no file for this clip.")
    return osc_encode("/beatkey/selection", [clip.file_path])


def handle(song, address, args, live_major=0):
    try:
        if address == "/beatkey/ping":
            return pong(song, live_major)
        if address == "/beatkey/set":
            return set_song(song, args)
        if address == "/beatkey/selection":
            return selected_audio(song)
        raise Refused("Unknown request " + address)
    except Exception as e:
        return refusal(e)


Chord = collections.namedtuple("Chord", "bars velocity exact at pitches")


def read_chord(args):
    if len(args) < 5:
        raise Refused("The chord has no notes.")
    chord = Chord(int(args[0]), int(args[1]), bool(args[2]), args[3], tuple(int(p) for p in args[4:]))
    if chord.bars <= 0 or not all(0 <= p <= 127 for p in chord.pitches):
        raise Refused("The chord is not playable.")
    return chord


def open_midi_clip(app, song):
    clip = song.view.detail_clip if app.view.is_view_visible("Detail/Clip") else None
    if clip is None:
        raise Refused("No clip is open in Live. Double-click a MIDI clip, then try again.")
    if not clip.is_midi_clip:
        raise Refused("The open clip is audio. Open a MIDI clip, then try again.")
    return clip


def bar_beats(clip):
    return clip.signature_numerator * 4.0 / clip.signature_denominator


def grid_beats(clip):
    size = {6: 1.0, 7: 0.5, 8: 0.25, 9: 0.125}.get(int(clip.view.grid_quantization), 0.25)
    return size * 2 / 3 if clip.view.grid_is_triplet else size


def beats_at(clip, place):
    parts = [int(n) for n in place.rstrip("+").split(".")] + [1, 1]
    bar, beat, sixteenth = parts[:3]
    start = (bar - 1 if bar > 0 else bar) * bar_beats(clip) + (beat - 1) * 4.0 / clip.signature_denominator + (sixteenth - 1) * 0.25
    if not place.endswith("+"):
        return start
    grid = grid_beats(clip)
    snapped = (int(start / grid + 0.001) + 1) * grid
    return snapped if snapped < start + 0.25 else start


Note = collections.namedtuple("Note", "pitch start length")


def is_new_live(clip):
    return hasattr(clip, "add_new_notes")


def plain(note):
    return Note(note.pitch, note.start_time, note.duration) if hasattr(note, "pitch") else Note(*note[:3])


def selected_notes(clip):
    return [plain(n) for n in (clip.get_selected_notes_extended() if is_new_live(clip) else clip.get_selected_notes())]


def all_notes(clip):
    if is_new_live(clip):
        return [plain(n) for n in clip.get_notes_extended(0, 128, -100000.0, 200000.0)]
    return [plain(n) for n in clip.get_notes(-100000.0, 0, 200000.0, 128)]


def last_end(notes):
    return max(n.start + n.length for n in notes)


def past_everything(clip):
    ends = [FAR, clip.end_marker, clip.loop_end] + [n.start + n.length for n in all_notes(clip)]
    bar = bar_beats(clip)
    return (int(max(ends) / bar) + 1) * bar


def write_notes(clip, chord, start):
    length = chord.bars * bar_beats(clip)
    clip.deselect_all_notes()
    if is_new_live(clip):
        from Live.Clip import MidiNoteSpecification
        clip.select_notes_by_id(clip.add_new_notes(tuple(
            MidiNoteSpecification(pitch=p, start_time=start, duration=length, velocity=chord.velocity, mute=False)
            for p in chord.pitches)))
    else:
        clip.replace_selected_notes(tuple((p, start, length, chord.velocity, False) for p in chord.pitches))
    return start + length


def selected_pitches(clip, start):
    return set(n.pitch for n in selected_notes(clip) if abs(n.start - start) < 0.01)


def grow(clip, end):
    if clip.end_marker < end and not getattr(clip, "is_arrangement_clip", False):
        clip.end_marker = end
    if clip.looping and clip.loop_end < end:
        clip.loop_end = end


def in_one_undo_step(song, work):
    song.begin_undo_step()
    try:
        return work()
    finally:
        song.end_undo_step()


def identity(thing):
    return None if thing is None else getattr(thing, "_live_ptr", id(thing))


class Chain(object):
    def __init__(self, clip, at):
        self.clip, self.at, self.chords = identity(clip), at, []

    def is_at(self, clip, at):
        return bool(at) and (self.clip, self.at) == (identity(clip), at)

    def end(self, clip):
        there = set((n.pitch, round(n.start, 2)) for n in all_notes(clip))
        self.chords = [c for c in self.chords if there.issuperset((p, round(c[0], 2)) for p in c[2])]
        return max(c[1] for c in self.chords) if self.chords else None


class ChordDesk(object):
    def __init__(self):
        self._chain = Chain(None, None)
        self._held = 0
        self._far = None
        self._mark = None
        self._marked = 0.0

    def view(self, app, song):
        try:
            clip, why = open_midi_clip(app, song), u""
        except Refused as e:
            clip, why = None, error_text(e)
        self.watch(app, song)
        chosen = 0 if clip is None else len(selected_notes(clip))
        return osc_encode("/beatkey/view", [int(clip is not None), int(bool(song.view.draw_mode)), chosen,
                                            time.time() - self._marked, why])

    def draw(self, song, on):
        song.view.draw_mode = bool(on)
        return osc_encode("/beatkey/ok")

    def chord(self, app, song, args):
        chord = read_chord(args)
        self.put_back(song)
        clip = open_midi_clip(app, song)
        selected = selected_notes(clip)
        known = bool(selected or chord.at)
        if chord.exact or not self._chain.is_at(clip, chord.at):
            self._chain = Chain(clip, chord.at)
        if selected:
            start = last_end(selected)
        elif known:
            start = self._chain.end(clip)
            start = beats_at(clip, chord.at) if start is None else start
        else:
            start = past_everything(clip)

        def work():
            end = write_notes(clip, chord, start)
            if known:
                self._chain.chords.append((start, end, chord.pitches))
                grow(clip, end)

        in_one_undo_step(song, work)
        took = selected_pitches(clip, start).issuperset(chord.pitches)
        if not took or not known:
            self._held = HELD_TICKS
            self._far = start
        if not took:
            self.put_back(song)
            raise Refused("Live did not take the notes.")
        return osc_encode("/beatkey/added" if known else "/beatkey/staged", [float(start)])

    def landed(self, app, song):
        clip = open_midi_clip(app, song)
        if self._far is not None and any(n.start >= self._far - 0.01 for n in all_notes(clip)):
            song.undo()
            raise Refused("Live lost the spot you clicked. Click it again, then paste.")
        return osc_encode("/beatkey/landed")

    def put_back(self, song):
        if self._held:
            self._held = 0
            song.undo()

    def unstage(self, song):
        if not self._held:
            raise Refused("Live lost the chord. Try again.")
        self.put_back(song)
        return osc_encode("/beatkey/unstaged")

    def watch(self, app, song):
        mark = (identity(song.view.detail_clip), len(song.tracks), song.last_event_time, getattr(app, "open_dialog_count", 0))
        if mark != self._mark:
            self._mark, self._marked = mark, time.time()

    def tick(self, app, song):
        self.watch(app, song)
        if self._held == 1:
            self.put_back(song)
        elif self._held:
            self._held -= 1

    def handle(self, app, song, address, args):
        try:
            if address == "/beatkey/view":
                return self.view(app, song)
            if address == "/beatkey/draw":
                return self.draw(song, args[0])
            if address == "/beatkey/chord":
                return self.chord(app, song, args)
            if address == "/beatkey/landed":
                return self.landed(app, song)
            if address == "/beatkey/unstage":
                return self.unstage(song)
        except Exception as e:
            return refusal(e)
        return None


def get_capabilities():
    from _Framework import Capabilities as c
    both = [c.NOTES_CC, c.SCRIPT]
    return {"suggested_port_names": [MIDI_PORT], c.PORTS_KEY: [c.inport(props=both), c.outport(props=both)], c.AUTO_LOAD_KEY: True}


def open_port():
    for port in PORTS:
        s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
        try:
            s.bind(("127.0.0.1", port))
            s.setblocking(False)
            return s, port
        except socket.error:
            s.close()
    raise Refused("every port from %d to %d is taken" % (PORTS[0], PORTS[-1]))


try:
    from _Framework.ControlSurface import ControlSurface
except ImportError:
    ControlSurface = object


class BeatKey(ControlSurface):
    def __init__(self, c_instance):
        ControlSurface.__init__(self, c_instance)
        self._sock = None
        self._chords = ChordDesk()
        try:
            self._sock, port = open_port()
            self._log(u"script %s listening on 127.0.0.1:%d" % (VERSION, port))
        except Exception as e:
            self._log(u"could not listen: %s" % error_text(e))
        try:
            self._major = int(self.application().get_major_version())
        except Exception as e:
            self._major = 0
            self._log(u"could not read Live's version: %s" % error_text(e))

    def _log(self, text):
        self.log_message((u"Beat Key: %s" % text).encode("ascii", "replace").decode("ascii"))

    def update_display(self):
        ControlSurface.update_display(self)
        if self._sock is None:
            return
        try:
            self._read()
            self._chords.tick(self.application(), self.song())
        except Exception as e:
            self._log(error_text(e))

    def _read(self):
        for _ in range(16):
            try:
                data, addr = self._sock.recvfrom(65536)
            except socket.error:
                return
            msg = osc_decode(data)
            if msg is not None:
                self._take(msg[0], msg[1], addr)

    def _take(self, address, args, addr):
        reply = self._chords.handle(self.application(), self.song(), address, args)
        self._reply(reply or handle(self.song(), address, args, self._major), addr)

    def _reply(self, packet, addr):
        address, args = osc_decode(packet)
        if address == "/beatkey/error":
            self._log(args[0])
        try:
            self._sock.sendto(packet, addr)
        except Exception as e:
            self._log(u"reply failed: %s" % error_text(e))

    def disconnect(self):
        if self._sock is not None:
            self._sock.close()
            self._sock = None
        ControlSurface.disconnect(self)


def create_instance(c_instance):
    return BeatKey(c_instance)
