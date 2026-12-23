# Beat Key broadcast protocol (Beat Key <-> Artemis)

Beat Key's side of the Artemis "auto get key / auto get BPM" button. Code: `app/Sources/BeatKey/Broadcast.swift` (its header holds the same contract; keep the two in step). Tests: `app/Tests/BeatKeyTests/BroadcastTests.swift`. Proposal came from `handoff/TO-ARTEMIS-2026-11-18-beat-key-button.md` §Protocol; not yet confirmed by Artemis [could not verify 2026-12-10: the Artemis side lives in another project's repo, and no confirmation file is in this repo's `handoff/`] [CLOSED 2026-12-19: Artemis reads this contract, `~/artemis/app/src/tempo/tempo.h:36-38` defines `ART_BEATKEY_READING`, `ART_BEATKEY_REQUEST` and `ART_BEATKEY_BUNDLE_ID` with these exact names; its own plug-in `send`/`sent` half is not checked here]. The Beat Key side has been live since 0.1.77; later changes (the `plugin` source, the reading kept after Stop) are described below.

Transport: macOS distributed notifications (`DistributedNotificationCenter`). `userInfo` is a property list (String / NSNumber only).

## `com.jshriver.beatkey.reading` (Beat Key posts)

| key | type | meaning |
|---|---|---|
| `source` | String | `"listen"` (Listen's reading), `"file"` (a finished download or analysed file), `"none"` (nothing on show), `"plugin"` (a plug-in's SEND BPM in Artemis, below). Always present. |
| `songID` | String | Opaque id of the song or file. A salted hash, new each Beat Key launch; never a name. `""` when source is `"none"`. Always present. |
| `key` | String | The key IN USE, Auto-Tune's spelling (`"Ebm"`, `"F#"`, `"Bb"`): the key J pinned if there is a pin, else the detector's #1 (`Result.keyInUse`). Absent = no key. |
| `bpm` | Double | The BPM as Beat Key's dial shows it, including the x2 / x0.5 click (141.98 measured, else the analyzer's own number). Absent = no BPM. |
| `confidence` | Double | 0...1, the detector's own % for `key`. 0 when the key is a pick the detector does not list. Absent when there is no key. |

