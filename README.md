# grigorov-skills

Agent skills: folders with a `SKILL.md` and the scripts it uses. Claude Code loads a skill by itself
when a request matches its description. The repository is also a Claude Code plugin marketplace.

| Skill | What it does |
|---|---|
| [youtube-subtitles](skills/youtube-subtitles/SKILL.md) | A YouTube video's subtitles as plain text, so the agent can summarise, explain or quote it |

## Install

In any terminal (cmd, PowerShell, bash):

```
claude plugin marketplace add dimitar-grigorov/grigorov-skills
claude plugin install youtube-subtitles@grigorov-skills
```

Restart Claude Code; `/skills` lists the new skill. To update later:
`claude plugin marketplace update grigorov-skills` and `claude plugin update youtube-subtitles@grigorov-skills`.

Without the plugin system, copy a folder from `skills/` into `~/.claude/skills/`
(`%USERPROFILE%\.claude\skills\` on Windows).

## youtube-subtitles

Picks the subtitles a person would: uploaded ones in the language of the original audio, then YouTube's
speech recognition of that audio, never YouTube's machine translations. On a dubbed video the original
audio wins over the dubs.

Needs [yt-dlp](https://github.com/yt-dlp/yt-dlp), installed either way without admin rights:

```
winget install --id yt-dlp.yt-dlp --exact
python -m pip install --user --upgrade "yt-dlp[default]"
```

The helper script exists twice with the same logic and output: Python 3.8+ (`get_transcript.py`) and
PowerShell 7 or 5.1 (`get-transcript.ps1`); the agent runs whichever the machine allows, and without
either it follows the same steps with yt-dlp alone. Node is used as yt-dlp's JavaScript runtime when
present; ffmpeg is not needed. When yt-dlp is missing the skill says so and gives the lines above.

On its own:

```
python skills/youtube-subtitles/scripts/get_transcript.py "https://youtu.be/<id>" [--list] [--lang de] [--every 30]
pwsh skills/youtube-subtitles/scripts/get-transcript.ps1 "https://youtu.be/<id>" [-List] [-Lang de] [-Every 30]
```

## License

MIT
