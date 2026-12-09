---
name: youtube-subtitles
description: Fetches a YouTube video's subtitles as plain text, in the right language, so the video can be summarised, explained or quoted. Use when the user gives a YouTube link and asks what it says, for a summary, the key points, a transcript or a quote. Not for downloading the video or its audio.
---

# A YouTube video from its subtitles

## Run

`${CLAUDE_SKILL_DIR}` is this skill's folder. Two scripts do the same; take the first that runs here:

```
python "${CLAUDE_SKILL_DIR}/scripts/get_transcript.py" "<URL>"
pwsh -NoProfile -File "${CLAUDE_SKILL_DIR}/scripts/get-transcript.ps1" "<URL>"
powershell -NoProfile -ExecutionPolicy Bypass -File "${CLAUDE_SKILL_DIR}/scripts/get-transcript.ps1" "<URL>"
```

On Windows `py` works where `python` is missing. Options: `--list` (`-List`) shows the audio
languages and tracks without downloading, `--lang CODE` (`-Lang`) takes another track, only when the
user asks for a language or a dubbed version, and `--every N` (`-Every`) sets the seconds per line
(default 30).

It prints the title, channel, duration, audio languages, the chosen track, words per minute, the
chapters and the path of a UTF-8 text file: one line per 30 s of speech, each starting with
`[mm:ss]`. Read that file with Read; an hour is about 120 lines and 60 KB, so page a long one.

Exit 2 means yt-dlp is missing: see Setup. Exit 1 prints the reason (private video, bot check,
rate limit, no subtitles); pass it on in plain words.

## Setup

Only when yt-dlp is missing or fails. Give the user the line to run; never install silently.

- `winget install --id yt-dlp.yt-dlp --exact`: one exe, no admin rights, no Python. The script finds
  it at once; a plain `yt-dlp` command needs a new terminal.
- With Python: `python -m pip install --user --upgrade "yt-dlp[default,curl-cffi]"`.
- Linux where pip refuses (Debian, Ubuntu): `pipx install --force "yt-dlp[default,curl-cffi]"`.

Without curl_cffi YouTube rate-limits subtitles sooner; the winget exe has it. Check:
`yt-dlp --list-impersonate-targets`.

Subtitles need neither ffmpeg nor Deno. Node, when installed, is passed to yt-dlp as its JavaScript
runtime; without one yt-dlp warns that the mode is deprecated, and subtitles still came through in
December 2026.

YouTube changes often, so an old yt-dlp is the usual cause of a failure. The script's last line,
`yt-dlp`, compares the installed version with the latest release (asked from GitHub at most every 12
hours); when it is behind, tell the user and give the update line it shows.

## By hand

When neither script can run, the same rules with yt-dlp alone:

1. Original audio language: `yt-dlp --ignore-config --skip-download --ignore-no-formats-error -O "%(language)s" "<URL>"`.
2. Tracks: the same flags plus `--extractor-args youtube:skip=translated_subs --list-subs`, written
   to a file. A dubbed video lists over 150 automatic tracks (140 KB), so search the file for the
   "Available subtitles" section and for lines with "(Original)" instead of reading it whole.
3. Download the chosen code: `yt-dlp --ignore-config --skip-download --write-subs` (uploaded) or
   `--write-auto-subs` (speech recognition) `--sub-langs CODE --sub-format srv1 -o "<dir>/%(id)s" "<URL>"`.
   srv1 is flat XML without the rolling repeats of VTT; apostrophes arrive escaped twice (`&amp;#39;`).

## Which track

- The language of the original audio, not the user's. A dubbed video has an audio track per language,
  and YouTube marks the original one.
- In order: subtitles uploaded in that language (also regional `en-GB` or named `en-xxxx` tracks),
  then `<lang>-orig`, YouTube's speech recognition of that audio, then any uploaded track, then any
  `-orig` track.
- Never an automatic track without `-orig`, such as `bg` on an English video: it is YouTube's machine
  translation, rate-limited (HTTP 429) and worse than translating the original yourself.
- No subtitles at all, or a track that is mostly `[Music]`: say so and stop.

## Reading the transcript

- Speech recognition garbles names, numbers and technical terms; uploaded subtitles rarely do.
- A moment in the video links as `https://youtu.be/<id>?t=<seconds>`.
- Under about 90 words per minute much of the video is visual, and the transcript misses it.