Posted when any of those values changes, and only then (identical consecutive payloads are not posted twice):
- a new live reading, or a new file result (or paging to another dropped file);
- a song change (a new `songID`, even with the same key and BPM);
- a pin set or cleared (the key changes);
- the BPM x2 / x0.5 click;
- the reading going away (Listen on between songs, before the new song's first reading; Listen stopped before any reading came; or the kept reading dropped by NEW SONG with nothing else on show): `source: "none"`, no key, no bpm. While Listen is on, a file on the page is never posted.

Stopping Listen with a reading on show (A-065): the last Listen reading stays the app's reading, sendable to a DAW, until a new reading, a file or NEW SONG replaces it. It is still Listen's reading, so it keeps `source: "listen"` and the same `songID`, `key`, `bpm` and `confidence`. The payload is identical to the one already posted, so stopping Listen posts nothing; `request` is answered with it. A consumer cannot tell "Listen is running" from "Listen stopped, last reading kept" from this payload, and there is no new `source` value (an unknown value would break Artemis 0.5.12+). A file result or a download replaces it with `source: "file"`; NEW SONG replaces it with `"none"` unless a file is on show.

One is also posted when Beat Key starts (`source: "none"`).

## `com.jshriver.beatkey.request` (anyone posts, no userInfo)

Beat Key answers with exactly one `reading` (same name, same keys) carrying the current state; `source: "none"` and no key / bpm when there is nothing on show. The answer is posted even when nothing changed since the last `reading`. It is the one-shot "what is the key / BPM now?".

## Not in the payload

No song title, file name or path, ever. `songID` cannot be reversed to a name.

## Beat Key not running

Nothing is posted and nobody answers. Artemis greys its Beat Key items (checks for the running process); no error dialog.

## Where it comes from (the score)

`PocketState.shownReading` (Pocket.swift) is the one place the app's current reading is chosen: Listen's while it is on and, after Listen stops, the last Listen reading kept (`LiveState.stopped`, owned by `LiveSession`) until a new reading, a file or NEW SONG replaces it; else the file result paged to, with a pick pinned. `Broadcast.install` (called from `BeatKeyApp.launch`) subscribes to the same sources the menu bar reads and calls `Broadcast.feed`; nothing else posts, no view posts, and the broadcast keeps no second copy of the reading (`last` is only what was said last, used for the dedupe and the reply).

## Logging (beatkey.log, tag `[Broadcast]`)

- every post: `post: key Ebm bpm 141.98 source file conf 80 song a1b2c3d4e5f6` (values and opaque id only);
- every request answered: `request answered: …` (same text);
- identical payloads skipped: counted, logged at most once a minute (`dedupe: N identical readings skipped (T in all)`);
- a key or BPM that is not usable is left out and logged as `ERROR broadcast: …`.

## `source: "plugin"` in `reading` (the plug-in's SEND BPM in Artemis)

When a Beat Key plug-in inside Artemis presses SEND BPM, the app posts one `reading` with `source: "plugin"`, the plug-in's `bpm`, no `key` / `confidence`, and `songID` = a salted hash of the host process (no name). It is not the app's own reading: `request` is still answered with the app's own (`last`), and a `plugin` reading is never deduped. Code: `Broadcast.relayPlugin`. [CLOSED 2026-12-20: Artemis handles it, `~/artemis/app/src/tempo/tempo.m:~496` sets the tempo from a `plugin` reading (`ArtTempoFromBeatKeyPlugin`) and ignores unknown sources.]

# Plug-in SEND BPM (Beat Key plug-in <-> Beat Key app)

Plan `docs/plans/plugin-2026-11-19.md` §S1. No plug-in format can set the host's tempo, and the Accessibility permission the DAWs need belongs to an app, so the plug-in asks and the app sends through Send to DAW's own drivers. One contract, compiled by both sides: `app/Sources/BeatKeyShared/PluginSend.swift`. App half: `app/Sources/BeatKey/PluginSendListener.swift` (tests `PluginSendTests.swift`). Plug-in half: `plugin/ui/Senders.swift` (tests `plugin/test/face_test.swift`). Same transport (distributed notifications, property-list `userInfo`).

## `com.jshriver.beatkey.send` (plug-in posts)

| key | type | meaning |
|---|---|---|
| `requestID` | String | a fresh UUID per press (1-64 characters) |
| `bpm` | Double | the BPM as the face shows it (x2 / ÷2 applied), 20...999 |
| `hostBundleID` | String | the host's bundle id (`""` when it has none) |
| `hostName` | String | the host's name; the app falls back to it to find the DAW |
| `hostPid` | Int | the host's process id |
| `proto` | Int | `1` |

## `com.jshriver.beatkey.sent` (app posts)

| key | type | meaning |
|---|---|---|
| `requestID` | String | the request's |
| `ok` | Bool | the DAW took it |
| `message` | String | one line for the face: the driver's own result, or why not |

## What the app does with a `send`

- Host is a DAW Beat Key drives (`DAW.from(bundleID:name:)`): `DAWSendController.sendQuiet`, tempo only (plan §Q3 default): the same drivers, queue and one-at-a-time rule as Reading › Send to DAW, no result alert. Setup steps and the Accessibility guide still show in the app, as from the menu. Busy: `ok: false`, "Beat Key is already sending. Try again."
- Host is Artemis (`com.jshriver.artemis…`): the `reading` relay above, then `ok: true`.
- Any other host: `ok: false`, "Beat Key can't set the tempo in <host>."
- A payload that is not a request (no requestID, another `proto`, a BPM that is not a tempo): logged as `ERROR plug-in send refused: …`; answered `ok: false` with the reason when it has a requestID.
- The app answers within 7 s (`PluginSend.appDeadline`) even when the driver is still working ("<DAW> didn't answer in 7 s."); a later result is logged, never sent twice.

## What the plug-in does

1. Sandboxed host (`APP_SANDBOX_CONTAINER_ID` set): says so, sends nothing.
2. App not installed: "SEND BPM needs the Beat Key app." with a GET IT link to the download page.
3. App not running: opens it in the background and waits for the `reading` Beat Key posts when it finishes launching (it posts one at launch, with its request listener already on); no `request` is posted, none is repeated (15 s at most, then "Beat Key didn't start listening."). App running: posts one `request`; the `reading` answer, or a `reading` it posts later when it becomes ready, sends the payload. A running app that stays quiet for 3 s gets the send anyway.
4. Posts `send`, waits 8 s (`PluginSend.pluginTimeout`) for the `sent` with its requestID. None: "Beat Key app didn't answer. Update it?"
5. On `ok`: reads the host's tempo back for up to 2 s. Moved: "Session tempo 141.98". Not moved: "Session still 120.00". The host gives plug-ins no tempo: "Sent 141.98. Host won't say its tempo."

## Logging (SEND BPM)

- App, beatkey.log (`[PluginSendListener]`, `[DAWSend]`): every request (`plug-in send: BPM 141.98 from com.ableton.live (pid …)`), every answer (`plug-in send answered (request …): ok|FAILED: …`), every refusal, a late driver result.
- Plug-in, plugin.log: the press, the launch, the post, and one `SEND BPM <bpm>: [FAILED: ]<outcome> (session was <tempo>)` line per press.

# Plug-in chords (Beat Key plug-in <-> Beat Key app)

## `com.jshriver.beatkey.chord` (plug-in posts, no answer)

| key | type | meaning |
|---|---|---|
| `proto` | Int | `1` |
| `move` | String | `copied` or `dragged` |
| `notes` | [Int] | 1-16 MIDI notes |
| `bars` | Int | 1-16 |
| `clipboard` | Int | `copied`: the clipboard's change count after the plug-in's copy; the app pastes only while it is still that |
| `window` | [Double] | `dragged`: the plug-in window's x, y, width, height (top-left origin); a drop back inside it is a cancel |

The plug-in always writes its `.mid` and clipboard. When the app is running it posts this as well, and the app does what it does for its own chord tiles (`ChordIn`).
