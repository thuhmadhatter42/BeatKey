# Beat Key (beatkey)

Find the BPM and key of any beat, and download audio from a link as MP3, WAV, M4A or AIFF (MP3 by default), named with BPM and key.

**Three keys, not one.** Key finders disagree: run a beat through Key Finder, Mixed In Key and Auto-Key and you can get three different answers, then try all three by ear. Beat Key gives you its top 3 keys up front, each with a confidence percentage, and puts all three in the filename (`Some Beat (140.0 BPM Cm Eb Gm).mp3`). The right key is in those three on 92% of the GiantSteps+ benchmark.

Tested and working on both Apple Silicon and Intel Macs.

## Beat Key app

Beat Key is the same tool as a normal Mac app. No Terminal, nothing to install first.

1. Download the Beat Key installer (the `.pkg` file) and double-click it.
2. Click **Continue** through the installer. If Beat Key is open it asks you to quit it first. Beat Key goes into **Applications** and opens by itself when the installer finishes.
3. Next time, open **Beat Key** from Applications.
4. Paste a link and press Return. The file lands in your Downloads folder with the BPM and key in its name, for example `Some Beat (140.0 BPM Cm Eb Gm).mp3`. The FORMAT chip (and Settings) picks MP3, WAV, M4A or AIFF (0.1.88).
5. To read the BPM and key of a file you already have, drop any number of audio files onto the Beat Key window, menu-bar icon or Dock icon; they queue. The file isn't changed unless you say yes to the rename prompt (see Files below).

