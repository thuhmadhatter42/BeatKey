#!/usr/bin/env python3
"""
YouTube audio downloader — reliable, minimal, no fuss. The command-line tool (run.sh,
install.command). The Beat Key app has its own downloader in Swift (app/Sources/BeatKey/
Downloader.swift, since plug-in plan step 19), with the app's rules: no browser cookies, its
saved login, a timeout, last-run.log. Nothing in the app runs this file.
Usage: python3 downloader.py
"""

import os
import sys
import json
import shutil
import subprocess
from pathlib import Path

# BEATKEY_DOWNLOADS overrides the output folder (the BeatKey app and tests); unset = ~/Downloads.
DOWNLOADS = Path(os.environ.get("BEATKEY_DOWNLOADS") or (Path.home() / "Downloads"))

# Strategies tried silently in order until one works.
_STRATEGIES = [
    ["--cookies-from-browser", "firefox"],
    ["--cookies-from-browser", "safari"],
    ["--cookies-from-browser", "chrome"],
    ["--extractor-args", "youtube:player_client=android"],
    ["--extractor-args", "youtube:player_client=web"],
    [],
]


# ── Dependency check ──────────────────────────────────────────────────────────

def check_deps():
    missing = []
    if not shutil.which("yt-dlp"):
        missing.append(("yt-dlp", "double-click install.command"))
    if not shutil.which("ffmpeg"):
        missing.append(("ffmpeg", "double-click install.command"))
    return missing


def strategies():
    """The strategies, in order: browser cookies first, then the player clients, then none."""
    return [list(s) for s in _STRATEGIES]


# ── yt-dlp subprocess wrapper ─────────────────────────────────────────────────

def _run(*args):
    result = subprocess.run(["yt-dlp"] + list(args), capture_output=True, text=True)
    return result.returncode, result.stdout, result.stderr


def fetch_info(url, extra_args=()):
    code, out, err = _run("--dump-json", "--no-playlist", *extra_args, url)
    if code != 0 or not out.strip():
        return None, (out + err).splitlines()
    try:
        return json.loads(out.strip().splitlines()[-1]), []
    except (json.JSONDecodeError, ValueError):
        return None, (out + err).splitlines()


def download_audio(url, fmt_selector, outtmpl, extra_args=()):
    """
    Download audio. Returns (success, path_or_none, fmt_id, abr, error_lines).
    success=True whenever yt-dlp exits 0, regardless of whether we captured the path.
    """
    cmd_args = [
        "-f", fmt_selector,
        "-o", outtmpl,
        "--no-playlist",
        "--quiet",       # Keeps stdout clean for --print parsing
        "--no-progress",
        "--extract-audio",
        "--audio-format", "mp3",
        "--audio-quality", "0",
        "--print", "after_move:filepath",
        "--print", "%(format_id)s",
        "--print", "%(abr)s",
    ] + list(extra_args) + [url]

    code, out, err = _run(*cmd_args)

    if code != 0:
        return False, None, None, 0.0, (out + err).splitlines()

    # Exit 0 = success. Parse --print output from stdout.
    lines = (out or "").strip().splitlines()
    filepath = lines[0].strip() if len(lines) > 0 else None
    fmt_id   = lines[1].strip() if len(lines) > 1 else None
    abr_raw  = lines[2].strip() if len(lines) > 2 else "0"

    try:
        abr = float(abr_raw) if abr_raw not in ("", "NA", "none", "None") else 0.0
    except ValueError:
        abr = 0.0

    # Resolve path: use --print result if it exists, otherwise glob for the file.
    path = None
    if filepath:
        p = Path(filepath)
        if p.exists():
            path = p

    if path is None:
        # --print sometimes doesn't fire (e.g. already-cached, certain extractors).
        # Fall back: find the most recently modified file matching the title stem.
        stem = Path(outtmpl).stem.replace(".%(ext)s", "").replace("%", "")
        # outtmpl looks like /Users/.../Title.%(ext)s — stem is "Title"
        base = Path(outtmpl).parent
        stem_clean = Path(outtmpl).name.replace(".%(ext)s", "")
        matches = sorted(base.glob(f"{stem_clean}.*"), key=lambda p: p.stat().st_mtime, reverse=True)
        if matches:
            path = matches[0]

    return True, path, fmt_id, abr, []


# ── Format analysis ───────────────────────────────────────────────────────────

# ── Error translation ─────────────────────────────────────────────────────────

# The app's Downloader.explain reads the same yt-dlp phrases for the app's own sentences.
# Every phrase matched below is one yt-dlp itself prints (yt_dlp/YoutubeDL.py,
# yt_dlp/extractor/common.py, yt_dlp/extractor/youtube/_video.py), lowercased.
PRIVATE_MESSAGE = "That video is private and cannot be downloaded."
UNAVAILABLE_MESSAGE = "That video is unavailable or has been removed."
REGION_MESSAGE = "That video is not available in your country."
INVALID_URL_MESSAGE = "That doesn't look like a valid URL — paste a full https:// link."
BLOCKED_MESSAGE = "The site blocked this download. Try Beat Key › Run Doctor."
LOGIN_HINT_MESSAGE = "The site is blocking the download. Open it in Firefox, sign in, then retry."


