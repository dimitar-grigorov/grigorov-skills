# Same logic and output as get_transcript.py: a change in one goes into the other.
<#
.SYNOPSIS
    A YouTube video's subtitles as timestamped plain text, for an AI agent to read.

.DESCRIPTION
    Picks the track a person would: subtitles uploaded in the language of the original audio, then
    YouTube's speech recognition of that audio. YouTube's machine translations are never fetched:
    they are rate-limited and add errors on top of the recognition.
    Needs only yt-dlp (winget or pip). Node, when installed, serves as yt-dlp's JavaScript runtime.
    Runs on PowerShell 7 and Windows PowerShell 5.1.

.EXAMPLE
    get-transcript.ps1 https://youtu.be/dQw4w9WgXcQ
    get-transcript.ps1 https://youtu.be/dQw4w9WgXcQ -List
    get-transcript.ps1 https://youtu.be/dQw4w9WgXcQ -Lang de
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory = $true, Position = 0)][string]$Url,
    # A track language such as "en" or "de", or an exact code from -List.
    [string]$Lang,
    # Lists the audio languages and subtitle tracks, downloads nothing.
    [switch]$List,
    [string]$OutDir = (Join-Path ([IO.Path]::GetTempPath()) 'youtube-subtitles'),
    # Seconds of speech per output line; each line starts with its timestamp.
    [ValidateRange(5, 600)][int]$Every = 30
)

$ErrorActionPreference = 'Stop'
$Utf8 = New-Object Text.UTF8Encoding $false
# Titles and transcripts are rarely in the console's legacy codepage.
[Console]::OutputEncoding = $Utf8
# Bidi marks and BOMs left in caption text; built from code points so the file stays ASCII for 5.1.
$Invisible = '[' + [char]0x200E + [char]0x200F + [char]0xFEFF + ']'
$Space = '[\s' + [char]0x00A0 + ']+'
$LangRe = '^[A-Za-z]{2,3}(-[A-Za-z0-9_-]{1,40})?$'
$PipLine = 'python -m pip install --user --upgrade "yt-dlp[default,curl-cffi]"'
# Without curl_cffi YouTube rate-limits subtitle downloads sooner.
$NoImpersonation = "curl_cffi missing; install: $PipLine"
$Releases = 'https://api.github.com/repos/yt-dlp/yt-dlp/releases/latest'

function Stop-WithError([string]$Message, [int]$Code = 1) {
    [Console]::Error.WriteLine($Message)
    exit $Code
}

# Windows PowerShell turns native stderr lines into errors, which 'Stop' would throw on.
function Invoke-Native([string]$Exe, [string[]]$Arguments) {
    $saved = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    try { $lines = & $Exe @Arguments 2>&1 | ForEach-Object { "$_" } }
    finally { $ErrorActionPreference = $saved }
    [pscustomobject]@{ Code = $LASTEXITCODE; Text = ($lines -join "`n") }
}

function Find-YtDlp {
    $cmd = Get-Command yt-dlp -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($cmd) { return , @($cmd.Source) }
    # winget puts it here, but only shells started after the install have the folder on PATH.
    $link = Join-Path $env:LOCALAPPDATA 'Microsoft\WinGet\Links\yt-dlp.exe'
    if (Test-Path $link) { return , @($link) }
    # pip --user can leave the yt-dlp command outside PATH; the module still runs.
    foreach ($py in 'py', 'python') {
        if (Get-Command $py -CommandType Application -ErrorAction SilentlyContinue) {
            if ((Invoke-Native $py @('-m', 'yt_dlp', '--version')).Code -eq 0) { return , @($py, '-m', 'yt_dlp') }
        }
    }
    return $null
}

function Invoke-YtDlp([string[]]$Arguments) {
    Invoke-Native $script:YtDlp[0] (@($script:YtDlp | Select-Object -Skip 1) + $Arguments)
}

