#!/usr/bin/env python3
# Same logic and output as get-transcript.ps1: a change in one goes into the other.
"""A YouTube video's subtitles as timestamped plain text, for an AI agent to read.

Picks the track a person would: subtitles uploaded in the language of the original audio, then
YouTube's speech recognition of that audio. YouTube's machine translations are never fetched: they
are rate-limited and add errors on top of the recognition.

Standard library only; needs yt-dlp (winget or pip). Node, when installed, serves as yt-dlp's
JavaScript runtime.

    python get_transcript.py URL [--list] [--lang de] [--every 30] [--out-dir DIR]
"""

from __future__ import annotations

import argparse
import importlib.util
import json
import math
import os
import re
import shutil
import subprocess
import sys
import tempfile
import time
import urllib.request
from pathlib import Path

LANG_RE = re.compile(r"[A-Za-z]{2,3}(?:-[A-Za-z0-9_-]{1,40})?")
SPACE_RE = re.compile(r"[\s\N{NO-BREAK SPACE}]+")
INVISIBLE = dict.fromkeys(map(ord, "\N{LEFT-TO-RIGHT MARK}\N{RIGHT-TO-LEFT MARK}\N{ZERO WIDTH NO-BREAK SPACE}"))

COMMON = [
    "--ignore-config", "--no-playlist", "--skip-download", "--no-progress", "--color", "never",
    # A video without playable formats can still have captions.
    "--ignore-no-formats-error",
    # Otherwise yt-dlp test-downloads a media fragment of uploads younger than two days.
    "--no-check-formats",
]

HINTS = (
    (r"Sign in to confirm you.re not a bot", "YouTube wants proof that this IP is not a bot; wait an hour or try another network"),
    (r"content isn.t available, try again later", "YouTube is rate-limiting this IP, which can last up to an hour"),
    (r"HTTP Error 429", "YouTube rate-limited this IP (HTTP 429); retry in a few minutes"),
    (r"Private video", "the video is private"),
    (r"members-only|Join this channel", "the video is for channel members only"),
    (r"confirm your age", "the video is age-restricted, and this script does not sign in"),
    (r"live event will begin|Premieres in", "the stream or premiere has not started yet"),
    (r"video (?:is )?(?:unavailable|not available)", "the video is unavailable: removed, private, region-blocked or never existed"),
    (r"Unsupported URL|is not a valid URL", "this is not a video URL yt-dlp understands"),
)

PIP_LINE = 'python -m pip install --user --upgrade "yt-dlp[default,curl-cffi]"'
# Without curl_cffi YouTube rate-limits subtitle downloads sooner.
NO_IMPERSONATION = f"curl_cffi missing; install: {PIP_LINE}"
INSTALL = (
    "yt-dlp is not installed. Either line works, no admin rights needed:\n"
    "  winget install --id yt-dlp.yt-dlp --exact\n"
    f"  {PIP_LINE}"
)
RELEASES = "https://api.github.com/repos/yt-dlp/yt-dlp/releases/latest"


class Failure(Exception):
    pass


def find_ytdlp() -> list[str] | None:
    found = shutil.which("yt-dlp")
    if found:
        return [found]
    if os.name == "nt":
        # winget puts it here, but only shells started after the install have the folder on PATH.
        link = Path(os.environ.get("LOCALAPPDATA", "")) / "Microsoft" / "WinGet" / "Links" / "yt-dlp.exe"
        if link.is_file():
            return [str(link)]
    # pip --user can leave the yt-dlp command outside PATH; the module still runs.
    if importlib.util.find_spec("yt_dlp"):
        return [sys.executable, "-m", "yt_dlp"]
    return None


def latest_version(cache_dir: Path) -> str | None:
    """The newest yt-dlp release, asked from GitHub at most every 12 hours; None when offline."""
    cache = cache_dir / "yt-dlp-latest.txt"
    try:
        if time.time() - cache.stat().st_mtime < 12 * 3600:
            return cache.read_text(encoding="utf-8").strip() or None
    except OSError:
        pass
    headers = {"Accept": "application/vnd.github+json", "User-Agent": "youtube-subtitles-skill"}
    try:
        with urllib.request.urlopen(urllib.request.Request(RELEASES, headers=headers), timeout=5) as r:
            tag = str(json.load(r).get("tag_name") or "")
    except (OSError, ValueError):
        return None
    if not re.fullmatch(r"\d{4}\.\d{2}\.\d{2}(?:\.\d+)?", tag):
        return None
    cache.write_text(tag, encoding="utf-8")
    return tag


