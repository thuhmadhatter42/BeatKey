import argparse
import subprocess
from pathlib import Path


def main():
    ap = argparse.ArgumentParser(prog="tools/livebench/prep.py")
    ap.add_argument("--songs", required=True)
    ap.add_argument("--work", required=True)
    ap.add_argument("--ffmpeg", required=True)
    ap.add_argument("--root", required=True)
    ap.add_argument("--secs", type=float, default=150.0)
    a = ap.parse_args()
    out = Path(a.work) / "pcm"
    out.mkdir(parents=True, exist_ok=True)
    for line in open(a.songs):
        if not line.strip():
            continue
        sid, path = line.rstrip("\n").split("\t")[:2]
        path = Path(a.root) / Path(path).expanduser()
        dst = out / f"{sid}.f32"
        if dst.is_file():
            continue
        r = subprocess.run([a.ffmpeg, "-nostdin", "-v", "error", "-i", path, "-t", str(a.secs), "-ac", "1",
                            "-ar", "44100", "-f", "f32le", "-c:a", "pcm_f32le", "-y", str(dst)], capture_output=True)
        if r.returncode != 0:
            dst.unlink(missing_ok=True)
            raise SystemExit(f"ERROR livebench: ffmpeg could not decode {path}: {r.stderr.decode(errors='replace').strip()}")
        print(f"prep: {sid} {dst.stat().st_size / 4 / 44100:.1f} s", flush=True)


if __name__ == "__main__":
    main()
