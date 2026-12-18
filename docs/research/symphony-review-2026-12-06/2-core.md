# Symphony review 2: the analysis core (core/) and its callers

Repo /Volumes/J2023/10-dev/beatkey, branch main, HEAD 6c2534f (0.1.85). Read-only: nothing edited, built, run or committed. Hashes are from `git log` / `git blame` in this repo.

The whole of `core/` landed after the 2026-11-10 review (first commit a8d2c8d, 2026-11-19; 10 commits since), so nothing here was in that review and none of its findings are repeated. Every file below was read top to bottom. The callers were read where they touch `beatkey.h`: `app/Sources/BeatKey/Core.swift`, `app/Sources/BeatKey/Live/CoreLive.swift`, and the core-facing parts of `plugin/shared/bkp.cpp` (live hand-over, snapshot, clip end, MIDI process).

## Coverage table

| File | Lines | Read fully | Verdict |
|---|---|---|---|
| core/include/beatkey.h | 175 | yes | 1 finding (8, stale docs) |
| core/src/api.cpp | 241 | yes | 1 finding (2) |
| core/src/worker.h / worker.cpp | 61 / 249 | yes | 2 findings (1, 7) |
| core/src/live.h / live.cpp | 83 / 171 | yes | 1 finding (4) |
| core/src/ring.h | 77 | yes | clean |
| core/src/log.h / log.cpp | 33 / 158 | yes | clean (part of finding 1: its statics too) |
| core/src/key.h / key.cpp | 54 / 223 | yes | clean |
| core/src/midi.h / midi.cpp | 30 / 202 | yes | 1 note (10, parity tolerance) |
| core/src/hpcp.h / hpcp.cpp | 40 / 258 | yes | clean |
| core/src/boundary.h / boundary.cpp | 77 / 254 | yes | clean |
| core/src/tempocnn.h / tempocnn.cpp | 41 / 325 | yes | clean |
| core/src/mel.h / mel.cpp | 30 / 134 | yes | clean (clock-seeded noise is documented parity with essentia) |
| core/src/fft.h / fft.cpp | 41 / 56 | yes | clean |
| core/src/file.h / file.cpp | 39 / 33 | yes | 1 finding (8, stale docs) |
| core/src/resample.h / resample.cpp | 23 / 28 | yes | clean |
| core/src/refine.h / refine.cpp | 19 / 79 | yes | clean |
| core/src/np.h, sane.h, error.h | 110, 27, 20 | yes | clean |
| core/build.sh | 57 | yes | 1 finding (6) |
| core/test.sh, parity.sh, soak.sh | 61, 53, 32 | yes | clean |
| core/test/core_test.cpp | 583 | yes | clean |
| core/test/soak.cpp, parity_dump.cpp | 214, 252 | yes | clean |
| core/test/parity.py | 387 | yes | 1 finding (9) |
| core/test/tripwire.c, midi_dump.c | 33, 35 | yes | clean |
| core/tools/make_weights.py | 67 | yes | clean |
| app/Sources/BeatKey/Core.swift | 232 | yes | clean |
| app/Sources/BeatKey/Live/CoreLive.swift | 171 | yes | 2 findings (1, 11) |
| plugin/shared/bkp.cpp (core-facing parts: 215-330, 395-530, 755-775, 925-997) | 997 | parts | 2 findings (3, 5) |

Marble count: of the 9 core source pairs touched by the live path (api, worker, live, ring, log), 3 carry a finding (worker, api, live). The DSP files (key, hpcp, boundary, tempocnn, mel, fft, refine, resample, midi) are clean: one owner each, no stacks. The cracks cluster in the threading/lifetime layer, so that layer as a whole is the suspect bag.

## Findings