# The newest yt-dlp release, asked from GitHub at most every 12 hours; $null when offline.
function Get-LatestYtDlp {
    $cache = Join-Path $OutDir 'yt-dlp-latest.txt'
    if ((Test-Path $cache) -and ((Get-Date) - (Get-Item $cache).LastWriteTime).TotalHours -lt 12) {
        $tag = [IO.File]::ReadAllText($cache).Trim()
        if ($tag) { return $tag } else { return $null }
    }
    try {
        # Windows PowerShell may still default to TLS 1.0, which GitHub refuses.
        [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
        $headers = @{ 'User-Agent' = 'youtube-subtitles-skill'; Accept = 'application/vnd.github+json' }
        $tag = [string](Invoke-RestMethod -Uri $Releases -Headers $headers -TimeoutSec 5 -UseBasicParsing).tag_name
    }
    catch { return $null }
    if ($tag -notmatch '^\d{4}\.\d{2}\.\d{2}(\.\d+)?$') { return $null }
    [IO.File]::WriteAllText($cache, $tag)
    return $tag
}

function Get-UpdateLine {
    $exe = $script:YtDlp[0]
    if ($script:YtDlp.Count -gt 1 -or (Split-Path (Split-Path $exe -Parent) -Leaf) -eq 'Scripts') { return $PipLine }
    if ($exe -match 'winget') { return 'winget upgrade --id yt-dlp.yt-dlp' }
    return 'yt-dlp -U'
}

function ConvertTo-VersionKey([string]$Version) {
    (@([regex]::Matches($Version, '\d+') | ForEach-Object { '{0:D10}' -f [int64]$_.Value })) -join '.'
}

# '2026.10.26, latest is 2026.12.06; update: ...': YouTube breaks old yt-dlp versions within weeks.
function Get-VersionStatus([string]$Local) {
    if (-not $Local) { $Local = (Invoke-YtDlp @('--version')).Text.Trim() }
    if (-not $Local) { $Local = 'unknown' }
    $latest = Get-LatestYtDlp
    if (-not $latest) { return "$Local (latest release unknown)" }
    if ((ConvertTo-VersionKey $Local) -ge (ConvertTo-VersionKey $latest)) { return "$Local, the latest" }
    return "$Local, latest is $latest; update: $(Get-UpdateLine)"
}

$Hints = @(
    @('Sign in to confirm you.re not a bot', 'YouTube wants proof that this IP is not a bot; wait an hour or try another network'),
    @('content isn.t available, try again later', 'YouTube is rate-limiting this IP, which can last up to an hour'),
    @('HTTP Error 429', 'YouTube rate-limited this IP (HTTP 429); retry in a few minutes'),
    @('Private video', 'the video is private'),
    @('members-only|Join this channel', 'the video is for channel members only'),
    @('confirm your age', 'the video is age-restricted, and this script does not sign in'),
    @('live event will begin|Premieres in', 'the stream or premiere has not started yet'),
    @('video (is )?(unavailable|not available)', 'the video is unavailable: removed, private, region-blocked or never existed'),
    @('Unsupported URL|is not a valid URL', 'this is not a video URL yt-dlp understands')
)

function Get-Hint([string]$Text) {
    foreach ($h in $Hints) { if ($Text -match $h[0]) { return $h[1] } }
    return $null
}

function Get-Impersonation([string]$Text) {
    if ($Text -match 'no impersonate target is available') { return "`nwarning   $NoImpersonation" }
    return ''
}

function Stop-YtDlpFailed([string]$What, [string]$Text, [string]$Version) {
    $hint = Get-Hint $Text
    if (-not $hint) { $hint = 'reason not recognised; an outdated yt-dlp is the usual cause, update it and retry' }
    $errors = @($Text -split "`n" | Where-Object { $_ -match '^ERROR:' } | Select-Object -Last 3)
    Stop-WithError ("$What failed: $hint" + $(if ($errors) { "`n  " + ($errors -join "`n  ") } else { '' }) +
        (Get-Impersonation $Text) + "`nyt-dlp    $Version")
}

# 'en-US', 'en-orig' and 'EN' all become 'en'.
function Get-Base([string]$Code) { ($Code.ToLower() -replace '-orig$', '').Split('-')[0] }

function Get-TrackKeys($Tracks) {
    if (-not $Tracks) { return @() }
    # Drops live_chat and anything else that is not a language code.
    @($Tracks.PSObject.Properties.Name | Where-Object { $_ -match $LangRe })
}

function Format-Time([double]$Seconds) {
    $s = [int][math]::Floor($Seconds)
    if ($s -ge 3600) { '{0}:{1:00}:{2:00}' -f [math]::Floor($s / 3600), ([math]::Floor($s / 60) % 60), ($s % 60) }
    else { '{0:00}:{1:00}' -f [math]::Floor($s / 60), ($s % 60) }
}

function Find-Track([string]$Want) {
    $low = $Want.ToLower()
    foreach ($c in $manual) { if ($c.ToLower() -eq $low) { return @($c, 'manual') } }
    # "en" also takes regional ("en-GB") and named ("en-eEY6OEpapPo") uploaded tracks.
    foreach ($c in $manual) { if ($c.ToLower().StartsWith("$low-")) { return @($c, 'manual') } }
    $base = Get-Base $low
    foreach ($c in $origs) {
        if (@($low, "$low-orig", "$base-orig", $base) -contains $c.ToLower()) { return @($c, 'auto') }
    }
    return $null
}

$script:YtDlp = Find-YtDlp
if (-not $script:YtDlp) {
    Stop-WithError ("yt-dlp is not installed. Either line works, no admin rights needed:`n" +
        "  winget install --id yt-dlp.yt-dlp --exact`n" +
        "  $PipLine") 2
}

$common = @(
    '--ignore-config', '--no-playlist', '--skip-download', '--no-progress', '--color', 'never',
    # A video without playable formats can still have captions.
    '--ignore-no-formats-error',
    # Otherwise yt-dlp test-downloads a media fragment of uploads younger than two days.
    '--no-check-formats'
)
# yt-dlp enables only Deno by default; Node works as well when it is already installed.
if (Get-Command node -CommandType Application -ErrorAction SilentlyContinue) { $common += @('--js-runtimes', 'node') }

New-Item -ItemType Directory -Force -Path $OutDir | Out-Null
$work = Join-Path $OutDir ('run-' + [guid]::NewGuid().ToString('N').Substring(0, 8))
New-Item -ItemType Directory -Path $work | Out-Null

try {
    # Probe: metadata, audio languages and the track list in one player request.
    $r = Invoke-YtDlp ($common + @('--write-info-json', '-P', $work, '-o', 'info', '--', $Url))
    $infoPath = Join-Path $work 'info.info.json'
    if ($r.Code -ne 0 -or -not (Test-Path $infoPath)) { Stop-YtDlpFailed 'Reading the video' $r.Text (Get-VersionStatus) }
    $meta = [IO.File]::ReadAllText($infoPath, $Utf8) | ConvertFrom-Json
    $version = Get-VersionStatus $(if ($meta._version) { $meta._version.version })

    $manual = Get-TrackKeys $meta.subtitles
    $auto = Get-TrackKeys $meta.automatic_captions

    # Audio languages: a dubbed video has several, and YouTube marks the original with preference 10.
    $audio = @{}
    foreach ($f in @($meta.formats)) {
        if (-not $f -or -not $f.acodec -or $f.acodec -eq 'none' -or -not ($f.language -match $LangRe)) { continue }
        $pref = if ($null -ne $f.language_preference) { [int]$f.language_preference } else { -1 }
        # -10 is audio description for the blind, never the spoken original.
        if ($pref -eq -10) { continue }
        if (-not $audio.ContainsKey($f.language) -or $audio[$f.language] -lt $pref) { $audio[$f.language] = $pref }
    }
    $original = @($audio.Keys | Where-Object { $audio[$_] -eq 10 }) | Select-Object -First 1
    if (-not $original -and $audio.Count -eq 1) { $original = @($audio.Keys)[0] }

    # Speech recognition of the audio is "<lang>-orig"; every other automatic key is a machine translation.
    $origs = @($auto | Where-Object { $_ -like '*-orig' })
    # A track YouTube cannot translate comes alone and without the -orig label.
    if (-not $origs -and $auto.Count -eq 1) { $origs = @($auto) }
    if ($original) { $origs = @($origs | Sort-Object { (Get-Base $_) -ne (Get-Base $original) }, { $_ }) }
    else {
        # Without formats (bot check) the only hints left are yt-dlp's guess and a lone recognition track.
        if ($meta.language -match $LangRe) { $original = $meta.language }
        elseif ($origs.Count -eq 1) { $original = Get-Base $origs[0] }
    }
    $dubbed = @($audio.Keys | Where-Object { $original -and $_ -ne $original } | Sort-Object)
    $audioLine = if ($original) { "$original (original)" + $(if ($dubbed) { "; dubbed: $($dubbed -join ', ')" } else { '' }) } else { 'unknown' }

    if (-not ($manual -or $auto)) {
        $hint = Get-Hint $r.Text
        if ($hint) { Stop-WithError "No subtitles: $hint" }
        Stop-WithError 'This video has no subtitles and no automatic captions; it cannot be read as text.'
    }

    if ($List) {
        Write-Output "title     $($meta.title)"
        Write-Output "audio     $audioLine"
        Write-Output "uploaded  $(if ($manual) { $manual -join ', ' } else { 'none' })"
        Write-Output "speech    $(if ($origs) { $origs -join ', ' } else { 'none' })   (YouTube's speech recognition)"
        if ($auto.Count -gt $origs.Count) { Write-Output "skipped   $($auto.Count - $origs.Count) machine translations" }
        Write-Output "yt-dlp    $version"
        exit 0
    }

    $track = $null
    if ($Lang) {
        $track = Find-Track $Lang
        if (-not $track) {
            Stop-WithError ("No subtitles in '$Lang'. Uploaded: $(if ($manual) { $manual -join ', ' } else { 'none' }); " +
                "speech recognition: $(if ($origs) { $origs -join ', ' } else { 'none' }). Machine translations are not fetched.")
        }
    }
    else {
        # The base code, so audio "en-US" also takes uploaded "en" or "en-GB" subtitles.
        $spoken = if ($original) { Get-Base $original } elseif ($origs) { Get-Base $origs[0] } else { $null }
        if ($spoken) { $track = Find-Track $spoken }
        if (-not $track -and $manual) { $track = @($manual[0], 'manual') }
        if (-not $track -and $origs) { $track = @($origs[0], 'auto') }
        if (-not $track) { Stop-WithError 'Only machine translations exist for this video; nothing was fetched.' }
    }
    $code, $kind = $track

    # Reuses the probe's info, so YouTube sees no second player request.
    $flag = if ($kind -eq 'manual') { '--write-subs' } else { '--write-auto-subs' }
    $r = Invoke-YtDlp (@('--load-info-json', $infoPath) + $common +
        @($flag, '--sub-langs', $code, '--sub-format', 'json3', '-P', $work, '-o', 'sub'))
    $subPath = Join-Path $work "sub.$code.json3"
    if (-not (Test-Path $subPath)) { Stop-YtDlpFailed "Downloading track $code" $r.Text $version }
    $note = Get-Impersonation $r.Text
    $doc = [IO.File]::ReadAllText($subPath, $Utf8) | ConvertFrom-Json

    # One entry per caption line; automatic captions re-show and grow the previous line.
    $rolling = $kind -eq 'auto'
    $cues = New-Object System.Collections.Generic.List[object]
    foreach ($ev in @($doc.events)) {
        if (-not $ev -or -not $ev.segs) { continue }
        $raw = -join @($ev.segs | ForEach-Object { $_.utf8 })
        $lines = @($raw -split "`n" | ForEach-Object { (($_ -replace $Invisible, '') -replace $Space, ' ').Trim() } | Where-Object { $_ })
        if (-not $lines) { continue }
        $start = if ($ev.tStartMs) { [double]$ev.tStartMs / 1000 } else { 0 }
        $parts = if ($rolling) { $lines } else { , ($lines -join ' ') }
        foreach ($text in $parts) {
            if ($cues.Count -gt 0) {
                $last = $cues[$cues.Count - 1]
                if ($text -eq $last.Text) { continue }
                if ($rolling -and $text.StartsWith($last.Text + ' ')) { $last.Text = $text; continue }
            }
            $cues.Add([pscustomobject]@{ Start = $start; Text = $text })
        }
    }
    if ($cues.Count -eq 0) { Stop-WithError "Track $code is empty." }

    # Lines of about $Every seconds of speech, so timestamps cost few tokens.
    $out = New-Object Text.StringBuilder
    $lineStart = $null
    $lineCount = 0
    $words = 0
    foreach ($c in $cues) {
        $words += ($c.Text -split ' ').Count
        if ($null -eq $lineStart -or $c.Start - $lineStart -ge $Every) {
            if ($null -ne $lineStart) { [void]$out.Append("`n") }
            [void]$out.Append('[' + (Format-Time $c.Start) + '] ' + $c.Text)
            $lineStart = $c.Start
            $lineCount++
        }
        else { [void]$out.Append(' ' + $c.Text) }
    }
    $file = Join-Path $OutDir "$($meta.id).$code.txt"
    [IO.File]::WriteAllText($file, $out.ToString() + "`n", $Utf8)

    $secs = if ($meta.duration) { [double]$meta.duration } else { 0 }
    $source = if ($kind -eq 'manual') { 'uploaded subtitles' } else { 'YouTube speech recognition; names and numbers may be garbled' }
    if ($original -and (Get-Base $code) -ne (Get-Base $original)) { $source += '; not the language of the original audio' }
    Write-Output "title     $($meta.title)"
    Write-Output "channel   $(if ($meta.channel) { $meta.channel } else { $meta.uploader })"
    Write-Output "url       https://youtu.be/$($meta.id)"
    if ($secs) { Write-Output "duration  $(Format-Time $secs)" }
    Write-Output "audio     $audioLine"
    Write-Output "track     $code, $source"
    Write-Output "words     $words$(if ($secs) { ', ' + [math]::Floor($words / ($secs / 60) + 0.5) + ' per minute' })"
    if ($meta.chapters) {
        Write-Output 'chapters'
        foreach ($ch in @($meta.chapters)) { Write-Output "  [$(Format-Time ([double]$ch.start_time))] $($ch.title)" }
    }
    Write-Output "lines     $lineCount, one per $Every s of speech"
    Write-Output "file      $file$note"
    Write-Output "yt-dlp    $version"
}
finally {
    Remove-Item -Recurse -Force -LiteralPath $work -ErrorAction SilentlyContinue
}
