# grigorov-skills

Agent skills for Claude Code.

| Skill | What it does |
|---|---|
| [youtube-subtitles](skills/youtube-subtitles/SKILL.md) | A YouTube video's subtitles as plain text, in the language of the original audio |

## Install

```
claude plugin marketplace add dimitar-grigorov/grigorov-skills
claude plugin install youtube-subtitles@grigorov-skills
```

Restart Claude Code. youtube-subtitles needs [yt-dlp](https://github.com/yt-dlp/yt-dlp)
(`winget install --id yt-dlp.yt-dlp --exact`); the skill says so when it is missing.

Update: `claude plugin marketplace update grigorov-skills`, then
`claude plugin update youtube-subtitles@grigorov-skills`.

## License

MIT