### 1. [Now] Quitting the app while Listen is on can abort it: the worker's globals are destroyed by exit() under a live thread
- **Where:** core/src/worker.cpp:58-61 (`g_mu`, `g_list`, `g_thread`, `g_stop` as plain namespace-scope statics); core/src/log.cpp:22-27 (same for the log's `g_mu`, `g_dir`); caller app/Sources/BeatKey/Live/CoreLive.swift:156-165 (`close()` is `queue.async`), app/Sources/BeatKey/Live/LiveSession.swift:465-470 (quit observer calls `stop` then returns).
- **What is wrong:** the worker thread's state lives in C++ statics that `exit()` destroys. On quit, LiveSession's willTerminate observer calls `stop` -> `teardown` -> `pipe.close()`, which only *queues* `bk_analyzer_destroy` on CoreLive's queue and returns. AppKit then calls `exit()`. Nothing orders the queued destroy before `exit()`.
- **Concrete failure:** Listen on -> Cmd-Q. If `exit()` runs its static destructors before the queued block has moved `g_thread` out, `~std::thread` on a joinable thread calls `std::terminate` (abort, "Beat Key quit unexpectedly"). If the block is mid-`join()`, the worker wakes and locks `g_mu` (worker.cpp:209) or log.cpp's `g_mu` after they were destroyed: locking a destroyed mutex throws inside the thread -> terminate. The same applies to any host that calls `exit()` with a plug-in instance still open.
- **Evidence:** blame a8d2c8d (worker statics), ce062b8 (CoreLive close async). Code path verified; not reproduced, and no Beat Key crash report exists in ~/Library/Logs/DiagnosticReports on this Mac since 2026-11-19. It is a race, so its rate is unknown.
- **FIXABLE-OBVIOUS:** yes. Fix at the source, in the core: hold the worker's and the log's process-wide state in one heap object that is created once and never destroyed (`static State &st = *new State;`), so `exit()` has nothing to tear down under the worker. No app change needed; the async close may then finish or not at exit without harm.

### 2. [Next] The snapshot seqlock's reader has no fence: a torn snapshot can be accepted on Apple silicon
- **Where:** core/src/api.cpp:219-224.
- **What is wrong:** the reader does `seq.load(acquire)`, a plain `memcpy` of the snapshot, then `seq.load(acquire)` again. An acquire load only keeps *later* accesses after it; the `memcpy`'s loads may complete after the second `seq` load. The standard seqlock reader needs `std::atomic_thread_fence(std::memory_order_acquire)` between the copy and the re-check.
- **Concrete failure:** on arm64 the UI (or the MIDI variant's audio thread, finding 3) reads `seq` even, copies, the worker publishes mid-copy, the re-check still sees the old even value because it was satisfied before the late copy loads: the caller gets keys from one reading and percent/BPM from the next, or `song` from after a boundary with `reading_song` from before. Rare (a few hundred bytes copied at 50 ms polls), but it is exactly what the seqlock exists to prevent.
- **Evidence:** blame a8d2c8d. Writer side (worker.cpp:63-67, `fetch_add(acq_rel)`, store, `fetch_add(release)`) is correct; only the reader lacks the fence.
- **FIXABLE-OBVIOUS:** yes. Add `std::atomic_thread_fence(std::memory_order_acquire);` after the `memcpy` and make the re-check `relaxed`.

### 3. [Next] The MIDI variant reads the seqlock on the real-time audio thread and spins on a low-priority writer
- **Where:** plugin/shared/bkp.cpp:299-310 (`key_now_audio`, called from `bkp_midi_process` line 765 on every audio block) -> core/src/api.cpp:219-221 (`if (before & 1) continue;` spins with no bound).
- **What is wrong:** `beatkey.h` promises `bk_analyzer_snapshot` "safe from the UI thread at any rate"; it does not say audio thread, and its reader can spin. The only writer is the worker at QoS UTILITY (worker.cpp:33-35), which the soak measured starved for up to 8.6 s on a loaded Mac (worker.cpp:29-32 comment).
- **Concrete failure:** Beat Key MIDI on a track, Mac under load: the worker is preempted between its two `fetch_add`s (seq odd), the audio thread enters `key_now_audio`, and spins until the UTILITY thread is scheduled again. The audio thread misses its deadline: a dropout / host CPU overload for as long as the worker is starved.
- **Evidence:** blame 60e7212 (key_now_audio, 2026-11-19) on top of a8d2c8d (reader). The tripwire test (core/test/tripwire.c) counts allocations and locks only; a spin is invisible to it, and core_test never runs the snapshot on the armed thread.
- **FIXABLE-OBVIOUS:** no. Needs a choice of mechanism: e.g. the worker publishes the newest key index in one `std::atomic<int>` beside the snapshot, read through a new audio-safe `bk_analyzer_key_index()`, and the audio thread never touches the seqlock. That is a header change.

### 4. [Someday] Changing the silence gap during a silence can leave `silent` stuck at 1
- **Where:** core/src/live.cpp:57-85; set_gap at core/src/live.h:51 and worker.cpp:154-158.
- **What is wrong:** the Silence event fires when the run *crosses* the gap (line 60); the Sound event fires only if the run is still `>= gap_` when sound returns (line 78). The two compare against `gap_` at different moments, so a gap that changes in between breaks the pair.
- **Concrete failure:** gap 3 s, 4 s of silence: Silence + Reset at 3 s (`snap.silent = 1`). `bk_analyzer_set_silence_gap(a, 10)` at 3.5 s. Sound returns at 4 s: `4 >= 10` is false, no Sound event, `snap.silent` stays 1 while music plays, until a 10 s silence ends. Lowering the gap mid-silence does the mirror image (a Sound with no Silence).
- **Reachability:** latent today. The app sets the gap once, right after create, before any audio (CoreLive.swift:119); the plug-ins never set it. The header (beatkey.h:164-167) invites changing it at any time.
- **Evidence:** blame ce062b8 (set_gap and the `>= gap_` comparison) on a8d2c8d.
- **FIXABLE-OBVIOUS:** yes. Keep one `bool silenced_` set when the Silence event is emitted and cleared by the Sound event; emit Sound on `silenced_`, not on `silent_run_ >= gap_`. With a fixed gap this is identical to bpm.py, so the stream goldens still hold.

### 5. [Someday] Two writers of the plug-in's held reading: the clip path bypasses `set_held`
- **Where:** plugin/shared/bkp.cpp:975-977 writes `p->held = r; p->has_held = true;` directly; the owner is `set_held` (lines 283-287), whose comment says the held reading changes "only here" so `held_idx` (the audio thread's copy of the key) stays true.
- **Layers, oldest first:** b86c5e1 (AudioSuite clip end writes `held` directly), then 60e7212 (set_held + `held_idx` added for the MIDI variant; the clip path was not moved onto it).
- **Concrete failure:** an AudioSuite clip read leaves `held_idx` at the previous key. Not reachable today: AudioSuite is only described in the non-MIDI AAX build (plugin/aax/beatkey_aax_describe.cpp:152-156), and only the MIDI build reads `held_idx`. It becomes a wrong-chord bug the day a MIDI build gets a clip path.
- **FIXABLE-OBVIOUS:** yes. Replace lines 976-977 with `set_held(p, true, r);`.

### 6. [Someday] core/build.sh archives every .o in obj/, not the list it just compiled, and hides libtool's exit status
- **Where:** core/build.sh:52-54.
- **What is wrong:** the compile loop names its 14 + 4 sources, but libtool takes `"$OBJ"/*.o`. A source dropped from the list leaves its old object in `build.noindex/obj/`, and it goes into `libbeatkey.a` (duplicate or dead symbols) on every later build. `| grep -v ... || true` throws away libtool's exit code; only the file-exists check stands behind it.
- **Concrete failure:** remove `refine` from the loop -> the stale `refine.o` is still linked into the app and plug-ins, silently.
- **Evidence:** blame a8d2c8d. Today obj/ holds exactly the current 18 objects, so the shipped library is right.
- **FIXABLE-OBVIOUS:** yes. `rm -rf "$OBJ"` before `mkdir -p "$OBJ"`, and run libtool without the `|| true` pipe (filter its "has no symbols" lines in a way that keeps its status, e.g. capture output to a variable, test `$?`, then print the filtered text).

### 7. [Someday] The worker's QoS call result is ignored
- **Where:** core/src/worker.cpp:204-205 (`pthread_set_qos_class_self_np` return value dropped).
- **Concrete failure:** if the call fails, the worker runs at the default class, above UTILITY, competing with the host's UI. No log line says so, and the soak numbers the comment relies on no longer describe the running process.
- **FIXABLE-OBVIOUS:** yes. Check the return value and `logf("live", ...)` it once when non-zero.

### 8. [Someday] Stale statements in the public header and file.h
- **Where:** core/include/beatkey.h:5-6 ("The plug-in shims ... and, later, the app call this header"), :45 (`("0.1.77")` as the example version); core/src/file.h:5-6 ("and, later, the app's file drops").
- **What is wrong:** the app has called the core since ce062b8 (step 19, 2026-11-19); the comments describe the plan, not the code.
- **FIXABLE-OBVIOUS:** yes. Say "the plug-ins and the app"; drop the literal version example (bk_version returns the repo's VERSION).

### 9. [Someday] parity.py crashes on a subset run with no stream clips
- **Where:** core/test/parity.py, `summary[p] = {... round(100.0 * ok / total, 2)}` with `total = n_stream` for "stream".
- **Concrete failure:** `parity.py --ids <clips with no stream golden>` (stream is in `parts` by default) -> `ZeroDivisionError` after all the work, no report written.
- **FIXABLE-OBVIOUS:** yes. Skip the "stream" part (or print "0/0, not run") when `n_stream == 0`.

### 10. [Someday] MIDI reader keeps partial files without a log line (note, parity-bound)
- **Where:** core/src/midi.cpp:53 (fewer tracks than the header promised: `break`), :69, :72, :103 (truncated event: `break`).
- **What is wrong by symphony rules:** a tolerance branch. A cut-short .mid yields a reading from part of the file, and nothing in the log says the file was short.
- **Why it is here:** midi_analyze.py does the same at lines 47, 59, 63, 71, 87, and tools/parity/midi_parity.py holds the core to it.
- **FIXABLE-OBVIOUS:** no. Refusing or logging changes behaviour against the reference; J's call. A log line alone (`logf("midi", "file shorter than its header: ...")`) would not change any answer and is the smallest step.

### 11. [Someday] CoreLive swallows a JSON failure into "{}" with no log line
- **Where:** app/Sources/BeatKey/Live/CoreLive.swift:62-65.
- **Concrete failure:** if JSONSerialization ever refuses a line (it refuses non-finite doubles), the controller gets `{}` and the reading/event is lost with nothing in beatkey.log. Today the core rounds every field it publishes and checks tuning for finiteness, so I found no input that triggers it.
- **Evidence:** blame ce062b8.
- **FIXABLE-OBVIOUS:** yes. `AppLog.log("listen: a stream line could not be written as JSON: \(obj.keys)")` before returning "{}".

## Error-logging check (house rule)

- Core C API: every refusal goes through `bk::fail` (one sentence to `err` and a `REFUSED:` log line). Weights, clip, MIDI, analyzer create, silence gap: all logged. Worker failures (`serve` catch) are logged once and surface as `snapshot.error`, which CoreLive turns into an error line and bkp into the face's status. Garbage samples and ring overflow are counted and logged at most once a minute.
- Audio-thread calls (`bk_analyzer_push*`) return 0 on bad arguments without logging; that is the documented rule (no log on the audio thread) and the callers never pass bad arguments (bkp clamps channels to 64; the app pushes mono).
- In the app the core logs through `bk_log_set_sink` into AppLog (beatkey.log, the file REPORT sends). In the plug-ins it writes plugin.log.
- Build: app/build.sh runs core/build.sh and its output lands in app/build/build-<V>.log; plugin/build.sh sends stdout to /dev/null but keeps stderr and refuses on failure.
- Silent spots found: findings 6 (libtool status), 7 (QoS result), 10 (partial MIDI), 11 (JSON failure).

## Summary

1. The core's DSP is one owner per behaviour and clean; the cracks are in threading and lifetime.
2. [Now] Quit while Listening can abort the app: worker statics die under a live thread (finding 1).
3. [Next] The seqlock reader lacks an acquire fence (2) and is spun on from the MIDI variant's audio thread (3).
4. Eight [Someday] items: gap change, plug-in held-reading bypass, build.sh stale objects, QoS, docs, parity.py, partial MIDI, JSON.
5. Counts: 1 Now, 2 Next, 8 Someday (11 findings); FIXABLE-OBVIOUS yes: 1, 2, 4, 5, 6, 7, 8, 9, 11; no: 3, 10.

## Errors in this run

- One `grep --include=*.cpp` call failed in zsh ("no matches found": the glob was expanded by the shell). Re-run without `--include`; no effect on findings.
- No other errors. Nothing was built or run; "not reproduced" in finding 1 means exactly that.