def update_line(cmd: list[str]) -> str:
    if len(cmd) > 1 or Path(cmd[0]).parent.name.lower() == "scripts":
        return PIP_LINE
    if "winget" in cmd[0].lower():
        return "winget upgrade --id yt-dlp.yt-dlp"
    return "yt-dlp -U"


def version_status(cmd: list[str], cache_dir: Path, local: str | None = None) -> str:
    """'2026.10.26, latest is 2026.12.06; update: ...': YouTube breaks old yt-dlp versions within weeks."""
    if not local:
        local = run(cmd, ["--version"])[1].strip() or "unknown"
    latest = latest_version(cache_dir)
    if not latest:
        return f"{local} (latest release unknown)"
    key = lambda v: tuple(int(n) for n in re.findall(r"\d+", v))  # noqa: E731
    if key(local) >= key(latest):
        return f"{local}, the latest"
    return f"{local}, latest is {latest}; update: {update_line(cmd)}"


def hint(text: str) -> str | None:
    return next((h for pattern, h in HINTS if re.search(pattern, text, re.IGNORECASE)), None)


def impersonation(text: str) -> str:
    return f"\nwarning   {NO_IMPERSONATION}" if "no impersonate target is available" in text else ""


def failed(what: str, text: str, version: str) -> Failure:
    reason = hint(text) or "reason not recognised; an outdated yt-dlp is the usual cause, update it and retry"
    errors = "".join(f"\n  {e}" for e in [ln for ln in text.splitlines() if ln.startswith("ERROR:")][-3:])
    return Failure(f"{what} failed: {reason}{errors}{impersonation(text)}\nyt-dlp    {version}")


def base(code: str) -> str:
    """'en-US', 'en-orig' and 'EN' all become 'en'."""
    code = code.lower()
    if code.endswith("-orig"):
        code = code[: -len("-orig")]
    return code.split("-")[0]


def track_keys(tracks) -> list[str]:
    # Drops live_chat and anything else that is not a language code.
    return [k for k in tracks if LANG_RE.fullmatch(k)] if isinstance(tracks, dict) else []


def fmt_time(seconds: float) -> str:
    s = int(seconds)
    return f"{s // 3600}:{s // 60 % 60:02d}:{s % 60:02d}" if s >= 3600 else f"{s // 60:02d}:{s % 60:02d}"


def audio_languages(formats) -> tuple[list[str], str | None]:
    """Audio languages with the original first; a dubbed video has several, the original marked 10."""
    prefs: dict[str, int] = {}
    for f in formats if isinstance(formats, list) else []:
        if not isinstance(f, dict) or f.get("acodec", "none") == "none":
            continue
        lang, pref = f.get("language"), f.get("language_preference")
        pref = int(pref) if isinstance(pref, (int, float)) else -1
        # -10 is audio description for the blind, never the spoken original.
        if isinstance(lang, str) and LANG_RE.fullmatch(lang) and pref != -10:
            prefs[lang] = max(prefs.get(lang, -1), pref)
    original = next((lang for lang, pref in prefs.items() if pref == 10), None)
    if original is None and len(prefs) == 1:
        original = next(iter(prefs))
    return sorted(prefs, key=lambda lang: (lang != original, lang)), original


