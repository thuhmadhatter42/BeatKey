# Releasing Beat Key

Beat Key updates itself with Sparkle 2 (Beat Key › Check for Updates…, the automatic check,
and the check at the end of Run Doctor; the automatic check runs hourly, `SUScheduledCheckInterval` 3600 in `app/Info.plist`, checked 2026-12-19). It reads
`https://github.com/thuhmadhatter42/BeatKey/releases/latest/download/appcast.xml`, which GitHub
redirects to the `appcast.xml` asset of the newest non-draft, non-prerelease release. So every
release must carry an `appcast.xml`, or update checks fail with a 404.

## One-time setup (already done on the MacBook Pro, 2026-10-28)

- EdDSA signing key: `generate_keys --account beat-key` (Sparkle's tool, in
  `app/.build/artifacts/sparkle/Sparkle/bin/` after `swift package resolve`; `app/.build` was removed 2026-12-20 and rebuilds itself on the next `./swiftpm.sh` build). The private key is
  in the login Keychain (account `beat-key`) and exported to
  `~/.config/beat-key/sparkle_ed25519_private` (chmod 600, outside the repo). build.sh signs
  with the exported file (override: `SPARKLE_ED_FILE=<path>`). Never commit or print it (backed up:
  on Sofia since 2026-10-29, signing keys in Passwords since 2026-11-09). Losing it means the next update must change the key and the Developer ID
  certificate cannot change in the same release (sparkle-project.org/documentation, "Rotating
  signing keys").
- Public key: `SUPublicEDKey` in `app/Info.plist`. `generate_keys --account beat-key -p` prints it.
- Notary profile `artemis-notary` in the login Keychain (`xcrun notarytool store-credentials`).

[STATUS 2026-12-07: the repo now lives on the external volume, `/Volumes/J2023/10-dev/beatkey`, with a symlink at `~/dev/beatkey` (moved 2026-12-03). Builds and publishes fail unless J2023 is mounted. 0.1.86 was built but never published; 0.1.87 is the latest release (2026-12-07 03:59, log `app/build/publish-0.1.87.log`). [STATUS 2026-12-17: 0.1.91 is the latest release (tag Beat-Key-0.1.91, commit 10c24de); (updated 2026-12-19: 0.1.95 is the latest release, published 19:12, tag Beat-Key-0.1.95, log `app/build/publish-0.1.95.log`; main holds A-066 and A-067 for 0.1.96; [updated 2026-12-21: VERSION 0.1.96 committed as e827b03, not yet published; latest published still 0.1.95] [updated 2026-12-22: 0.1.96 never published: one test install went on Studio E without the A-070 fix, so the release is 0.1.97]) 0.1.88 and 0.1.87 are history. (updated → ~/goat-arc/obsidian-vault/goat-mind/10-dev/beatkey/PICKUP.md CURRENT STATE 2026-12-09 23:56)] Because every installed copy is a root-owned pkg install, updating a Mac needs an administrator password (or Sparkle's own prompt); `tools/update-mac.sh` skips root-owned copies and never installs the pkg.] [updated 2026-12-22: 0.1.97 is the latest release, published 01:55, tag Beat-Key-0.1.97 (8225322), log `app/build/publish-0.1.97.log`; main 2647254 (A-069) and e54b618 (A-071) are merged and ship with the next release.]

## Every release

1. Bump `VERSION` (last number +1). The version is both `CFBundleVersion` and
   `CFBundleShortVersionString`, and Sparkle compares it, so it must only go up.
2. Commit everything on `main` (tracked files clean).
3. Build: `app/build.sh`. It ends with `app/build/Beat-Key-<ver>.pkg`, the ONE installer: the download for
   people and the Sparkle update. It is signed (`Developer ID Installer: J Shriver (9WTFGV63S2)`, override
   `PKG_SIGN_IDENTITY`), notarized and stapled. `app/build/appcast.xml` has one item for that pkg, EdDSA-signed
   (`sign_update` on the pkg), enclosure
   `https://github.com/thuhmadhatter42/BeatKey/releases/download/Beat-Key-<ver>/Beat-Key-<ver>.pkg` with
   `sparkle:installationType="package"`. There is no DMG. `--no-notarize` stops after signing the pkg and writes no appcast.
   Its last step writes the version and the commit it was built from to `app/build/built-from`.
   Any commit after this step means building again.
4. Publish with `bash tools/publish.sh`, which reads `VERSION`. Since 0.1.62 it does all of this in three phases
   and logs to `app/build/publish-<ver>.log`:
   - checks, nothing changed anywhere: HEAD on `main`, tracked files clean, `app/build/built-from` names HEAD, pkg stapled and signed (`pkgutil --check-signature`), `appcast.xml` names `<ver>`
     with the pkg as its enclosure, the tag `Beat-Key-<ver>` and the GitHub release do not exist yet, Sofia reachable and not
     already holding `Beat-Key-<ver>.pkg`;
   - publish: tag, push `main` and the tag, the pkg to Sofia
     `~/dev/fourletterrecords/beat-key-releases/` (never overwrites), `beat-key-latest.json` =
     `{"version": "<ver>"}`, and last the GitHub release with the pkg and
     `appcast.xml` (the step every installed Beat Key sees). No restart of anything;
   - final check: `https://fourletterrecords.com/account/download/beat-key` answers 303,
     `beat-key-latest.json` on Sofia names `<ver>`, and the Sparkle feed (`SUFeedURL` in `app/Info.plist`)
     names `<ver>` with the release's pkg as its enclosure, which answers 200. Only then it prints
     `PUBLISHED <ver>`; any failure prints which public steps already happened.
   After that it moves older installers out of `app/build` to the archive drive (skipped, and logged, when it isn't mounted).
   Auto mode may block public pushes; then J runs it: `! bash ~/dev/beatkey/tools/publish.sh`.

## The pkg installer

`app/pkg/distribution.xml` + `app/pkg/postinstall`, assembled by build.sh (`pkgbuild` with a component
plist that sets `BundleIsRelocatable = false`, so it always installs `/Applications/Beat Key.app`;
`productbuild` signs it). The installer's `installation-check` (Installer JS
`system.applications.fromIdentifier('com.jshriver.beatkey')`, plus a scan of `system.applications.all()`
for an `BeatKey.app` / `Beat Key.app` bundle path) stops with "Beat Key is open. Quit Beat Key (Beat Key menu >
Quit), then open this installer again." while Beat Key runs. `postinstall` opens Beat Key as the console user, only when someone is at the console. Both log
to `/var/log/install.log` (lines `JS: Beat Key check:` and `Beat Key postinstall:`).
An update is this same pkg, run ONCE, with one administrator password prompt: the appcast enclosure is the bare pkg, and
Sparkle (2.10.1, `Autoupdate/SUGuidedPackageInstaller.m`) runs `installer -pkg <pkg> -target /` as root after it has quit
Beat Key (`AppInstaller.m`: the install waits for the app to terminate), so `beatKeyClosedCheck` passes. A bare `.pkg` is
treated as a package update without the `sparkle:installationType` attribute (`SUAppcastItem.m`); build.sh writes
`sparkle:installationType="package"` anyway. Package updates need the EdDSA signature on the feed item and do not work in
unsigned dev builds (Sparkle 2.7.3 and later), so only a signed build counts. One launch: Sparkle relaunches Beat Key when it
is done, and `postinstall` does not open it when Sparkle's `Autoupdate` helper for `com.jshriver.beatkey` is running (it
opens it for a download run by hand). There is no second installer: no launch-time question, no Update Plug-ins menu item,
no plug-ins package inside the app.
Every launch, Beat Key also asks Sparkle for one background check (`BeatKeyApp.swift:289`; the app has no timer of its own, Sparkle's hourly schedule is the only one).

### The plug-ins are choices in the same installer (plan step 16)

`app/pkg/plugin-pkgs.sh` packs the signed bundles from `plugin/build.noindex` (run by build.sh, which runs
`plugin/build.sh` first; `BEATKEY_PLUGINS_PREBUILT=1` skips that): `Beat-Key-AU.pkg` (to
`/Library/Audio/Plug-Ins/Components`), `Beat-Key-VST3.pkg` (`/Library/Audio/Plug-Ins/VST3`) and
`Beat-Key-AAX.pkg` (`/Library/Application Support/Avid/Audio/Plug-Ins`): plain payloads, root-owned, not
relocatable, one receipt each (`com.jshriver.beatkey.plugin.{au,vst3,aax}.pkg`). The MIDI variants are packed the same way (`Beat-Key-{AU,VST3,AAX}-MIDI.pkg`, receipts `com.jshriver.beatkey.plugin.midi.{au,vst3,aax}.pkg`), so the installer holds seven components (`app/pkg/test.sh`). `distribution.xml` makes them
choices under Customize. `start_selected` is Installer JS (`plugInStartsTicked`): with no `/Applications/Beat Key.app` or
`BeatKey.app` (a fresh install) every plug-in starts ticked; with the app installed (an update) a plug-in starts ticked only
when its bundle is already on disk, in `/Library` or in the console user's `~/Library` (the same relative path, e.g.
`Audio/Plug-Ins/VST3/Beat Key.vst3`), so a format a user declined is never forced on, a format they have is updated in the
same run, and a per-user copy (Sparkle runs the pkg as root, so no one sees Customize) no longer leaves that format behind.
Installer JS has no `~`, no `system.run` (returns null) and no user API; it sees the home two ways, both read in
`userHomes()`: `system.env.HOME` (the environment `installer` was started with; ignored when it is root's) and
`/Users/<lastUserName>` from `/Library/Preferences/com.apple.loginwindow.plist` via `system.files.plistAtPath`.
`app/pkg/test.sh` evaluates this with `installer -showChoicesXML` on fixture Macs (HOME, the loginwindow plist and `/Users`
are pointed at the fixture). Each plug-in package has a postinstall (`app/pkg/plugin-postinstall`, with
`app/pkg/plugin-peruser.sh` beside it in the package scripts): `/var/log/install.log` and `~/Library/Logs/Beat Key/install.log`.
Both postinstalls find the user by one rule, `app/pkg/installer-user.sh` (also in the package scripts, same rule as
`distribution.xml`'s `userHomes()`): `SUDO_USER` (when set and not root), else the console user (not root or loginwindow), else
`lastUserName` from `/Library/Preferences/com.apple.loginwindow.plist`; the home comes from `dscl`, and a user without a real
home (empty, `/var/empty`, `/var/root`, not a folder) is refused with `ERROR install:` and nothing is moved. The log lines name the
user and which rule found them. After the new `/Library` bundle is there and its seal verifies, the postinstall moves that format's per-user copy (same
bundle name, any bundle id) from that user's `~/Library` to their `~/.Trash`, as root, never `rm`, owner given back
to the user, a symbolic link on the way or as the Trash refused. Every refusal or failure logs `ERROR install: <path>: <reason>`
and the install still exits 0. Nothing else in `~/Library` is touched. `uninstall.manifest` still lists the per-user paths.
- Refuses to package when the AAX is missing, its seal is broken, `plugin/build.noindex/AAX-NOT-PACE-SIGNED`
  exists (the file plugin/build.sh leaves when the AAX signing step did not run), or the verify script
  `~/.config/beat-key/aax-verify.sh` (outside the repo, if present) says no. `BEATKEY_SKIP_AAX=1` builds an
  installer with no AAX, and says so.
- After signing and again after notarizing, build.sh runs `plugin-pkgs.sh verify <pkg>`: the pkg is expanded and
  every bundle inside is re-checked with `codesign --verify --deep --strict`, and each must install where its
  format belongs.
- Dry run on the real signed bundles, nothing installed or notarized: `sh app/pkg/test.sh`
  (`BEATKEY_PLUGIN_BUILD=<plugin/build.noindex>` points it at built bundles from another checkout).

## Testing an update without publishing

Build the newer version with `APPCAST_DOWNLOAD_PREFIX=http://127.0.0.1:<port>/`, serve its pkg and
appcast with `python3 -m http.server <port> --bind 127.0.0.1`, point the installed older Beat Key at
it with `defaults write com.jshriver.beatkey SUFeedURL http://127.0.0.1:<port>/appcast.xml`, and
use Check for Updates…. Afterwards: `defaults delete com.jshriver.beatkey SUFeedURL`, stop the server.
