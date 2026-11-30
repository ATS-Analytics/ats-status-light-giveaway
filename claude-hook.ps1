# Claude Code hook for ATS Status Light's "Claude status" program.
#
# Claude Code runs this on session events (the "hooks" section of ~/.claude/settings.json)
# and passes the event as JSON on stdin. It records each session's state in
# claude-sessions\<session id>.json, which programs\Claude.ps1 turns into a color:
#   working   a reply is in progress                    green
#   question  Claude is waiting on an answer from you   orange
#   done      a reply just finished                     blue (fades after 10 minutes)
#   idle      nothing going on                          off
#
# It never writes to stdout and always exits 0, so it can't change what Claude Code does.

$ErrorActionPreference = 'Stop'

try {
    # Background hooks can finish out of order; order events by when this process started.
    $eventTicks = [System.Diagnostics.Process]::GetCurrentProcess().StartTime.ToUniversalTime().Ticks

    [Console]::InputEncoding = [System.Text.Encoding]::UTF8
    $hook = [Console]::In.ReadToEnd() | ConvertFrom-Json
    $sessionId = [string]$hook.session_id
    if ($sessionId -notmatch '^[A-Za-z0-9_-]{1,100}$') { exit 0 }

    $dir = Join-Path $PSScriptRoot 'claude-sessions'
    $file = Join-Path $dir "$sessionId.json"
    if (-not (Test-Path -LiteralPath $dir)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }

    $mutex = New-Object System.Threading.Mutex($false, "Local\ATSStatusLight-Claude-$sessionId")
    $locked = $false
    try { $locked = $mutex.WaitOne(5000) } catch [System.Threading.AbandonedMutexException] { $locked = $true }
    try {
        $session = $null
        if (Test-Path -LiteralPath $file) {
            try { $session = Get-Content -LiteralPath $file -Raw | ConvertFrom-Json } catch { }
        }
        if (-not $session) {
            $session = [pscustomobject]@{ state = 'idle'; reason = ''; since = (Get-Date).ToString('o'); eventTicks = '0'; pendingQuestion = $false }
        }
        if ($eventTicks -lt [long]$session.eventTicks) { exit 0 }   # a later event already landed

        $event = [string]$hook.hook_event_name
        $tool = [string]$hook.tool_name
        $newState = $null
        $reason = $session.reason
        $pendingQuestion = [bool]$session.pendingQuestion

        switch ($event) {
            'SessionEnd' {
                Remove-Item -LiteralPath $file -ErrorAction SilentlyContinue
                exit 0
            }
            'SessionStart' {
                # "compact" happens in the middle of a reply, so it doesn't reset anything.
                if ([string]$hook.source -ne 'compact') { $newState = 'idle'; $pendingQuestion = $false }
            }
            'UserPromptSubmit' { $newState = 'working'; $pendingQuestion = $false }
            'PreToolUse' {
                if ($tool -eq 'AskUserQuestion') { $newState = 'question'; $reason = 'ask' }
                elseif ($tool -eq 'mcp__ccd_turn__wrap_up' -and $hook.tool_input.ask) { $pendingQuestion = $true }
            }
            'PostToolUse' {
                if ($tool -eq 'AskUserQuestion' -and $session.state -eq 'question') { $newState = 'working' }
            }
            'Notification' {
                if ([string]$hook.notification_type -in @('permission_prompt', 'elicitation_dialog')) {
                    $newState = 'question'; $reason = 'permission'
                }
            }
            'Stop' {
                if ($pendingQuestion) { $newState = 'question'; $reason = 'reply' } else { $newState = 'done' }
                $pendingQuestion = $false
            }
            'StopFailure' { $newState = 'done'; $pendingQuestion = $false }
        }

        $since = $session.since
        if ($newState -and $newState -ne $session.state) { $since = (Get-Date).ToString('o') }
        if (-not $newState) { $newState = $session.state }
        if ($newState -ne 'question') { $reason = '' }

        $record = [ordered]@{
            state           = $newState
            reason          = $reason
            since           = $since
            eventTicks      = [string]$eventTicks
            lastEvent       = $event
            pendingQuestion = $pendingQuestion
            transcript      = [string]$hook.transcript_path
            cwd             = [string]$hook.cwd
        }
        [System.IO.File]::WriteAllText($file, ($record | ConvertTo-Json -Compress))
    }
    finally {
        if ($locked) { $mutex.ReleaseMutex() }
        $mutex.Dispose()
    }
}
catch { }

exit 0
