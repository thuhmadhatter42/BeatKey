/*
 * bkp.h: the Beat Key plug-in's instance layer (plan step 7, A3 "plugin/shared").
 *
 * One object, bkp_instance, that every format shim (AU, VST3, AAX) owns exactly one of.  The
 * shims know host types and nothing of the core; this layer knows the core (beatkey.h) and no host
 * types.  It owns, and nothing else does:
 *   - bring-up: the weights (bk_load_weights, once per process) and the analyzer for the host's rate
 *   - THE audio function (bkp_process): the tap into the core's ring, then the pass-through copy
 *   - bypass and the host-tempo slot (both audio-thread safe atomics)
 *   - the session state blob (pin, x2 / /2, last reading): encode / decode, version, size cap
 *   - the values the two buttons send (key in use, BPM in use) and their log lines
 *   - the "host died with Beat Key in it" marker (house kit crash catcher for a plug-in, A7)
 *   - the MIDI variant's note stream (plan step 15): when the key in use changes, the note-offs and
 *     note-ons every format puts on its MIDI output (bkp_midi_*)
 * Plain C API so the shims (C++ / Objective-C) and the SwiftUI face (step 9) call the same thing.
 *
 * Threads:
 *   bkp_process, bkp_set_host_tempo,                the AUDIO thread: no allocation, no lock, no log
 *   bkp_midi_process                                (the tripwire test proves it).
 *   bkp_host_tempo, bkp_bypass, bkp_midi,           any thread, lock-free.
 *   bkp_midi_route, bkp_midi_sounding
 *   everything else                                 any NON-audio thread (host main thread, UI); they
 *                                                   share one per-instance lock, never taken by the
 *                                                   audio thread.
 * bkp_prepare may be called while the host still calls bkp_process from the audio thread: the
 * analyzer is swapped out under a hand-over that never makes the audio thread wait.
 */
#ifndef BKP_H
#define BKP_H

#include <stddef.h>
#include <stdint.h>

#include "beatkey.h"

