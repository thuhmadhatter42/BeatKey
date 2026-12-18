# Symphony review 3 (app-release): app/Sources + app/Tests since 2026-11-10, the release path, 0.1.84 one-installer, 0.1.85 chord copy

Repo /Volumes/J2023/10-dev/beatkey, main, HEAD 6c2534f (0.1.85). Read-only: nothing edited, built, committed or launched.
Standard: ~/.claude/skills/code-symphony/SKILL.md, plus J's error-logging rule.
Method: I read the release path and the chord copy line by line myself. Three Sonnet reader agents each read one third of
app/Sources top to bottom. I re-checked the key findings against the code (marked "verified" below). The 11-10 findings
are only repeated where they are still present, marked "still 11-10 #N".

## Coverage

| File / group | Lines | Read fully | Verdict |
|---|---|---|---|
| app/build.sh | 275 | yes (me) | F5, F6 |
| app/pkg/distribution.xml | 122 | yes (me) | F16 (stale comment) |
| app/pkg/plugin-pkgs.sh | 179 | yes (me) | F6 |
| app/pkg/postinstall | 55 | yes (me) | clean. The Sparkle detection was checked against Sparkle 2.10.1 SUInstallerLauncher.m:129 (args = Autoupdate path, host bundle id, home, user) |
| app/pkg/plugin-postinstall | 51 | yes (me) | clean (logs every error; exit 0 by design) |
| app/pkg/test.sh | 145 | yes (me) | clean |
| app/uninstall/uninstall.manifest | 62 | yes (me + C) | F3 |
| app/uninstall/uninstall.sh | 191 | yes (C) | clean |
| app/dmg | n/a | removed in e96fe08 | n/a |
| tools/publish.sh | 80 | yes (me) | F4 |
| tools/update-mac.sh | 64 | yes (me) | F1, F2 |
| app/RELEASING.md | 80+ | yes (me) | F16 (doc drift) |
| Updater.swift (Sparkle) | 58 | yes (me + C) | F7 |
| Face/Harmony.swift (ChordClip) | 170 | yes (me) | F12 |
| Face/HarmonyView.swift ChordCell | 276-310 me; rest B | yes | F8, F13 |
| Faceplate/FaceAppWiring.swift | 198 | yes (me + B) | F12, F19 |
| plugin/ui/PluginFace.swift copyChord | 150-185 | yes (me) | F8 |
| BeatKeyShared/MidiFile.swift | 74 | yes (me) | clean |
| app/Tests/BeatKeyTests/PluginInstallTests.swift | 196 | yes (me) | clean, but source-grep tests (11-10 F14 class) |
| app/Tests/BeatKeyTests/HarmonyTests.swift (new copy tests) | +65 | yes (me) | clean (unique pasteboard, never J's clipboard) |
| tests/test_publish_sh.py | 196 | test names only | no phase-3 appcast test (F4) |
| Live/*.swift, Engine, Core, Downloader, FileJobs, Runtime, Doctor, Intake, Rename, AppLog, Broadcast, Plugin*Listener, InstallGuard, YouTubeLogin, AppRelaunch, AutoTuneSend, WavesTuneSend, Hotkeys, PlayToFind, ReadingStores, MidiExport, Settings, BeatKeyShared/* (40 files, ~7,900 lines) | | yes (agent A) | F9, F10, F11, F14, F17, F18 + Someday list |
| Face/*.swift, Faceplate/*.swift, Mini, MenuBar (29 files, 7,840 lines) | | yes (agent B) | F8, F13, F15, F19, F20 + Someday list |
| DAWSend/*.swift, House/*.swift, Permissions/*, Help*, BeatKeyApp, ManualMenu, Shared (32 files, ~5,000 lines) | | yes (agent C) | F3, F7, F21, F22, F23 + Someday list |
| app/Tests/BeatKeyTests/* other than the two above (~65 files, ~15k lines) | | **no** | not reviewed this round |

## Findings

### Release and installer

**F1. [Now] tools/update-mac.sh:37, :53-54. It prints "== done <V>" when the app was not updated, and that line is what
the header (:8) says to judge by.** (verified)
- Failure: any Mac whose app came from the pkg (root-owned) gets `SKIP (owned by root …)` for the app and the AAX.
  The script still ends with `app now 0.1.84` / `== done 0.1.85`.
- This happened on 2026-12-05: app/build/update-0.1.85/jshriver_js-mac-pro.log shows Sofia's app and AAX stayed at 0.1.84.
  Only the user-folder AU/VST3 copies moved to 0.1.85, so Sofia now holds mixed versions. The MBP log for the same run
  is just "Host key verification failed." The script exits 0 regardless.
- Evidence: d719ce1 added the root-owned SKIP. remote.sh :53-54 prints `done` with no condition.
- FIXABLE-OBVIOUS: yes. Print `== done $V` only when `ver /Applications/Beat Key.app` = $V and no plug-in line said SKIP
  or ERROR; otherwise print `== NOT UPDATED <reason>` and exit non-zero. The local loop then prints a per-Mac
  pass/fail summary and exits non-zero if any Mac failed.

**F2. [Now] tools/update-mac.sh:16-20, :38-39. The trash happens before the copy, there is no check that the zip
holds each bundle, and the zip is reused if one already exists for the version.** (verified)
- Failure: a plug-in missing from plugin/build.noindex makes `ditto` at :19 fail with no stop (`set -u` only, no -e).
  On the target Mac, `swap` moves the installed copy to the Trash (:38), then `ditto` from the missing source fails.
  That plug-in is gone from the Mac and the log only says "ERROR copying".
- Separately, :16 `[ ! -f "$ZIP" ]` reuses the zip: rebuilding the same VERSION after a fix pushes the old build.
  This is the same "cache keyed on existence" class as 11-10 F2. The remote "already $V" skip (:36) then hides it too.
- FIXABLE-OBVIOUS: yes.
  - Build the zip fresh every run.
  - Refuse locally unless all six bundles exist with CFBundleShortVersionString = VERSION.
  - In `swap`, `[ -d "$1" ] || { echo ERROR missing; return; }` before the `mv`.

**F3. [Now] app/uninstall/uninstall.manifest. Uninstall leaves the DAW scripts Beat Key installs.** (agent C; verified:
no `Remote Scripts`, `Controller Scripts` or `REAPER` path in the manifest)
- AbletonDriver.swift:13 writes `~/Music/Ableton/User Library/Remote Scripts/BeatKey/`. BitwigDriver.swift:12 writes
  `~/Documents/Bitwig Studio/Controller Scripts/Beat Key/BeatKey.control.js`. ReaperDriver writes
  `~/Library/Application Support/REAPER/Scripts/Beat Key Listener.lua`.
- After Uninstall, Live keeps a BeatKey control surface that listens on UDP 11041. The manifest header claims
  "everything Beat Key puts on a Mac".
- FIXABLE-OBVIOUS: yes. Add three `user` lines and add the paths to HouseRetrofitTests' manifest test.

**F4. [Next] tools/publish.sh:73-80. The final check never looks at what every installed Beat Key reads: the Sparkle feed.**
(verified)
- SUFeedURL = `releases/latest/download/appcast.xml`. Phase 3 checks only the FLR page (303, with the redirect target
  unchecked) and beat-key-latest.json.
- RELEASING.md step 4 leaves the feed check to a human after `PUBLISHED`. The 0.1.85 publish log shows it was not run.
- Failure: the release is not "latest" (GitHub date ordering, or someone marks it pre-release), or the appcast asset is
  missing or stale. Updates stop or 404, and the script has already said PUBLISHED.
- FIXABLE-OBVIOUS: yes. In phase 3, `curl -sfL` the feed URL and require `<sparkle:version>$V`, then `curl -sfIL` the
  enclosure URL and require 200. Add both cases to tests/test_publish_sh.py.

**F5. [Next] app/build.sh as a whole. Build failures are not logged to a file.** (verified)
- build.sh writes no log of its own. Only plugin-pkgs.sh logs (app/build/plugin-pkgs.log). The latest
  app/build/build-*.log is build-0.1.78.log (those were tee'd by hand), so 0.1.79-0.1.85 builds left no record.
- The `component()` pkgbuild failure in plugin-pkgs.sh:106-108 exits through `set -e` without a REFUSED line in its log.
- FIXABLE-OBVIOUS: yes. Use publish.sh's own pattern at the top of build.sh: `exec > >(timestamp | tee -a
  app/build/build-$VER.log) 2>&1` plus an EXIT trap that prints the failing stage.

**F6. [Next] app/pkg/plugin-pkgs.sh:68 (check_bundle) with app/build.sh:72. The plug-in version is printed but never compared.**
(verified)
- Failure: `BEATKEY_PLUGINS_PREBUILT=1` packs whatever is in plugin/build.noindex. A 0.1.84 plug-in would ship inside
  the 0.1.85 installer with component pkg version 0.1.85. The installer, receipts and Sparkle all say 0.1.85.
- Today all six bundles read 0.1.85, so it has not happened yet.
- FIXABLE-OBVIOUS: yes. In check_bundle, refuse when CFBundleShortVersionString != `version()`.

**F7. [Next] Updater.swift:17 (441f8bf). Sparkle runs with `updaterDelegate: nil`, so update failures never reach beatkey.log.**
(verified)
- A failed check, a bad signature or a failed pkg install leaves no line for the REPORT button.
- `checkForUpdates` (:45) also returns silently when `canCheckForUpdates` is false, including the check Run Doctor ends with.
- FIXABLE-OBVIOUS: yes. Add an SPUUpdaterDelegate that AppLogs `updater(_:didAbortWithError:)`,
  `didFinishUpdateCycleFor:error:`, `didFindValidUpdate`, `updaterDidNotFindUpdate`, and log the early return.

### 0.1.85 chord copy

**F8. [Next] plugin/ui/PluginFace.swift (actions) and Face/Help.swift:90. In the plug-in, a chord click copies but makes no sound.**
(agent B; verified: `playChord` appears nowhere in plugin/ui)
- The cell still flashes lit, and the shared help card says "Click to play and copy MIDI."
- 0.1.85 changed that text for every surface (6c2534f). Help.swift:50's "Play A W S E D …" keyboard tip is the same case.
- FIXABLE-OBVIOUS: no. Either give the plug-in a synth or word the tip per surface (the `HelpText.keys` hook). That is J's call.

**F12. [Someday] Face/Harmony.swift:162-163. `ChordClip.copy` re-reads the file it just wrote with `try? Data(contentsOf:)`.**
(verified)
- A read failure returns false with no cause logged. It is two steps for one set of bytes.
- FIXABLE-OBVIOUS: yes. Build the bytes once with `data(...)`, write them, then `put` the same bytes (write returns
  url+bytes), so there is no read-back.

**F13. [Someday] Face/HarmonyView.swift:284-301 (6c2534f). New hand-picked timings: `copiedSeconds = 1.2`, `.easeOut(0.12)`,
`.easeOut(0.25)`, beside `Theme.Motion`.** Still 11-10 2-ui #12, and the class grew.
- FIXABLE-OBVIOUS: no (the Motion tokens need choosing).

The rest of the copy is sound:
- one NSPasteboardItem
- no tempo/meter event (tested)
- failure logged at both surfaces
- tests use a unique pasteboard

App vs plug-in failure feedback differs: the app beeps only; the plug-in beeps and shows a message. Minor, so not numbered.

### App core (agent A, key ones verified)

**F9. [Now] MidiExport.swift:12-18 `MidiExport.current`. Send to DAW, Send to All, Send Key to Auto-Tune (⌃⌥⌘A) and
Export MIDI act on the last file reading, not on what the LCD shows.** (verified: the callers are AutoTuneSend.swift:29,
DAWSend.swift:329 and MidiExport.swift:42; the function only reads `.done`/`.analyzed`)
- During Listen, the LCD shows the live key while the menu sends the old file's key and BPM.
- This is a second "current reading" beside `PocketState.shownReading` ("THE one place").
- FIXABLE-OBVIOUS: yes. The three callers use `PocketState.shown(engine.state, live:, page:)`; delete `MidiExport.current`.

**F10. [Next] Live/AudioInput.swift:183-186 with :289-291. The mic can start after Listen was stopped, and then never stops.**
(verified)
- Steps: first-ever Listen, the permission prompt is up, the user stops Listen. `stop()` returns early because
  `running` is false. Then the user clicks Allow, and the callback runs `self.begin`.
- The orange mic dot stays on until quit.
- FIXABLE-OBVIOUS: yes. Add a `stopped` flag set in `stop()` and checked before `begin`, and use `[weak self]`.

**F11. [Next] AppLog.swift:79-83, :114. After rotation, `crashFD` still points at beatkey.1.log.**
- A crash after about 14 h of Listen writes its backtrace into the file the next rotation deletes.
- The signal handler also allocates, despite its own "async-signal-safe" comment.
- FIXABLE-OBVIOUS: yes. Reopen `crashFD` after the rotation's move, and use a fixed buffer in the handler.

**F14. [Next] Engine.swift:20 (cdf9ce4). `AppLog.log("engine: " + String(describing: state))` writes full file paths.**
- The paths come from `Result.file` and go into the log that REPORT sends. This contradicts the "never a file name"
  rule in Intake, Rename and Broadcast.
- FIXABLE-OBVIOUS: yes (log the state kind and counts), but the policy is J's.

**F17. [Next] Silent failures, all agent A:**
- SystemAudio.swift:174-177 and AudioInput.swift:100-117: a resampler failure looks like "NO SOUND · CHECK SOURCE".
  Still 11-10 1-core #6.
- SongBoundary.swift:370-380: an AppleScript/Automation refusal is never read or logged, so title splitting silently stops.
- Doctor.swift:65-75: a tool's exit status and output are not logged, and only the first failing tool is reported.
- FIXABLE-OBVIOUS: yes for each: one AppLog line with the error, once per Listen or per run.

**F18. [Next] Still from 11-10 (agent A):**
- #4: `.locked` is dead.
- #3: New Song restarts capture instead of calling `CoreLive.newSong()`.
- #9: source/gap tolerance; the gap clamps to 1-30 while the picker offers 2/3/5/10.
- FIXABLE-OBVIOUS: yes (each has one clear deletion).

### Face / UI (agent B)

**F15. [Next] Face/PocketView.swift:361 (880d51a). SEND TO AUTO-TUNE flashes "AUTO-TUNE: NO KEY" when a key exists
but no Auto-Tune took it.** (verified)
- The cap only fires when `canAutoTune` is true, so "no key" is never the reason.
- FIXABLE-OBVIOUS: yes. Change it to "AUTO-TUNE: NOT SENT".

**F19. [Next] One reading is picked in three places.** Still 11-10 2-ui #10, partly.
- `PocketState.shownReading` (FaceAppWiring.swift:130), `Faceplate.readout` (FaceplateView.swift:179-182) and
  `MenuBarReadout.of` (MenuBar.swift:47-48).
- There are three page clamps, and two lack the lower bound. Same family as F9.
- FIXABLE-OBVIOUS: yes (one ViewState accessor).

**F20. [Next] Other agent B findings:**
- MenuBar.swift:319-320: DOWNLOAD beeps with no log when the field text is not `http…`.
- FaceplateLogic.swift:140, :154-158: `try?` on dropped folders hides the OS error.
- Dial spin never resets (PocketView.swift:913-921), so the arc freezes after the first time.
- Help.swift's old `shows`/`place`/`cardOrigin` are kept alive only by tests, so HelpTests do not exercise the app's
  `plan(..., side: &cursor.side)`.
- FIXABLE-OBVIOUS:
  - yes for the logging and the Dial (`.onDisappear { spin = false }`)
  - yes for deleting the dead help paths and pointing the tests at `plan`

### DAW send / house (agent C)

**F21. [Next] House/Uninstall.swift:104-114 (855a21f). On the admin run, osascript returns CR-separated output.**
(agent C ran a harmless `osascript do shell script printf` to see it; I verified the `split(separator: "\n")`)
- Consequences: the manifest's closing note is dropped, so the sheet never shows the Login Items note, and the whole
  script output lands in AppLog as one line.
- Tests feed LF only.
- FIXABLE-OBVIOUS: yes. Split on `\n` or `\r`, and add a CR test.

**F22. [Next] Uninstall then Quit recreates ~/Library/Logs/Beat Key.** (Uninstall.swift:104-107 with BeatKeyApp `AppLog.quitting`)
- FIXABLE-OBVIOUS: yes. Add one AppLog "file writes off" flag after a clean uninstall, replacing the per-call `fileToo`.

**F23. [Next] Other agent C findings:**
- AXRoutes.swift:62 + AXDriver.swift:423-426: Pro Tools Key Change's "Edit Pitched Tracks off" press is never read
  back, and `.optional` swallows a failed toggle.
- Report.swift:131-142: NSSharingService has no delegate and `open(mailto)` is ignored, so the draft is cleared on an
  unknown outcome.
- HelpApp.swift:76-104: tips with Quick Keys are `static let`, so they show the old chord after a rebind until relaunch.
- FIXABLE-OBVIOUS: yes for all three:
  - read the checkbox back and throw on mismatch
  - add a delegate, and treat `false` as failed
  - make the tips computed

### Small

**F16. [Someday] Stale text after e96fe08.**
- distribution.xml:49 cites `PluginUpdate.formats`, which was deleted.
- RELEASING.md:55 quotes a "click Continue" message that distribution.xml:39 does not show.
- RELEASING.md:39 says `~/fourletterrecords/...`; publish.sh:23 uses `~/dev/fourletterrecords/...`.
- FIXABLE-OBVIOUS: yes (text only).

**Someday, from the agents (each FIXABLE-OBVIOUS yes unless noted):**
- PTSLClient.swift:210 double `close(fd)`
- REAPER/Bitwig key-only send returns "success"
- Logic `.typeInto` sends keys with no edit-mode check (no)
- dead AXTrust prompt code
- Help item's key has two mechanisms (no)
- ReadingStores silent decode wipes history on a format change
- YouTube `delete()` `try?`
- `waitpid -1` reads as exit 0
- Intake launch-flush drops silently
- `InstallEventHandler` status ignored
- `Runtime.environment(passing:)` ignores its argument
- `awaitingFlush` sticky
- Core decodes whole files to RAM (no)
- dead symbols in Event/Motion/Controls/Theme
- PocketFooter fit sum off by 2 gaps
- Mini close log names the wrong place
- "manual key cleared" log text is untrue
- `SpellingSettings` leftovers

## Fixed since 11-10 (seen this round)
- 4-build F1: publish.sh now checks first and logs.
- 1-core #1, #2, #5, #8.
- 2-ui #1, #2, #6 (palette), #7, #17.

## Summary
1. The release path is mostly rigid now. The gaps are at the edges: update-mac.sh lies ("done" when nothing updated)
   and can delete a plug-in, publish never checks the Sparkle feed, and build.sh keeps no log.
2. The 0.1.84 one-installer logic (start_selected JS, Sparkle detection in postinstall, receipts, uninstall coverage of
   the six bundles) checks out. The uninstall misses the three DAW scripts.
3. The 0.1.85 chord copy is clean in the app. In the plug-in, a click no longer plays but the help still says it does.
4. The worst in-app bug: the Reading menu's Send/Export/Auto-Tune act on the old file during Listen (a second
   "current reading").
5. Error logging: Sparkle, the resampler, Automation refusals, Doctor tool failures, Report delivery and
   ChordClip.copy's read-back are silent.

## Errors in my own run
- One Bash call failed on zsh globbing (`--include=*.m`, "no matches found"). I re-ran it without the glob; nothing was lost.
- One Read of a large output was persisted to a tool-results file and read from there; no data was lost.
- Not covered: ~65 test files changed since 11-10 (about 15k lines) were not read this round. Coverage of tests is
  limited to PluginInstallTests, the new HarmonyTests copy tests, and test_publish_sh.py's test list.
- Agent C ran one no-admin `osascript -e 'do shell script "printf …"'` to observe the CR output (no side effects).
