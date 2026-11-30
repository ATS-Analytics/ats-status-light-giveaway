# Installs ATS Status Light, the PC side of the Neo Trinkey status light, for the current Windows user.
# Run it with "Install ATS Status Light.cmd" from the Trinkey's CIRCUITPY drive. It:
#   1. copies the app from ATSStatusLight-PC.zip (next to this script) to %USERPROFILE%\ATS Status Light,
#      keeping that PC's saved program, brightness, log and Claude session states
#   2. adds a Startup-folder shortcut so it starts when you sign in to Windows
#   3. if you agree, adds the Claude status hooks to ~/.claude/settings.json (backing it up first)
#   4. starts it
# Running it again updates an existing install.
param(
    [string]$Destination = (Join-Path $env:USERPROFILE 'ATS Status Light'),
    [string]$ClaudeSettings = (Join-Path $env:USERPROFILE '.claude\settings.json'),
    [ValidateSet('ask', 'yes', 'no')][string]$ClaudeHooks = 'ask',
    [switch]$NoShortcut,   # for testing
    [switch]$NoStart       # for testing
)

$ErrorActionPreference = 'Stop'

function Read-YesNo([string]$Question) {
    while ($true) {
        $answer = (Read-Host "$Question [Y/N]").Trim().ToUpper()
        if ($answer -in 'Y', 'YES') { return $true }
        if ($answer -in 'N', 'NO') { return $false }
    }
}

$zip = Join-Path $PSScriptRoot 'ATSStatusLight-PC.zip'
if (-not (Test-Path -LiteralPath $zip)) { throw "Can't find $zip next to the installer." }
Write-Host "Installing ATS Status Light to $Destination"

# --- Can this PC run ATS Status Light's scripts? ------------------------------------------------
# Checked without this installer's own process setting. Group Policy settings can't be changed here.
$policyArg = ''
$policy = $null; $scope = $null
foreach ($s in 'MachinePolicy', 'UserPolicy', 'CurrentUser', 'LocalMachine') {
    $p = Get-ExecutionPolicy -Scope $s
    if ($p -ne 'Undefined') { $policy = $p; $scope = $s; break }
}
if (-not $policy) { $policy = 'Restricted'; $scope = 'Windows default' }
if ($policy -notin 'RemoteSigned', 'Unrestricted', 'Bypass') {
    if ($scope -in 'MachinePolicy', 'UserPolicy') {
        throw "PowerShell on this PC is set to $policy by Group Policy, which blocks ATS Status Light's scripts. Ask your IT team."
    }
    Write-Host ""
    Write-Host "PowerShell on this PC is set to $policy ($scope), which blocks ATS Status Light's scripts."
    Write-Host "ATS Status Light can start its own scripts with a RemoteSigned setting for just those processes."
    Write-Host "This PC's setting stays as it is."
    if (-not (Read-YesNo 'Use that for ATS Status Light?')) { throw 'Stopped; nothing was installed.' }
    $policyArg = '-ExecutionPolicy RemoteSigned '
}

# --- Copy the app ---------------------------------------------------------------------------
$appScript = Join-Path $Destination 'ATSStatusLight.ps1'
$running = @(Get-CimInstance Win32_Process -Filter "Name='powershell.exe'" |
    Where-Object { $_.CommandLine -and $_.CommandLine.Contains($appScript) })
foreach ($process in $running) {
    Write-Host "Stopping the running ATS Status Light (process $($process.ProcessId)) so it can be updated"
    Stop-Process -Id $process.ProcessId -Force
}
if ($running) { Start-Sleep -Seconds 1 }

$stage = Join-Path $env:TEMP "ATSStatusLight-install-$PID"
if (Test-Path -LiteralPath $stage) { Remove-Item -LiteralPath $stage -Recurse -Force }
Expand-Archive -LiteralPath $zip -DestinationPath $stage
New-Item -ItemType Directory -Path $Destination -Force | Out-Null
Copy-Item -Path (Join-Path $stage '*') -Destination $Destination -Recurse -Force
Remove-Item -LiteralPath $stage -Recurse -Force
Write-Host "Copied the app files"