class Video:
    def __init__(self, meta: dict):
        self.meta = meta
        self.manual = track_keys(meta.get("subtitles"))
        self.auto = track_keys(meta.get("automatic_captions"))
        self.audio, self.original = audio_languages(meta.get("formats"))
        # Speech recognition of the audio is "<lang>-orig"; every other automatic key is a machine translation.
        origs = [c for c in self.auto if c.endswith("-orig")]
        if not origs and len(self.auto) == 1:
            # A track YouTube cannot translate comes alone and without the -orig label.
            origs = list(self.auto)
        if self.original:
            origs.sort(key=lambda c: (base(c) != base(self.original), c))
        else:
            # Without formats (bot check) the only hints left are yt-dlp's guess and a lone recognition track.
            lang = meta.get("language")
            if isinstance(lang, str) and LANG_RE.fullmatch(lang):
                self.original = lang
            elif len(origs) == 1:
                self.original = base(origs[0])
        self.origs = origs

    def audio_line(self) -> str:
        if not self.original:
            return "unknown"
        dubbed = [a for a in self.audio if a != self.original]
        return f"{self.original} (original)" + (f"; dubbed: {', '.join(dubbed)}" if dubbed else "")

    def find(self, want: str) -> tuple[str, str] | None:
        low = want.lower()
        for code in self.manual:
            if code.lower() == low:
                return code, "manual"
        # "en" also takes regional ("en-GB") and named ("en-eEY6OEpapPo") uploaded tracks.
        for code in self.manual:
            if code.lower().startswith(low + "-"):
                return code, "manual"
        for code in self.origs:
            if code.lower() in (low, low + "-orig", base(low) + "-orig", base(low)):
                return code, "auto"
        return None

    def choose(self, lang: str | None) -> tuple[str, str]:
        if lang:
            found = self.find(lang)
            if found:
                return found
            raise Failure(
                f"No subtitles in {lang!r}. Uploaded: {', '.join(self.manual) or 'none'}; "
                f"speech recognition: {', '.join(self.origs) or 'none'}. Machine translations are not fetched."
            )
        # The base code, so audio "en-US" also takes uploaded "en" or "en-GB" subtitles.
        spoken = base(self.original) if self.original else (base(self.origs[0]) if self.origs else None)
        found = self.find(spoken) if spoken else None
        if found:
            return found
        if self.manual:
            return self.manual[0], "manual"
        if self.origs:
            return self.origs[0], "auto"
        raise Failure("Only machine translations exist for this video; nothing was fetched.")


def clean(events, rolling: bool) -> list[tuple[float, str]]:
    """One entry per caption line; automatic captions re-show and grow the previous line."""
    cues: list[tuple[float, str]] = []
    for ev in events if isinstance(events, list) else []:
        segs = ev.get("segs") if isinstance(ev, dict) else None
        if not segs:
            continue
        raw = "".join(str(s.get("utf8", "")) for s in segs if isinstance(s, dict))
        lines = [t for t in (SPACE_RE.sub(" ", ln.translate(INVISIBLE)).strip() for ln in raw.split("\n")) if t]
        if not lines:
            continue
        start = ev.get("tStartMs") or 0
        start = start / 1000 if isinstance(start, (int, float)) else 0.0
        for text in lines if rolling else [" ".join(lines)]:
            if cues:
                last = cues[-1][1]
                if text == last:
                    continue
                if rolling and text.startswith(last + " "):
                    cues[-1] = (cues[-1][0], text)
                    continue
            cues.append((start, text))
    return cues


def group(cues: list[tuple[float, str]], every: int) -> list[str]:
    """Lines of about `every` seconds of speech, so timestamps cost few tokens."""
    lines: list[str] = []
    line_start = None
    for start, text in cues:
        if line_start is None or start - line_start >= every:
            lines.append(f"[{fmt_time(start)}] {text}")
            line_start = start
        else:
            lines[-1] += " " + text
    return lines


def run(cmd: list[str], args: list[str]) -> tuple[int, str]:
    p = subprocess.run(cmd + args, stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
                       encoding="utf-8", errors="replace")
    return p.returncode, p.stdout or ""