def explain_error(lines, url=""):
    text = " ".join(lines).lower().replace("’", "'")
    if "private video" in text:
        return PRIVATE_MESSAGE
    if "sign in to confirm your age" in text or "age-restricted" in text \
            or "inappropriate for some users" in text:
        return "That video is age-restricted. Open the site in Firefox and sign in, then retry."
    if "not a bot" in text:
        return LOGIN_HINT_MESSAGE
    if "copyright" in text:
        return "This video is blocked due to a copyright claim."
    if "not made this video available in your country" in text \
            or "not available from your location" in text:
        return REGION_MESSAGE
    if "try again later" in text and "rate-limited" in text:
        return "The site is limiting downloads from this Mac. Wait an hour, then try again."
    # YouTube served no audio: its JS challenge went unsolved (no JS runtime, or a stale solver)
    # or it held the formats back. "Requested format is not available" used to fall into the
    # "unavailable" branch below and blame the link.
    if "requested format is not available" in text or "only images are available" in text \
            or "challenge solving failed" in text or "signature solving failed" in text \
            or "no video formats found" in text:
        return BLOCKED_MESSAGE
    if "video unavailable" in text or "this video is unavailable" in text \
            or "this video is not available" in text or "this video has been removed" in text \
            or "this video is no longer available" in text:
        return UNAVAILABLE_MESSAGE
    if "urlopen error" in text or "unable to download webpage" in text \
            or "network is unreachable" in text or "connection" in text:
        return "Network error — check your connection and try again."
    if "unsupported url" in text or "is not a valid url" in text \
            or (url and not url.startswith("http")):
        return INVALID_URL_MESSAGE
    if "sign in" in text or "login" in text:
        return LOGIN_HINT_MESSAGE
    if lines:
        for line in reversed(lines):
            line = line.strip()
            if line and "github.com" not in line and "yt-dlp -U" not in line:
                return f"Download failed: {line}"
    return "Download failed for an unknown reason."


def safe_name(text):
    for ch in r'\/:*?"<>|[]':
        text = text.replace(ch, "_")
    return text.strip(". ") or "audio"


# ── Main ──────────────────────────────────────────────────────────────────────

def run_download(url, silent=False):
    """
    Download one URL. Returns the output Path on success, None on failure.
    If silent=True, errors go to stderr and only the filepath is printed to stdout
    (for use when called from a shell script).
    """
    def _fail(msg):
        print(msg, file=sys.stderr) if silent else print(msg)
        return None

    # The one retry layer: each strategy fetches the metadata and downloads with the same
    # arguments; the first strategy that gets the file wins. run.sh upgrades yt-dlp weekly.
    meta_err, download_err = [], []
    announced = reached_download = False
    success, bl_path = False, None
    for extra in strategies():
        try:
            info, meta_err = fetch_info(url, extra_args=extra)
        except Exception as exc:
            meta_err = [str(exc)]
            info = None
        if not info:
            continue
        title = safe_name(info.get("title") or "audio")
        if not silent and not announced:
            print("Downloading...")
            announced = True
        baseline_tmpl = str(DOWNLOADS / f"{title}.%(ext)s")
        reached_download = True
        try:
            success, bl_path, _, _, download_err = download_audio(url, "bestaudio/best", baseline_tmpl, extra_args=extra)
        except Exception as exc:
            download_err = [str(exc)]
            success = False
        if success:
            break

    if not success:
        # a strategy that got as far as the download has the more useful error
        return _fail(explain_error(download_err if reached_download else meta_err, url))

    if silent:
        # Print only the filepath so the caller can capture it
        print(str(bl_path) if bl_path else "")
    else:
        if bl_path:
            print(f"Downloaded: {bl_path.name}")
        else:
            print(f"Downloaded to: {DOWNLOADS}")

    return bl_path


def main():
    missing = check_deps()
    if missing:
        print("Missing required tools:\n")
        for name, hint in missing:
            print(f"  {name}")
            print(f"    Install: {hint}\n")
        sys.exit(1)

    # Called with a URL argument — single-shot mode for scripts
    if len(sys.argv) > 1:
        url = sys.argv[1].strip()
        result = run_download(url, silent=True)
        sys.exit(0 if result else 1)

    # Interactive loop mode
    while True:
        try:
            url = input("\nInput URL: ").strip()
        except (EOFError, KeyboardInterrupt):
            print()
            break
        if not url:
            break
        run_download(url, silent=False)


if __name__ == "__main__":
    main()
