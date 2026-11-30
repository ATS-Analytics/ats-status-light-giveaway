# Claude status: shows what your Claude Code sessions are doing, across all of them.
#   Claude is waiting on you (a question, a permission prompt): orange
#   A reply finished (new info): blue, until you look at that session in the desktop app
#     (or for 10 minutes, for sessions the app can't tell about)
#   Claude is working: green
#   Nothing going on, or Claude closed: off
# Orange beats blue, and blue beats green.
# The session states come from claude-hook.ps1, which Claude Code runs as a hook.
param($LightRoot)

$ErrorActionPreference = 'Stop'

$Name = 'Claude status'
$Order = 2
$FlashColor = 'FFFFFF'   # white blink when this program is picked

$SessionDir = Join-Path $LightRoot 'claude-sessions'
$DoneMinutes = 10        # how long blue stays on after a reply finishes
$StaleMinutes = 30       # "working" with no transcript activity this long is treated as finished
$PruneDays = 7           # forget sessions untouched this long

$Green = '00FF00'; $Orange = 'FF4600'; $Blue = '0050FF'; $Off = '000000'

# The desktop app keeps a record of each Code-tab session, including when you last focused it.
# This is the app's own internal file format; if it changes, blue just falls back to fading.
$AppDataRoot = Join-Path $env:LOCALAPPDATA 'Claude-Data'
$appRecords = @{}        # app session file -> @{ Path; Stamp; Cli (CLI session ids); FocusedAt }
$appScannedAt = [datetime]::MinValue
$seen = @{}              # "<session id>|<reply finish time>" -> true once you've seen that reply

if (-not ('ATSStatusLight.Win32' -as [type])) {
    Add-Type -Namespace ATSStatusLight -Name Win32 -MemberDefinition @'
[DllImport("user32.dll")] public static extern IntPtr GetForegroundWindow();
[DllImport("user32.dll")] public static extern uint GetWindowThreadProcessId(IntPtr hWnd, out uint processId);
'@
}

$cache = @{}             # last good read of each session file, in case one is mid-write
$activity = @{}          # transcript path -> when we first saw it and when it last grew
$lastPrune = [datetime]::MinValue

function Get-TranscriptActivity([string]$Path) {
    # Opening the file gives its live size even while Claude has it open; the folder listing can lag.
    $length = -1L
    if ($Path) {
        try {
            $stream = [System.IO.File]::Open($Path, [System.IO.FileMode]::Open,
                [System.IO.FileAccess]::Read, [System.IO.FileShare]'ReadWrite, Delete')
            $length = $stream.Length
            $stream.Dispose()
        }
        catch { }
    }
    $entry = $activity[$Path]
    if (-not $entry) {
        $entry = @{ Length = $length; FirstSeen = Get-Date; Grew = [datetime]::MinValue }
        $activity[$Path] = $entry
    }
    elseif ($length -ne $entry.Length) {
        $entry.Length = $length
        $entry.Grew = Get-Date
    }
    return $entry
}

function Test-ClaudeInFront {
    $window = [ATSStatusLight.Win32]::GetForegroundWindow()
    if ($window -eq [IntPtr]::Zero) { return $false }
    $processId = [uint32]0
    [void][ATSStatusLight.Win32]::GetWindowThreadProcessId($window, [ref]$processId)
    try { return (Get-Process -Id $processId -ErrorAction Stop).ProcessName -eq 'claude' } catch { return $false }
}

function Update-AppRecords {
    # Re-reads only the app session files that changed, at most about once a second.
    if (((Get-Date) - $script:appScannedAt).TotalMilliseconds -lt 900) { return }
    $script:appScannedAt = Get-Date
    $present = @{}
    foreach ($dir in @(Get-ChildItem -LiteralPath $AppDataRoot -Directory -ErrorAction SilentlyContinue)) {
        $root = Join-Path $dir.FullName 'claude-code-sessions'
        if (-not (Test-Path -LiteralPath $root)) { continue }
        foreach ($file in Get-ChildItem -LiteralPath $root -Recurse -Filter 'local_*.json' -File -ErrorAction SilentlyContinue) {
            $present[$file.FullName] = $true
            $stamp = "$($file.LastWriteTimeUtc.Ticks)/$($file.Length)"
            $record = $appRecords[$file.FullName]
            if ($record -and $record.Stamp -eq $stamp) { continue }
            $text = $null
            try {
                $stream = [System.IO.File]::Open($file.FullName, [System.IO.FileMode]::Open,
                    [System.IO.FileAccess]::Read, [System.IO.FileShare]'ReadWrite, Delete')
                try { $text = (New-Object System.IO.StreamReader($stream)).ReadToEnd() } finally { $stream.Dispose() }
            }
            catch { continue }
            $cli = @([regex]::Matches($text, '"(?:cliSessionId|lastAssistantCliSessionId)"\s*:\s*"([^"]+)"') |
                ForEach-Object { $_.Groups[1].Value })
            $focus = [regex]::Match($text, '"lastFocusedAt"\s*:\s*(\d+)')
            $focusedAt = [datetime]::MinValue
            if ($focus.Success) { $focusedAt = [DateTimeOffset]::FromUnixTimeMilliseconds([long]$focus.Groups[1].Value).LocalDateTime }
            $appRecords[$file.FullName] = @{ Path = $file.FullName; Stamp = $stamp; Cli = $cli; FocusedAt = $focusedAt }
        }
    }
    foreach ($gone in @($appRecords.Keys | Where-Object { -not $present.ContainsKey($_) })) { $appRecords.Remove($gone) }
}