If macOS asks whether Beat Key may access your Downloads folder, click **Allow**. Needs macOS 12 or newer, on Apple Silicon or Intel. The first time you paste a link, Beat Key asks before it downloads yt-dlp (and the Deno runtime it needs) from their official GitHub release pages; it ships neither, and keeps them current itself. Beat Key updates itself too (Beat Key > Check for Updates, one check at every launch and Sparkle's hourly check, `SUScheduledCheckInterval` 3600 in `app/Info.plist`); there is nothing to maintain. Beat Key is the free product on fourletterrecords.com (download behind a Four Letter Records account). Sign-in is off in 0.1.88: a video that needs a sign-in (for example age-restricted) shows "CAN'T DOWNLOAD IT"; Beat Key never reads your browser or asks for Full Disk Access. (updated → app/Sources/BeatKey/Face/FaceplateLogic.swift, `cantDownloadLine`; the in-app login window of earlier versions is switched off by `FaceLogin.inApp = false`) Licences for every bundled part are under Beat Key › Licenses and in `THIRD-PARTY-LICENSES.md`.

### What else Beat Key does

Everything is under the menus or in Settings (Beat Key > Settings, ⌘,). The global shortcuts work in any app and can be changed or turned off in Settings.

- **Live listening.** Reading > Start Listening (⌃⌥⌘K) reads the BPM and key of whatever is playing, as it plays, and keeps refining. It listens to the Mac's sound (macOS 13 or newer; every app except Beat Key itself), one open app you pick (Input > Add App, macOS 13 or newer; apps playing now are listed first on macOS 14.2 or newer), the default input, or a microphone or interface you pick, one channel or all. It starts over after 2, 3, 5 or 10 seconds of silence (your choice). Nothing is recorded or saved.
- **Menu-bar readout.** The coloured key and BPM (for example `Ebm 128`) sit in the menu bar; no key is shown until the reading has locked. Click it to start or stop listening, analyze a file, or open Settings.
- **Confidence lights and shapes.** Green octagon = locked; a triangle in the display colour = unsure; a circle in the display colour = listening or analyzing; red only ever means FAILED. The shape means colour is never the only signal. View > High Contrast Readout (also in Settings) makes the display brighter.
- **Decimal BPM, half and double.** The BPM shows with two decimals (`140.82`). Reading > Half / Double Tempo, or clicking the BPM on the display, cycles between the reading, double and half.
- **Advanced Mode.** The arrow tab on the window's right edge, View > Advanced Mode (⌥⌘A), or Settings > Display (off by default) widens the window with the Camelot code and relative key, a key wheel (click a key to choose it), the notes heard, a chord strip (click to hear, drag a chord into a DAW as a .mid) and a MATCH TO row (−6 to +6).
- **Tuning.** The display shows how many cents sharp or flat the track sits against a reference pitch. Reading > Reference Pitch: A = 432, 436, 438, 440, 442, 444, 450, or Custom (400 to 480 Hz).
- **Files.** MP3, WAV, AIFF, FLAC, M4A, AAC, OGG, CAF, MP4, M4V, MOV and MIDI (.mid). For video the audio track is read. The file isn't changed unless you allow it: after a reading Beat Key can ask to add the key and BPM to the file name (`Beat (141.0 BPM Ebm F# Bbm).wav`). Settings > File names: Ask me each time, Always or Never; files already tagged are left alone, and a file inside a Pro Tools session's Audio Files folder always asks first.
- **Analyze a File.** File > Analyze a File… (⌃⌥⌘F, global), drop files on the window or the Dock icon, Open With, or in Finder right-click > Services > Analyze with Beat Key.
- **Recent readings.** File > Recent Readings puts an earlier reading back on the display. A downloaded song keeps its link: its entry offers Show Reading, Copy Link and Open Link. File > Save Links to Downloads (also in the RECENT menu) writes every kept link (up to 1000) to `(YY-M-D) SAVED LINKS.txt`, never over an existing file. Clear Menu empties the readings and the links.
- **Send to DAW.** Reading > Send to DAW (⌃⌥⌘S) sends the decimal BPM and top key to the DAW you used last; Send to All DAWs (⌃⌥⌘D) sends to every open one. What each gets:
  - Ableton Live 12: tempo and key. Live 11: tempo only. Through a small Remote Script Beat Key installs by itself (quit and reopen Live once).
  - REAPER: tempo (REAPER has no project key). Bitwig Studio: tempo (no project key). Each through a script Beat Key offers to install (REAPER: a ReaScript you start once; Bitwig: a controller you add once).
  - Pro Tools, Logic Pro, Studio One: tempo and key, typed into the DAW's own tempo and key controls through Accessibility. If a value can't be confirmed, nothing is sent (Export MIDI makes a file for any DAW).
  - FL Studio, Reason, Cubase: a MIDI file with tempo and key to import (they can't be told a tempo from outside).
- **Analyze Selection.** Reading > Analyze Selection (no shortcut by default; give it one in Settings › Shortcuts, works in any app) reads the clip you have selected in Pro Tools, Ableton Live or REAPER. Other DAWs: export the clip and drop it on Beat Key.
- **Pin the key.** Click any of the top 3 keys, a key on the wheel, or pick one from the MANUAL menu, and that key is pinned: it is THE key for every send, the Artemis broadcast and the rename. The detector keeps running and the other slots keep updating; a pick never makes Beat Key think that key is likelier. Click the pinned key again to unpin (a new live song clears it).
- **Artemis broadcast.** Beat Key posts its key, BPM and a song id as macOS distributed notifications (`com.jshriver.beatkey.reading`) and answers `com.jshriver.beatkey.request` with one reading. Contract: `docs/protocol-beatkey-broadcast.md`. No song names are ever sent.
- **Send to Auto-Tune.** One button (Reading > Send to Auto-Tune, ⌃⌥⌘A) hands the chosen key and your reference pitch to Auto-Tune Pro, in any open instance with Auto Key Detection on, and also writes a Waves Tune preset. Waves Tune does not change by itself: load the "Beat Key" preset in the plug-in (as of 0.1.31). Antares doesn't document the hand-off, so tell us if a version doesn't pick it up.
- **Export MIDI Tempo/Key file.** File > Export MIDI Tempo/Key File… (⌃⌥⌘E) saves a small `.mid` with the tempo and key, for any DAW.
- **Open at login.** Settings > General > Open at Login.
- **Log.** `~/Library/Logs/Beat Key/beatkey.log` records launches, quits and crashes, and every Listen session: what it hears, the input level once a second, each reading change, and why it stopped. Analyzer and helper stderr go to `analyzer.log`, the last download's yt-dlp runs to `last-run.log`; send them with a bug report.
- **Plug-ins (AU, VST3, AAX).** The same installer carries Beat Key as a plug-in for Logic (AU), Ableton Live (VST3) and Pro Tools (AAX), plus a MIDI variant that holds the key's chord. The plug-in draws the app's window; SEND AUTO-TUNE and SEND BPM go through the app, and in Pro Tools DOWNLOAD imports a beat. AudioSuite: select a clip, ANALYZE, then RENDER names the clip with its BPM and key (0.1.88, for example `Loop A-140Cm`; sharps are written as flats, so C#m is Dbm, because Pro Tools drops `#`). The plug-in window opens at 358 x 525 (70%); drag its bottom-right corner to resize between 50% and 100%, and move the window by its top bar only (0.1.88). On an update only the formats already on disk are ticked. Details: `app/RELEASING.md`, `THIRD-PARTY-LICENSES.md`.
- **Chords into the MIDI editor** (0.1.90). Click a chord (it plays and is copied), click a spot in the editor, Cmd-V; or drag it in. Logic's Piano Roll and Ableton Live's clip editor get the notes inside the clip, from the app or the plug-in (with the app open). Live needs one quit and reopen after the install; Beat Key puts its script there by itself.
- **Pro Tools' MIDI Editor** (0.1.90). Drag a chord in.
- **Chord copy.** The clipboard holds raw MIDI plus a `.mid` file, so Pro Tools' MIDI Editor pastes it; on a track or in Finder, dragging drops the `.mid`.
- **One source, no silent switching.** If the one app you picked for Listen is not open or quits, Listen says so (THAT APP IS NOT OPEN / THAT APP QUIT) and stops; it never moves to Mac audio or another source by itself (the 2026-11-05 fallback to Mac audio is gone, `Live/LiveSession.swift`).
- **Hold** (0.1.88). HOLD keeps the key and BPM on show through silence, the next song and Stop; click it again to follow the music. With nothing playing, a key set on the key wheel stays set.
- **Chord drag** (0.1.88). Dragging a chord drags the chord (a `.mid`); the window moves by its top bar.
- **How Listen hears.** `Live/MacAudio.swift` picks the capture once, by macOS version: `TapCapture` (Core Audio process tap, 14.2 or newer) or `SystemAudioCapture` (ScreenCaptureKit, 13 to 14.1); inputs use `InputCapture`. Capture → `LiveController` → `CoreLive` (the analyzer) → `LiveSession` → the LCD. The tap itself: `TapRig` opens and closes it in order and keeps the books (`TapLedger`), `CoreAudioTaps` is the only file that calls the tap API.
- **Listen's key and BPM.** The key in use is the most-voted #1 key of the last 12 s of readings (a tie keeps the current key; a ruled-out key never gets a vote, the reading's best key left in does); the BPM is the most-voted tempo of the last 30 s. One vote for both: `core/src/votes.cpp` (`tempocnn_np.majority` in Python), counted in `core/src/live.cpp`. The % shown is the detector's share for the key in use in that reading.
- **Silent Listen.** When the source goes quiet for the gap (Settings, 3 s by default: under -50 dB, or nothing arriving) the reading starts over and the LCD says NO SOUND · CHECK SOURCE until sound returns.

Permissions, all optional. First launch shows one list (`Permissions/PermissionGuideWindow.swift`): each row says what it unlocks and has its own ALLOW and SKIP; nothing pops up until ALLOW, and an answered row is not shown at launch again. A skipped one is asked when its feature is used. Beat Key never asks to send notifications.

- **Microphone**: listening to a microphone or audio interface.
- **System Audio Recording** (macOS 14.2 or newer): listening to what the Mac plays, or to one app. It is sound only; Beat Key doesn't ask for your screen. On macOS 13 to 14.1 the permission is **Screen Recording**, because those versions offer no sound-only way.
- **Accessibility**: Send to DAW for Pro Tools, Logic Pro and Studio One (Beat Key fills in their tempo and key controls). Without it, Beat Key asks once and sends nothing.
- **Song names** (Spotify, browser tabs; Automation): off unless allowed. macOS asks once per player. When Listen is on one app, only that app is asked and only its track changes start a new song; on System Audio or an input, every open player counts.

The sections below are for the command-line version.

## Setup

**Double-click `run.command`.** On first launch it installs anything missing (ffmpeg, ffprobe and the BPM/key analyzer ship inside the repo in `vendor/` — no Homebrew — and yt-dlp is downloaded from yt-dlp's official GitHub release, checked against its published SHA-256, or taken from your PATH if it is already there. The analyzer is a standalone Python 3.11 with Essentia, unpacked into `bin/python` on first launch, offline, about a minute) and then starts. `install.command` still exists if you want to install without starting the app.

Every launch re-checks that the tools are present (instant, no network). yt-dlp is the only one that goes stale, so it's upgraded once a week; if it is missing or won't run, the fetch runs again and prints a clear error and stops if it can't get a verified copy.

> **First time opening a `.command` file?** macOS will block it since it wasn't downloaded from the App Store. Just **right-click → Open** the first time, then it'll work normally after that.

## Usage

**Double-click `run.command`** to start.

Paste a link when prompted. Only download audio you own or have permission to use. After each download:
- Audio is saved as MP3 to `~/Downloads`
- BPM is detected on the whole track with Essentia's TempoCNN neural net (weights in `models/deeptemp-k16-3.npz`, run in numpy by `tempocnn_np.py`, offline; 87.5% exact-tempo accuracy on the benchmark in `docs/research/` vs 30% for the old librosa method). Same numbers as Essentia's TensorFlow TempoCNN on all 80 bench tracks.
- Key is detected on the whole track with Essentia's HPCP chroma (36-bin, spectral whitening, detuning correction) scored against Faraldo's EDM `bgate` profiles for all 24 keys — 85.1 MIREX-weighted / 79.5% exact on the GiantSteps+ benchmark in `docs/research/` vs 55.4 / 43.6% for the old librosa Krumhansl method. The top 3 keys are printed with a confidence percentage: each key's % is its share of the 24 profile scores, one rule for every key and no cap (`core/src/key.cpp`, since 0.1.94; not a calibrated probability; the old 85% cap and the 39-clip calibration figures were retired, 2026-12-19). Truth is in the top 3 on 92% of the benchmark.
- The analyzer never touches the system Python, pip or `~/.local`: everything runs from `bin/python`. Essentia is our own build (`tools/build-old-mac/essentia.sh`) without TensorFlow, ffmpeg or SDL.
- There is one analyzer and no backup method. If Essentia or its tempo model is missing, `bpm.py` prints `The analyzer is incomplete. Run Doctor.` on stderr, exits 2 and prints no BPM (Beat Key shows the same sentence; its Beat Key › Run Doctor checks the install).
- **The command-line version runs on every Apple Silicon Mac (macOS 11+) and Intel Macs on macOS 10.15+** (the Beat Key app needs macOS 12+). First launch checks the macOS version and chip and installs the build of each tool that runs there; after a macOS update it switches by itself. ffmpeg: arm64 9.0.2 on macOS 12+, our arm64 7.1.1 build on macOS 11 (`tools/build-old-mac/ffmpeg-arm64.sh`), evermeet 7.1.1 on Intel.
- The file is automatically renamed with BPM and keys included
- Each successful download is appended to `~/Downloads/(YY-M-D) DL LINKS.txt` as an `Input URL` / `Downloaded` entry (Settings > Download > DL LINKS text file turns this off; on by default)

For example, downloads on May 12, 2026 are logged to:

```text
~/Downloads/(26-5-12) DL LINKS.txt
```

The link log looks like this:

```text
Input URL: https://example.com/watch?v=...
Downloaded: Some Beat (142.0 BPM Cm Eb Gm).mp3

Input URL: https://example.com/watch?v=...
Downloaded: Another Beat (95.0 BPM Am C Em).mp3
```

**Example output:**
```
URL/Beat: https://example.com/watch?v=...
Downloading...
Downloaded: Some Beat (142.0 BPM Cm Eb Gm).mp3
Key: Cm (90.0%) | Eb (4.1%) | Gm (2.7%)
```

**Drop a beat instead:** drag one or more audio files from Finder onto the `URL/Beat:` prompt and press Enter. You get the BPM and key; the file isn't renamed, moved or logged.
```
URL/Beat: /Users/you/Desktop/My\ Beat.wav
My Beat.wav
Analyzing...
BPM: 140.0
Key: Cm (90.0%) | Eb (4.1%) | Gm (2.7%)
```

Keep pasting URLs or dropping beats until you're done, then press Enter on a blank line or Ctrl+C to quit.

## Login requirement (command-line version; the Beat Key app handles this itself, see above)

Some sites now require a sign-in to download most videos. Before running the tool:

1. Open **Chrome**
2. Go to the site and make sure you're logged in
3. Run the tool — it will pull your cookies from Chrome automatically

This works on both Apple Silicon and Intel Macs.

## Files

| File | Description |
|------|-------------|
| `install.command` | Install deps without starting the app (optional) |
| `deps.sh` | Dependency check/install, used by both launchers |
| `run.command` | Double-click to run |
| `run.sh` | Main loop — called by run.command |
| `downloader.py` | Downloads audio from a link as MP3 |
| `bpm.py` | Detects BPM and key from an audio file |
| `dropped.py` | Turns files dragged onto the `URL/Beat:` prompt into paths |

The Python scripts also work standalone if you need them:

```bash
python3 downloader.py                  # interactive loop
python3 downloader.py <url>            # single download
bin/python/bin/python3 bpm.py <file>   # analyze a file
```

## License

GNU Affero General Public License v3.0 (AGPL-3.0); see `LICENSE`. Beat Key includes Essentia (AGPL-3.0), so the whole project uses the same licence. The bundled tempo model (TempoCNN) is CC BY-NC-SA 4.0, so Beat Key is free and may not be sold. Third-party licences: `THIRD-PARTY-LICENSES.md`.