# --- Start at sign-in -----------------------------------------------------------------------
$powershell = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
$appArgs = "-NoProfile $policyArg-WindowStyle Hidden -File `"$appScript`""
if (-not $NoShortcut) {
    $link = Join-Path ([Environment]::GetFolderPath('Startup')) 'ATS Status Light.lnk'
    $shell = New-Object -ComObject WScript.Shell
    $shortcut = $shell.CreateShortcut($link)
    $shortcut.TargetPath = $powershell
    $shortcut.Arguments = $appArgs
    $shortcut.WorkingDirectory = $Destination
    $shortcut.WindowStyle = 7
    $shortcut.Description = 'ATS Status Light (Teams / Claude status)'
    $shortcut.Save()
    Write-Host "Added the sign-in shortcut: $link"
}

# --- Claude status hooks --------------------------------------------------------------------
$addHooks = $ClaudeHooks -eq 'yes'
if ($ClaudeHooks -eq 'ask' -and -not (Test-Path -LiteralPath (Split-Path $ClaudeSettings))) {
    # No Claude Code on this PC: nothing to ask about. Teams status works on its own.
    $ClaudeHooks = 'no'
}
if ($ClaudeHooks -eq 'ask') {
    Write-Host ""
    Write-Host "The Claude status program needs hooks in your Claude Code settings ($ClaudeSettings)."
    Write-Host "They run ATS Status Light's claude-hook.ps1 when a session starts, gets a message, finishes or asks you"
    Write-Host "something, and apply to every Claude Code session on this PC. Your settings file is backed up first."
    $addHooks = Read-YesNo 'Add them?'
}

if ($addHooks) {
    $hookScript = (Join-Path $Destination 'claude-hook.ps1') -replace '\\', '/'
    $command = "powershell.exe -NoProfile -NonInteractive $policyArg-File `"$hookScript`""
    $wanted = @(
        @{ Event = 'SessionStart'; Async = $true }
        @{ Event = 'SessionEnd'; Async = $true }
        @{ Event = 'UserPromptSubmit'; Async = $true }
        @{ Event = 'Stop'; Async = $true }
        @{ Event = 'StopFailure'; Async = $true }
        @{ Event = 'PreToolUse'; Matcher = 'AskUserQuestion|mcp__ccd_turn__wrap_up'; Async = $false }
        @{ Event = 'PostToolUse'; Matcher = 'AskUserQuestion'; Async = $true }
        @{ Event = 'Notification'; Matcher = 'permission_prompt|elicitation_dialog'; Async = $true }
    )

    $settings = [pscustomobject]@{}
    if (Test-Path -LiteralPath $ClaudeSettings) {
        $text = [System.IO.File]::ReadAllText($ClaudeSettings)
        if ($text.Trim()) { $settings = $text | ConvertFrom-Json }
        $backup = "$ClaudeSettings.before-ats-status-light-$(Get-Date -Format 'yyyyMMdd-HHmmss')"
        Copy-Item -LiteralPath $ClaudeSettings -Destination $backup
        Write-Host "Backed up your Claude settings to $backup"
    }
    else {
        New-Item -ItemType Directory -Path (Split-Path $ClaudeSettings) -Force | Out-Null
    }
    if (-not $settings.PSObject.Properties['hooks']) { $settings | Add-Member -NotePropertyName hooks -NotePropertyValue ([pscustomobject]@{}) }

    # Also matches hooks from this app's earlier name, TrinkeyLight, so an upgrade replaces them.
    $isOurs = { param($hook) [string]$hook.command -match '(?:TrinkeyLight|ATS Status Light)[\\/]claude-hook\.ps1' }
    foreach ($w in $wanted) {
        $existing = $settings.hooks.PSObject.Properties[$w.Event]
        $groups = @()
        if ($existing) {
            # Drop any earlier ATS Status Light hook for this event; keep everything else as it was.
            foreach ($group in @($existing.Value)) {
                $kept = @(@($group.hooks) | Where-Object { -not (& $isOurs $_) })
                if ($kept.Count -gt 0) { $group.hooks = $kept; $groups += $group }
            }
        }
        $hook = [ordered]@{ type = 'command'; command = $command }
        if ($w.Async) { $hook.async = $true; $hook.timeout = 30 } else { $hook.timeout = 10 }
        $group = [ordered]@{}
        if ($w.Matcher) { $group.matcher = $w.Matcher }
        $group.hooks = @([pscustomobject]$hook)
        $groups += [pscustomobject]$group
        if ($existing) { $existing.Value = $groups }
        else { $settings.hooks | Add-Member -NotePropertyName $w.Event -NotePropertyValue $groups }
    }

    $json = $settings | ConvertTo-Json -Depth 32
    [void]($json | ConvertFrom-Json)   # make sure what we write parses
    [System.IO.File]::WriteAllText($ClaudeSettings, $json, (New-Object System.Text.UTF8Encoding $false))
    Write-Host "Added the Claude status hooks. New Claude Code sessions pick them up; running ones usually do too."
}
elseif (Test-Path -LiteralPath (Split-Path $ClaudeSettings)) {
    Write-Host "Skipped the Claude status hooks. The other programs work without them."
}

# A new install starts on Teams status; an existing one keeps the program its owner picked.
$selected = Join-Path $Destination 'selected-program.txt'
if (-not (Test-Path -LiteralPath $selected)) {
    [System.IO.File]::WriteAllText($selected, 'Teams')
}

# --- Start it -------------------------------------------------------------------------------
if (-not $NoStart) {
    Start-Process -FilePath $powershell -ArgumentList $appArgs -WindowStyle Hidden
    Write-Host ""
    Write-Host "ATS Status Light is running. Look for the little robot by the clock; right-click it to pick a program."
}
Write-Host "Done."
