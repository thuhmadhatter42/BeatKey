"""app/build.sh keeps its own log (app/build/build-<V>.log) and names the stage it failed in.
Runs a COPY of build.sh in a temp tree with stub security/core build, so it stops at its first steps:
nothing is compiled, signed, notarized or installed."""
import shutil
import subprocess
import tempfile
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
V = "9.8.7"

SECURITY = r'''#!/bin/bash
[ -n "${STUB_NO_IDENTITY:-}" ] && exit 0
echo '  1) ABC "Developer ID Application: J Shriver (9WTFGV63S2)"'
echo '  2) DEF "Developer ID Installer: J Shriver (9WTFGV63S2)"'
'''

GIT = r'''#!/bin/bash
case "$*" in
  *"rev-parse HEAD") echo 1111111111111111111111111111111111111111; exit 0 ;;
  *"status --porcelain"*) [ -n "${STUB_DIRTY:-}" ] && echo " M app/Info.plist"; exit 0 ;;
  *"rev-parse -q --verify refs/tags/"*) exit 1 ;;
esac
echo "unexpected stub call: git $*" >&2; exit 99
'''


class BuildShLogTest(unittest.TestCase):
    def setUp(self):
        self.tmp = Path(tempfile.mkdtemp(prefix="build-sh-test-"))
        self.addCleanup(shutil.rmtree, self.tmp, True)
        app = self.tmp / "app"
        app.mkdir()
        shutil.copy(ROOT / "app" / "build.sh", app / "build.sh")
        shutil.copy(ROOT / "app" / "Info.plist", app / "Info.plist")
        (self.tmp / "VERSION").write_text(V + "\n")
        for f in ("pkg/distribution.xml", "pkg/postinstall", "pkg/installer-user.sh", "pkg/plugin-pkgs.sh", "pkg/plugin-postinstall",
                  "icon/BeatKey.icns", "icon/Assets.xcassets/AppIcon.appiconset/Contents.json"):
            (app / f).parent.mkdir(parents=True, exist_ok=True)
            (app / f).write_text("x")
        (self.tmp / "core").mkdir()
        (self.tmp / "core" / "build.sh").write_text('echo "core/build.sh: REFUSED: stub core failure" >&2; exit 1\n')
        self.bin = self.tmp / "stubbin"
        self.bin.mkdir()
        (self.bin / "security").write_text(SECURITY)
        (self.bin / "security").chmod(0o755)
        (self.bin / "git").write_text(GIT)
        (self.bin / "git").chmod(0o755)

    def run_build(self, **env_extra):
        env = {"PATH": f"{self.bin}:/usr/bin:/bin", "HOME": str(self.tmp)}
        env.update(env_extra)
        r = subprocess.run(["/bin/bash", str(self.tmp / "app" / "build.sh")], capture_output=True, text=True,
                           env=env, timeout=60)
        log = self.tmp / "app" / "build" / f"build-{V}.log"
        return r, r.stdout + r.stderr, (log.read_text() if log.exists() else "")

    def test_a_released_version_is_never_built_over(self):
        released = self.tmp / "app" / "build" / f"Beat-Key-{V}.pkg"
        released.parent.mkdir()
        released.write_text("released")
        (self.bin / "git").write_text(f'#!/bin/bash\n[[ "$*" == *refs/tags/Beat-Key-{V} ]]\n')
        (self.bin / "git").chmod(0o755)
        r, out, log = self.run_build()
        self.assertNotEqual(r.returncode, 0, out)
        self.assertIn(f"Beat Key {V} is already released", log)
        self.assertNotIn("== analysis core", log)
        self.assertEqual(released.read_text(), "released")

    def test_refusal_at_the_checks_is_logged(self):
        r, out, log = self.run_build(STUB_NO_IDENTITY="1")
        self.assertNotEqual(r.returncode, 0, out)
        self.assertIn("signing identity", log)
        self.assertRegex(log, r"\d{4}-\d\d-\d\d \d\d:\d\d:\d\d .*FAILED \(exit 1\) during: checks")

    def test_failing_stage_is_named(self):
        r, out, log = self.run_build()
        self.assertNotEqual(r.returncode, 0, out)
        self.assertIn("stub core failure", log)
        self.assertIn("FAILED (exit 1) during: analysis core", log)
        self.assertIn("FAILED (exit 1) during: analysis core", out)

    def test_the_log_names_the_commit_it_is_built_from(self):
        _, _, log = self.run_build()
        self.assertRegex(log, "built from 1{40}\n")
        _, _, log = self.run_build(STUB_DIRTY="1")
        self.assertRegex(log, "built from 1{40}-dirty\n")

    def test_the_stamp_is_the_last_thing_a_finished_build_writes(self):
        text = (ROOT / "app" / "build.sh").read_text()
        self.assertIn('rm -rf "$PK" "$PKG" "$B/built-from"', text)
        self.assertTrue(text.rstrip().endswith('"$VER" "$SOURCE" > "$B/built-from"\necho "done: $PKG"'))


if __name__ == "__main__":
    unittest.main()