def main() -> int:
    for stream in (sys.stdout, sys.stderr):
        # Titles and transcripts are rarely in a Windows console's legacy codepage.
        if hasattr(stream, "reconfigure"):
            stream.reconfigure(encoding="utf-8", errors="replace")
    ap = argparse.ArgumentParser(description="A YouTube video's subtitles as timestamped plain text.")
    ap.add_argument("url")
    ap.add_argument("--lang", help='a track language such as "en" or "de", or an exact code from --list')
    ap.add_argument("--list", action="store_true", help="list audio languages and tracks, download nothing")
    ap.add_argument("--every", type=int, default=30, help="seconds of speech per output line (default 30)")
    ap.add_argument("--out-dir", type=Path, default=Path(tempfile.gettempdir()) / "youtube-subtitles")
    a = ap.parse_args()

    cmd = find_ytdlp()
    if not cmd:
        print(INSTALL, file=sys.stderr)
        return 2
    common = list(COMMON)
    # yt-dlp enables only Deno by default; Node works as well when it is already installed.
    if shutil.which("node"):
        common += ["--js-runtimes", "node"]

    a.out_dir.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(prefix="run-", dir=a.out_dir) as work:
        # Probe: metadata, audio languages and the track list in one player request.
        code, out = run(cmd, common + ["--write-info-json", "-P", work, "-o", "info", "--", a.url])
        info = Path(work) / "info.info.json"
        if code or not info.is_file():
            raise failed("Reading the video", out, version_status(cmd, a.out_dir))
        meta = json.loads(info.read_text(encoding="utf-8"))
        v = Video(meta)
        version = version_status(cmd, a.out_dir, (meta.get("_version") or {}).get("version"))

        if not (v.manual or v.auto):
            reason = hint(out)
            raise Failure(f"No subtitles: {reason}" if reason else
                          "This video has no subtitles and no automatic captions; it cannot be read as text.")

        if a.list:
            print(f"title     {meta.get('title')}")
            print(f"audio     {v.audio_line()}")
            print(f"uploaded  {', '.join(v.manual) or 'none'}")
            print(f"speech    {', '.join(v.origs) or 'none'}   (YouTube's speech recognition)")
            if len(v.auto) > len(v.origs):
                print(f"skipped   {len(v.auto) - len(v.origs)} machine translations")
            print(f"yt-dlp    {version}")
            return 0

        track, kind = v.choose(a.lang)
        # Reuses the probe's info, so YouTube sees no second player request.
        flag = "--write-subs" if kind == "manual" else "--write-auto-subs"
        _, out = run(cmd, ["--load-info-json", str(info)] + common +
                     [flag, "--sub-langs", track, "--sub-format", "json3", "-P", work, "-o", "sub"])
        sub = Path(work) / f"sub.{track}.json3"
        if not sub.is_file():
            raise failed(f"Downloading track {track}", out, version)
        cues = clean(json.loads(sub.read_text(encoding="utf-8")).get("events"), rolling=kind == "auto")
    if not cues:
        raise Failure(f"Track {track} is empty.")

    lines = group(cues, max(5, a.every))
    path = a.out_dir / f"{meta.get('id')}.{track}.txt"
    with open(path, "w", encoding="utf-8", newline="\n") as f:
        f.write("\n".join(lines) + "\n")

    secs = meta.get("duration") or 0
    words = sum(len(t.split()) for _, t in cues)
    source = "uploaded subtitles" if kind == "manual" else "YouTube speech recognition; names and numbers may be garbled"
    if v.original and base(track) != base(v.original):
        source += "; not the language of the original audio"
    print(f"title     {meta.get('title')}")
    print(f"channel   {meta.get('channel') or meta.get('uploader')}")
    print(f"url       https://youtu.be/{meta.get('id')}")
    if secs:
        print(f"duration  {fmt_time(secs)}")
    print(f"audio     {v.audio_line()}")
    print(f"track     {track}, {source}")
    print(f"words     {words}" + (f", {math.floor(words / (secs / 60) + 0.5)} per minute" if secs else ""))
    if meta.get("chapters"):
        print("chapters")
        for ch in meta["chapters"]:
            print(f"  [{fmt_time(ch.get('start_time') or 0)}] {ch.get('title', '')}")
    print(f"lines     {len(lines)}, one per {max(5, a.every)} s of speech")
    print(f"file      {path}{impersonation(out)}")
    print(f"yt-dlp    {version}")
    return 0


if __name__ == "__main__":
    try:
        sys.exit(main())
    except Failure as e:
        print(e, file=sys.stderr)
        sys.exit(1)
    except KeyboardInterrupt:
        sys.exit(130)