#ifdef __cplusplus
extern "C" {
#endif

typedef struct bkp_instance bkp_instance;

typedef struct bkp_config {
    const char *format;        /* "AU", "VST3", "AAX": for the log and the marker */
    const char *bundle_id;     /* the format bundle's CFBundleIdentifier: the weights are its
                                  Contents/Resources/deeptemp-k16-3.bkw */
    const char *weights_path;  /* tests: a weights file to use instead (NULL in the shims) */
    const char *host;          /* host bundle id or name; NULL = the main bundle's id, else the process name */
} bkp_config;

/* Never NULL unless out of memory.  An instance whose weights could not load still passes audio
 * through; bkp_status says why it does not analyze (the sentence the face shows). */
bkp_instance *bkp_create(const bkp_config *cfg);
/* The host is done with the instance (it no longer calls bkp_process).  May join the core's worker
 * when this was the last analyzer in the process (up to one reading, ~0.1-0.2 s). */
void bkp_destroy(bkp_instance *p);

/* The host's sample rate.  Creates the analyzer, or replaces it when the rate changed (the reading
 * so far is kept for the face and the state).  0 = ok; else the reason is in bkp_status and the log. */
int bkp_prepare(bkp_instance *p, double sample_rate);

/* AUDIO THREAD.  THE audio function of every format.  First (unless bypassed) pushes the inputs into
 * the analyzer, then copies in[c] to out[c] (in place is fine) and zeroes outputs that have no input.
 * f64 = 1: the buffers are double (VST3 kSample64), else float.  Never fails, never waits. */
void bkp_process(bkp_instance *p, const void *const *in, int n_in, void *const *out, int n_out,
                 uint32_t frames, int f64);

/* Bypass: audio still passes through untouched; the analyzer hears nothing while it is on. */
void bkp_set_bypass(bkp_instance *p, int on);
int bkp_bypass(const bkp_instance *p);

/* Host tempo (VST3 process context, AU host callback, AAX transport).  bpm <= 0 or not finite = unknown.
 * Setter: audio thread (or any).  Getter: any thread; returns 0 when unknown. */
void bkp_set_host_tempo(bkp_instance *p, double bpm);
double bkp_host_tempo(const bkp_instance *p);

/* The face's view of the instance: the core's newest snapshot, or, while the analyzer has none yet
 * (fresh session, after a rate change), the last reading the instance held or the session restored
 * (then has_reading = 1 and readings = 0). */
void bkp_snapshot(bkp_instance *p, bk_snapshot *out);
void bkp_new_song(bkp_instance *p);
int bkp_set_reading(bkp_instance *p, const bk_reading *r, const char *name, const char *how);
const char *bkp_reading_name(bkp_instance *p, char *buf, size_t cap);
/* One plain sentence: "" when analyzing, else why not (weights missing, no rate yet, ...). */
const char *bkp_status(bkp_instance *p, char *buf, size_t cap);

typedef void (*bkp_change_hook)(void);
void bkp_set_change_hook(bkp_change_hook hook);
int bkp_watch(bkp_instance *p, int on);
uint64_t bkp_changes(const bkp_instance *p);
double bkp_changes_taken(void);
void bkp_changed(bkp_instance *p);

/* ---- session choices ---- */
/* Pin a key (one of the 24 names the core reads out: bk_key_index), or
 * NULL / "" to unpin.  0 = ok, -1 = not a key name (logged, pin unchanged). */
int bkp_set_pin(bkp_instance *p, const char *key);
/* The pinned key into buf ("" = none). */
const char *bkp_pin(bkp_instance *p, char *buf, size_t cap);
int bkp_set_ruled_out(bkp_instance *p, uint32_t mask);
/* -1 = halve, 0 = as read, +1 = double.  0 = ok, -1 = refused (logged). */
int bkp_set_tempo_mult(bkp_instance *p, int mult);
int bkp_tempo_mult(bkp_instance *p);

/* ---- the two buttons: what they send ---- */
/* The key in use: the pin if set, else the detector's first.  0 = ok, -1 = nothing to send yet. */
int bkp_key_in_use(bkp_instance *p, char *buf, size_t cap);
/* The BPM in use: the refined BPM (else the whole one) with x2 / /2 applied.  0 = ok, -1 = none yet. */
int bkp_bpm_in_use(bkp_instance *p, double *bpm);
/* One log line per send: what ("BPM", "AUTO-TUNE"), the value sent, and the outcome sentence. */
void bkp_log_send(bkp_instance *p, const char *what, const char *value, int ok, const char *outcome);

/* ---- a whole clip (Pro Tools AudioSuite Analyze, plan step 14) ----
 * An instance that reads whole clips instead of playback: no live analyzer (do not call bkp_prepare), the
 * host hands the selection in windows on its offline thread, and at the end the core's file path
 * (bk_analyze_buffer, bpm.py's analyze_full) reads it, so the clip gets the answer the app gives the same audio.
 * The downmix is the core's live one (the plain mean of the channels; stereo = 0.5 * (L + R), MonoMixer's mix).
 * The reading becomes the instance's reading: the face, the two buttons and the session state use it as they
 * use a live one.  All calls: any NON-audio thread (the host's offline thread included); the analysis itself
 * runs outside the instance's lock, so the face keeps reading while it works. */
#define BKP_CLIP_MAX_SECS 7200          /* a selection longer than two hours is refused before any memory is taken */

/* Marks the instance as a whole-clip one (once, right after bkp_create). */
void bkp_use_clips(bkp_instance *p);
/* 0 = a live instance, 1 = a whole-clip instance, 2 = a whole-clip instance analyzing right now. */
int bkp_clip_state(bkp_instance *p);
/* A new selection: `frames` long (0 = the host did not say; the clip then grows as it comes) at `rate`.
 * Drops any unfinished clip.  0 = ok; -1 = refused (rate, length, memory), the reason in err and the log. */
int bkp_clip_begin(bkp_instance *p, double rate, uint64_t frames, char *err, size_t err_cap);
/* The next window: n channels (1..64) of `frames` floats.  Frames past the announced length are not kept.
 * Returns the frames kept; -1 = refused (no clip begun, bad arguments, a different channel count than the
 * clip's first window, memory, over BKP_CLIP_MAX_SECS), logged once per clip. */
long bkp_clip_add(bkp_instance *p, const float *const *ch, int n, uint32_t frames);
/* The frames held so far and the announced length (0 = not said); no clip = both 0. */
void bkp_clip_progress(bkp_instance *p, uint64_t *have, uint64_t *want);
/* Analyzes what was added and keeps the reading (out may be NULL).  `how` names the run for the one log line
 * ("AudioSuite Analyze").  The clip is released either way.  0 = a reading; -1 = refused (nothing added, too
 * short, not audio, the core's refusal), the reading the instance had is kept and the face says why. */
int bkp_clip_end(bkp_instance *p, const char *how, bk_reading *out, char *err, size_t err_cap);
/* Drops an unfinished clip (the host stopped the pass).  `why` goes to the log. */
void bkp_clip_cancel(bkp_instance *p, const char *why);
int bkp_clip_name_suffix(bkp_instance *p, char *buf, size_t cap);
/* ---- the MIDI variant (plan step 15, §Q2 default: the key in use as notes) ----
 * A second plug-in type (Beat Key MIDI: AU aumf, VST3 with an event output, AAX with a MIDI output node)
 * that is the same instance plus this.  While a key is in use (bkp_key_in_use's rule, one owner), its
 * chord is held on MIDI channel 1; when the key in use changes, the old chord's note-offs and the new
 * chord's note-ons go out at the start of the block; no key (none yet, New Song) or bypass = note-offs.
 * The chords are not this layer's: the shims pass the face's table (bkp_view_midi_enable, plugin/ui:
 * the app's Harmony, tonic triad in root position), indexed like bk_key_index.
 * AAX (the AAX shim's hook): call bkp_midi_process once per render with host_takes = 1 when the MIDI
 * output node is connected, and post each event to that node at its offset; nothing else is needed. */
#define BKP_MIDI_KEYS   24
#define BKP_MIDI_NOTES  6                       /* notes per chord at most */
#define BKP_MIDI_EVENTS 12                      /* 2 x BKP_MIDI_NOTES: bkp_midi_process writes at most this many */

typedef struct bkp_midi_event {
    uint32_t offset;                            /* sample offset in the block (always 0 today) */
    uint8_t  status;                            /* 0x90 note-on / 0x80 note-off, channel 1 */
    uint8_t  note;
    uint8_t  velocity;                          /* 0 on a note-off */
} bkp_midi_event;

/* Makes this instance the MIDI variant.  notes[k][0..count-1] = the chord for key index k (MIDI
 * numbers 0..127), count 1..BKP_MIDI_NOTES, velocity 1..127.  Non-audio thread, before the host
 * starts audio (the shims: their constructor).  0 = ok, -1 = refused (logged; the instance stays a
 * plain Beat Key and sends no MIDI). */
int bkp_midi_enable(bkp_instance *p, const uint8_t notes[BKP_MIDI_KEYS][BKP_MIDI_NOTES], int count, int velocity);
/* 1 = the MIDI variant. */
int bkp_midi(const bkp_instance *p);
/* AUDIO THREAD, once per block, after bkp_process.  host_takes = 1 when the host gave this block
 * somewhere to put MIDI (AU: an output callback is set; VST3: the event bus is active and the block
 * has an output event list; AAX: the output node).  Writes the block's events into ev (room for
 * BKP_MIDI_EVENTS) and returns how many (0 when nothing changed, or not the MIDI variant).  When
 * the host does not take MIDI, nothing is written and nothing is held. */
int bkp_midi_process(bkp_instance *p, int host_takes, bkp_midi_event *ev);
/* For the face: 0 = no block yet, 1 = the host takes MIDI, 2 = it does not. */
int bkp_midi_route(const bkp_instance *p);
/* For the face: the key index whose chord is held now, -1 = none. */
int bkp_midi_sounding(const bkp_instance *p);
void bkp_midi_log_route(bkp_instance *p);

/* ---- session state (the host's chunk) ---- */
#define BKP_STATE_MAGIC   0x53504B42u   /* "BKPS" little-endian */
#define BKP_STATE_VERSION 1
#define BKP_STATE_CAP     4096          /* any blob over this is refused before it is read */

/* Writes the state into buf.  Returns its length, or 0 when cap is too small (logged).
 * BKP_STATE_CAP bytes is always enough. */
size_t bkp_state_save(bkp_instance *p, uint8_t *buf, size_t cap);
/* Restores a saved state.  0 = ok.  -1 = refused (garbage, cut short, over the cap, newer version,
 * a value out of range); the instance keeps what it had, the reason goes to err and the log.
 * len 0 = the host has nothing saved: ok, nothing changes. */
int bkp_state_load(bkp_instance *p, const uint8_t *buf, size_t len, char *err, size_t err_cap);

/* ---- the instance's identity, for the face and the shims' log lines ---- */
const char *bkp_format(const bkp_instance *p);
/* The log through the core's one writer, with this instance's area ("AU 3f2a", ...).  NEVER from
 * the audio thread. */
void bkp_log(bkp_instance *p, const char *fmt, ...) __attribute__((format(printf, 2, 3)));

/* ---- failures the app's REPORT carries (house kit error logging) ----
 * A failure a person would report (the weights, an analyzer that would not start, an AudioSuite run
 * refused, a session state refused, MIDI refused) is written to plugin.log (bkp_log) AND handed to the
 * failure hook, which the Swift face installs when its binary loads (bkp_view.c -> bkp_face_failure,
 * plugin/ui/FaceBridge.swift) to write it as ONE beatkey.log line (PluginErrorLog).  `source` is one of
 * BKP_FAIL_* (PluginErrorLog.Source's raw values; face_test checks they match); `line` starts with the
 * instance's area ("AAX#2").  Any non-audio thread.  No hook (bkp_test's own, or none) = plugin.log only. */
#define BKP_FAIL_ANALYSIS   "analysis"
#define BKP_FAIL_AUDIOSUITE "audiosuite"
#define BKP_FAIL_STATE      "state-restore"
#define BKP_FAIL_MIDI       "midi"
typedef void (*bkp_failure_hook)(const char *source, const char *line);
void bkp_set_failure_hook(bkp_failure_hook hook);
/* One failure: its plugin.log line (bkp_log) and the hook's beatkey.log line, the same words. */
void bkp_fail(bkp_instance *p, const char *source, const char *fmt, ...) __attribute__((format(printf, 3, 4)));

#ifdef __cplusplus
}
#endif

#endif