function Test-ReplySeen([string]$SessionId, [datetime]$Since) {
    # A finished reply counts as seen once you focus its session in the desktop app afterwards,
    # or while the app is in front with that session on screen.
    $key = "$SessionId|$($Since.Ticks)"
    if ($seen.ContainsKey($key)) { return $true }
    Update-AppRecords
    $record = @($appRecords.Values | Where-Object { $_.Cli -contains $SessionId } |
        Sort-Object { $_.FocusedAt } -Descending)[0]
    if (-not $record) { return $false }
    $isSeen = $record.FocusedAt -gt $Since
    if (-not $isSeen -and (Test-ClaudeInFront)) {
        $onScreen = @($appRecords.Values | Sort-Object { $_.FocusedAt } -Descending)[0]
        $isSeen = $onScreen -and $onScreen.Path -eq $record.Path
    }
    if ($isSeen) {
        if ($seen.Count -gt 500) { $seen.Clear() }
        $seen[$key] = $true
    }
    return $isSeen
}

function Get-SessionStates {
    $now = Get-Date
    $states = @()
    if (-not (Test-Path -LiteralPath $SessionDir)) { return $states }

    foreach ($file in Get-ChildItem -LiteralPath $SessionDir -Filter '*.json' -File) {
        if (($now - $script:lastPrune).TotalHours -ge 1 -and ($now - $file.LastWriteTime).TotalDays -gt $PruneDays) {
            Remove-Item -LiteralPath $file.FullName -ErrorAction SilentlyContinue
            continue
        }
        $session = $null
        try { $session = Get-Content -LiteralPath $file.FullName -Raw | ConvertFrom-Json } catch { }
        if ($session) { $cache[$file.Name] = $session } else { $session = $cache[$file.Name] }
        if (-not $session) { continue }

        $state = [string]$session.state
        $since = [datetime]::MinValue
        [void][datetime]::TryParse([string]$session.since, [ref]$since)
        $transcript = Get-TranscriptActivity ([string]$session.transcript)

        switch ($state) {
            'question' {
                # A permission prompt is answered once the transcript grows again.
                if ($session.reason -eq 'permission' -and $transcript.Grew -gt $since.AddSeconds(1)) { $state = 'working' }
            }
            'done' {
                if (($now - $since).TotalMinutes -gt $DoneMinutes) { $state = 'idle' }
                elseif (Test-ReplySeen $file.BaseName $since) { $state = 'idle' }
            }
        }
        if ($state -eq 'working') {
            $lastSign = @($since, $transcript.FirstSeen, $transcript.Grew) | Sort-Object | Select-Object -Last 1
            if (($now - $lastSign).TotalMinutes -gt $StaleMinutes) { $state = 'idle' }
        }
        $states += $state
    }
    if (($now - $script:lastPrune).TotalHours -ge 1) { $script:lastPrune = $now }
    foreach ($gone in @($cache.Keys | Where-Object { -not (Test-Path -LiteralPath (Join-Path $SessionDir $_)) })) {
        $cache.Remove($gone)
    }
    $known = @($cache.Values | ForEach-Object { [string]$_.transcript })
    foreach ($gone in @($activity.Keys | Where-Object { $_ -notin $known })) { $activity.Remove($gone) }
    return $states
}

function Get-Light {
    if (-not (Get-Process -Name 'claude' -ErrorAction SilentlyContinue)) {
        return @{ Color = $Off; Label = 'Claude not running' }
    }
    $states = @(Get-SessionStates)
    $question = @($states | Where-Object { $_ -eq 'question' }).Count
    $done = @($states | Where-Object { $_ -eq 'done' }).Count
    $working = @($states | Where-Object { $_ -eq 'working' }).Count

    $parts = @()
    if ($question) { $parts += "$question waiting on you" }
    if ($done) { $parts += "$done new" }
    if ($working) { $parts += "$working working" }
    $label = if ($parts) { $parts -join ', ' } else { 'Nothing running' }

    $color = if ($question) { $Orange } elseif ($done) { $Blue } elseif ($working) { $Green } else { $Off }
    return @{ Color = $color; Label = $label }
}

Export-ModuleMember -Function Get-Light
