# Teams status: shows your Microsoft Teams presence.
#   Available: green    Away, Be right back, idle: yellow    Busy (calls, meetings): red
#   Do not disturb: orange    Offline, Appear offline, Teams closed: off
# Reads the status the new Teams app writes to its own log files.
param($LightRoot)

$ErrorActionPreference = 'Stop'

$Name = 'Teams status'
$Order = 1
$FlashColor = '6040FF'   # purple blink when this program is picked

$TeamsLogDir = Join-Path $env:LOCALAPPDATA 'Packages\MSTeams_8wekyb3d8bbwe\LocalCache\Microsoft\MSTeams\Logs'
$PollSeconds = 2

$Green = '00FF00'; $Yellow = 'FFBE00'; $Red = 'FF0000'; $Orange = 'FF4600'; $Off = '000000'

# Teams availability value -> light color
$StatusColors = @{
    Available       = $Green
    AvailableIdle   = $Yellow
    Away            = $Yellow
    BeRightBack     = $Yellow
    Busy            = $Red
    BusyIdle        = $Red
    DoNotDisturb    = $Orange
    Offline         = $Off
    PresenceUnknown = $Off
}

# Where we are in the current Teams log, and the last status found so far.
$reader = @{ File = $null; Position = 0L; Status = $null }
$lastPoll = [datetime]::MinValue
$result = @{ Color = $Off; Label = 'Starting' }

function Read-NewLogLines {
    # Reads the complete lines added to the current log since last time and keeps the last status in them.
    $stream = [System.IO.File]::Open($reader.File, [System.IO.FileMode]::Open,
        [System.IO.FileAccess]::Read, [System.IO.FileShare]'ReadWrite, Delete')
    try {
        if ($stream.Length -lt $reader.Position) { $reader.Position = 0L }
        $available = $stream.Length - $reader.Position
        if ($available -le 0) { return }

        $count = [int][Math]::Min($available, 32MB)
        $bytes = New-Object byte[] $count
        [void]$stream.Seek($reader.Position, [System.IO.SeekOrigin]::Begin)
        $read = 0
        while ($read -lt $count) {
            $n = $stream.Read($bytes, $read, $count - $read)
            if ($n -le 0) { break }
            $read += $n
        }
        if ($read -le 0) { return }

        # Only take complete lines; a half-written last line is read next time.
        $lastNewline = [Array]::LastIndexOf($bytes, [byte]10, $read - 1)
        if ($lastNewline -lt 0) { return }
        $text = [System.Text.Encoding]::UTF8.GetString($bytes, 0, $lastNewline + 1)
        $reader.Position += $lastNewline + 1

        $found = [regex]::Matches($text, '(?:UserPresenceAction|Global State Event).*?availability: (\w+)')
        if ($found.Count -gt 0) { $reader.Status = $found[$found.Count - 1].Groups[1].Value }
    }
    finally {
        $stream.Dispose()
    }
}

function Update-TeamsStatus {
    # Teams names its logs MSTeams_<date>_<time>.NN.log and starts a new one at about 2 MB.
    $newest = Get-ChildItem -Path $TeamsLogDir -Filter 'MSTeams_*.log' -ErrorAction SilentlyContinue |
        Sort-Object Name -Descending | Select-Object -First 1
    if (-not $newest) { return }
    if ($newest.FullName -ne $reader.File) {
        # Finish the old log first, so a change written just before the switch isn't missed.
        if ($reader.File) {
            try { Read-NewLogLines } catch { }
        }
        $reader.File = $newest.FullName
        $reader.Position = 0L
    }
    Read-NewLogLines
}

function Get-Light {
    if (((Get-Date) - $script:lastPoll).TotalSeconds -lt $PollSeconds) { return $script:result }
    $script:lastPoll = Get-Date

    try { Update-TeamsStatus } catch { }

    if (-not (Get-Process -Name 'ms-teams' -ErrorAction SilentlyContinue)) {
        $script:result = @{ Color = $Off; Label = 'Teams not running' }
    }
    elseif ($reader.Status -and $StatusColors.ContainsKey($reader.Status)) {
        $label = $reader.Status -creplace '(?<=[a-z])(?=[A-Z])', ' '   # DoNotDisturb -> Do Not Disturb
        $script:result = @{ Color = $StatusColors[$reader.Status]; Label = $label }
    }
    # An unrecognized status keeps the last color.
    return $script:result
}

Export-ModuleMember -Function Get-Light
