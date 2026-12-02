# Installs ATS Status Light, the PC side of the Neo Trinkey status light, for the current Windows user.
# "Install ATS Status Light.cmd" on the Trinkey's CIRCUITPY drive starts it with a hidden console, and it
# shows an install window. Installing:
#   1. copies the app from ATSStatusLight-PC.zip (next to this script) to %USERPROFILE%\ATS Status Light,
#      keeping that PC's saved program, brightness, log and Claude session states
#   2. adds a Startup-folder shortcut so it starts when you sign in to Windows (a checkbox)
#   3. adds the Claude status hooks to ~/.claude/settings.json, backing it up first (a checkbox that is
#      ticked only when the hooks are already there; it shows only when Claude Code is on the PC)
#   4. turns automatic updates from signed GitHub releases on or off (a checkbox, ticked unless that PC
#      turned them off before)
#   5. starts it
# Running it again updates an existing install. -NoWindow installs from the console without asking.
param(
    [string]$Destination = (Join-Path $env:USERPROFILE 'ATS Status Light'),
    [string]$ClaudeSettings = (Join-Path $env:USERPROFILE '.claude\settings.json'),
    [ValidateSet('ask', 'yes', 'no')][string]$ClaudeHooks = 'ask',
    [ValidateSet('yes', 'no')][string]$AutoUpdate = 'yes',
    [switch]$NoWindow,
    [switch]$NoShortcut,   # for testing
    [switch]$NoStart       # for testing
)

$ErrorActionPreference = 'Stop'
$zip = Join-Path $PSScriptRoot 'ATSStatusLight-PC.zip'
$appScript = Join-Path $Destination 'ATSStatusLight.ps1'
$powershell = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
$hookPattern = '(?:TrinkeyLight|ATS Status Light)[\\/]+claude-hook\.ps1'   # TrinkeyLight was the old name

# Can this PC run ATS Status Light's scripts? Checked without this installer's own process setting.
# Returns the extra powershell.exe argument the app needs, and what to tell the user about it.
function Get-PolicyCheck {
    foreach ($scope in 'MachinePolicy', 'UserPolicy', 'CurrentUser', 'LocalMachine') {
        $policy = Get-ExecutionPolicy -Scope $scope
        if ($policy -ne 'Undefined') { break }
    }
    if ($policy -eq 'Undefined') { $policy = 'Restricted'; $scope = 'Windows default' }
    if ($policy -in 'RemoteSigned', 'Unrestricted', 'Bypass') { return @{ Arg = ''; Note = '' } }
    if ($scope -in 'MachinePolicy', 'UserPolicy') {
        return @{ Blocked = $true; Note = "PowerShell on this PC is set to $policy by Group Policy, which blocks ATS Status Light's scripts. Ask your IT team." }
    }
    @{ Arg = '-ExecutionPolicy RemoteSigned '
       Note = "PowerShell on this PC blocks scripts ($policy, $scope). ATS Status Light will start its own scripts with a RemoteSigned setting for just those processes. This PC's setting stays as it is." }
}

function Install-App([string]$PolicyArg, [bool]$Shortcut, [bool]$Hooks, [bool]$Updates, [scriptblock]$Log) {
    if (-not (Test-Path -LiteralPath $zip)) { throw "Can't find $zip next to the installer." }

    $running = @(Get-CimInstance Win32_Process -Filter "Name='powershell.exe'" |
        Where-Object { $_.CommandLine -and $_.CommandLine.Contains($appScript) })
    foreach ($process in $running) {
        & $Log "Stopping the running ATS Status Light so it can be updated"
        Stop-Process -Id $process.ProcessId -Force
    }
    if ($running) { Start-Sleep -Seconds 1 }

    $stage = Join-Path $env:TEMP "ATSStatusLight-install-$PID"
    if (Test-Path -LiteralPath $stage) { Remove-Item -LiteralPath $stage -Recurse -Force }
    Expand-Archive -LiteralPath $zip -DestinationPath $stage
    New-Item -ItemType Directory -Path $Destination -Force | Out-Null
    Copy-Item -Path (Join-Path $stage '*') -Destination $Destination -Recurse -Force
    Remove-Item -LiteralPath $stage -Recurse -Force
    & $Log "Copied the app to $Destination"

    $appArgs = "-NoProfile $PolicyArg-WindowStyle Hidden -File `"$appScript`""
    if ($Shortcut) {
        $link = Join-Path ([Environment]::GetFolderPath('Startup')) 'ATS Status Light.lnk'
        $shortcutFile = (New-Object -ComObject WScript.Shell).CreateShortcut($link)
        $shortcutFile.TargetPath = $powershell
        $shortcutFile.Arguments = $appArgs
        $shortcutFile.WorkingDirectory = $Destination
        $shortcutFile.WindowStyle = 7
        $shortcutFile.Description = 'ATS Status Light (Teams / Claude status)'
        $shortcutFile.Save()
        & $Log "Added a shortcut so it starts when you sign in"
    }

    if ($Hooks) {
        $hookScript = (Join-Path $Destination 'claude-hook.ps1') -replace '\\', '/'
        $command = "powershell.exe -NoProfile -NonInteractive $PolicyArg-File `"$hookScript`""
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
            & $Log "Backed up your Claude settings to $backup"
        }
        else { New-Item -ItemType Directory -Path (Split-Path $ClaudeSettings) -Force | Out-Null }
        if (-not $settings.PSObject.Properties['hooks']) { $settings | Add-Member -NotePropertyName hooks -NotePropertyValue ([pscustomobject]@{}) }

        foreach ($w in $wanted) {
            $existing = $settings.hooks.PSObject.Properties[$w.Event]
            $groups = @()
            if ($existing) {
                # Drop any earlier ATS Status Light hook for this event; keep everything else as it was.
                foreach ($group in @($existing.Value)) {
                    $kept = @(@($group.hooks) | Where-Object { [string]$_.command -notmatch $hookPattern })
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
        & $Log "Added the Claude status hooks. New Claude Code sessions pick them up."
    }

    # A new install starts on Teams status; an existing one keeps the program its owner picked.
    $selected = Join-Path $Destination 'selected-program.txt'
    if (-not (Test-Path -LiteralPath $selected)) { [System.IO.File]::WriteAllText($selected, 'Teams') }
    [System.IO.File]::WriteAllText((Join-Path $Destination 'auto-update.txt'), $(if ($Updates) { 'on' } else { 'off' }))
    & $Log $(if ($Updates) { 'Automatic updates are on' } else { 'Automatic updates are off' })

    if (-not $NoStart) {
        Start-Process -FilePath $powershell -ArgumentList $appArgs -WindowStyle Hidden
        & $Log "Started ATS Status Light"
    }
}

$hasClaude = Test-Path -LiteralPath (Split-Path $ClaudeSettings)
$hooksThere = (Test-Path -LiteralPath $ClaudeSettings) -and ([System.IO.File]::ReadAllText($ClaudeSettings) -match $hookPattern)
$policyCheck = Get-PolicyCheck

if ($NoWindow) {
    if ($policyCheck.Blocked) { throw $policyCheck.Note }
    if ($policyCheck.Note) { Write-Host $policyCheck.Note }
    Install-App $policyCheck.Arg (-not $NoShortcut) ($ClaudeHooks -eq 'yes') ($AutoUpdate -eq 'yes') { param($m) Write-Host $m }
    Write-Host 'Done.'
    return
}

# --- The install window ---------------------------------------------------------------------
Add-Type -AssemblyName System.Windows.Forms, System.Drawing
Add-Type -Name Dpi -Namespace AtsInstaller -MemberDefinition '[DllImport("user32.dll")] public static extern bool SetProcessDPIAware();'
[void][AtsInstaller.Dpi]::SetProcessDPIAware()
[System.Windows.Forms.Application]::EnableVisualStyles()

function Add-Control($Type, $Parent, [int[]]$Box, [hashtable]$Props = @{}) {
    $control = New-Object "System.Windows.Forms.$Type"
    $control.SetBounds($Box[0], $Box[1], $Box[2], $Box[3])
    foreach ($key in $Props.Keys) { $control.$key = $Props[$key] }
    $Parent.Controls.Add($control)
    $control
}

$update = Test-Path -LiteralPath $appScript
$blue = [System.Drawing.Color]::FromArgb(3, 68, 133)
$form = New-Object System.Windows.Forms.Form
$form.SuspendLayout()
$form.AutoScaleDimensions = New-Object System.Drawing.SizeF(96, 96)
$form.AutoScaleMode = 'Dpi'
$form.Font = New-Object System.Drawing.Font('Segoe UI', 9)
$form.Text = 'ATS Status Light Setup'
$form.FormBorderStyle = 'FixedDialog'
$form.MaximizeBox = $false; $form.MinimizeBox = $false
$form.StartPosition = 'CenterScreen'
$form.ClientSize = New-Object System.Drawing.Size(500, 428)

$header = Add-Control Panel $form @(0, 0, 500, 76) @{ BackColor = [System.Drawing.Color]::White }
$logoFile = Join-Path $PSScriptRoot 'ats-logo.png'
$logo = $null
if (Test-Path -LiteralPath $logoFile) {
    $logo = [System.Drawing.Image]::FromStream((New-Object System.IO.MemoryStream(, [System.IO.File]::ReadAllBytes($logoFile))))
    $picture = Add-Control PictureBox $header @(16, 14, 96, 48)
    $iconBitmap = New-Object System.Drawing.Bitmap 32, 32
    $g = [System.Drawing.Graphics]::FromImage($iconBitmap)
    $g.InterpolationMode = 'HighQualityBicubic'; $g.Clear([System.Drawing.Color]::White); $g.DrawImage($logo, 0, 8, 32, 16); $g.Dispose()
    $form.Icon = [System.Drawing.Icon]::FromHandle($iconBitmap.GetHicon())
}
$left = if ($logo) { 128 } else { 16 }
Add-Control Label $header @($left, 14, 360, 28) @{ Text = 'ATS Status Light'; ForeColor = $blue
    Font = (New-Object System.Drawing.Font('Segoe UI', 14, [System.Drawing.FontStyle]::Bold)) } | Out-Null
Add-Control Label $header @($left, 44, 360, 20) @{ Text = 'Shows your Teams or Claude status on the Trinkey light.' } | Out-Null
Add-Control Label $form @(0, 76, 500, 1) @{ BackColor = [System.Drawing.SystemColors]::ControlDark } | Out-Null

$intro = if ($update) { "ATS Status Light is already installed for $env:USERNAME. This updates it and keeps your saved choices." }
         else { "This installs ATS Status Light for $env:USERNAME only. It doesn't need admin rights." }
Add-Control Label $form @(16, 90, 468, 34) @{ Text = $intro } | Out-Null
Add-Control Label $form @(16, 126, 468, 20) @{ Text = "Install to:  $Destination"; AutoEllipsis = $true } | Out-Null
$startBox = Add-Control CheckBox $form @(16, 152, 468, 22) @{ Text = 'Start ATS Status Light when I sign in to Windows'; Checked = (-not $NoShortcut) }
$updatesWereOff = (Test-Path -LiteralPath (Join-Path $Destination 'auto-update.txt')) -and
    ([System.IO.File]::ReadAllText((Join-Path $Destination 'auto-update.txt')).Trim() -eq 'off')
$updatesBox = Add-Control CheckBox $form @(16, 180, 468, 22) @{ Text = 'Keep it up to date (checks GitHub once a day for signed updates)'
    Checked = ($AutoUpdate -eq 'yes' -and -not $updatesWereOff) }
$y = 208
$hooksBox = $null
if ($hasClaude) {
    $hooksBox = Add-Control CheckBox $form @(16, $y, 468, 22) @{ Text = 'Show my Claude Code status too'
        Checked = ($ClaudeHooks -eq 'yes' -or ($ClaudeHooks -eq 'ask' -and $hooksThere)) }
    Add-Control Label $form @(34, ($y + 22), 450, 34) @{ ForeColor = [System.Drawing.SystemColors]::GrayText
        Text = 'Adds hooks to your Claude Code settings (.claude\settings.json) so the light shows when Claude needs you. Your settings file is backed up first.' } | Out-Null
    $y += 62
}
$noteColor = if ($policyCheck.Blocked) { [System.Drawing.Color]::Firebrick } else { [System.Drawing.Color]::FromArgb(140, 90, 0) }
$note = Add-Control Label $form @(16, $y, 468, 48) @{ Text = $policyCheck.Note; ForeColor = $noteColor }
# Once installing starts, the progress list takes the note's place and the space below it.
$status = Add-Control TextBox $form @(16, $y, 468, (378 - $y)) @{ Multiline = $true; ReadOnly = $true; ScrollBars = 'Vertical'; TabStop = $false; Visible = $false }
$installButton = Add-Control Button $form @(304, 390, 88, 28) @{ Text = $(if ($update) { 'Update' } else { 'Install' }); Enabled = (-not $policyCheck.Blocked) }
$closeButton = Add-Control Button $form @(396, 390, 88, 28) @{ Text = 'Cancel'; DialogResult = 'Cancel' }
$form.AcceptButton = $installButton
$form.CancelButton = $closeButton
$form.ResumeLayout()

$form.add_Load({
    # The window is scaled for this screen by now: shrink the logo to its final size once, smoothly.
    if ($logo) {
        $size = $picture.ClientSize
        $bitmap = New-Object System.Drawing.Bitmap $size.Width, $size.Height
        $g = [System.Drawing.Graphics]::FromImage($bitmap)
        $g.InterpolationMode = 'HighQualityBicubic'; $g.PixelOffsetMode = 'HighQuality'
        $g.Clear([System.Drawing.Color]::White); $g.DrawImage($logo, 0, 0, $size.Width, $size.Height); $g.Dispose()
        $picture.Image = $bitmap
    }
})

$installButton.add_Click({
    $installButton.Enabled = $false; $closeButton.Enabled = $false
    foreach ($c in @($startBox, $updatesBox, $hooksBox)) { if ($c) { $c.Enabled = $false } }
    $note.Visible = $false; $status.Visible = $true
    $log = { param($m) $status.AppendText("$m`r`n"); [System.Windows.Forms.Application]::DoEvents() }
    try {
        Install-App $policyCheck.Arg $startBox.Checked ([bool]($hooksBox -and $hooksBox.Checked)) $updatesBox.Checked $log
        & $log 'Done. Look for the little robot by the clock; right-click it to pick a program.'
        $installButton.Visible = $false
    }
    catch {
        & $log "Stopped: $($_.Exception.Message)"
        [void][System.Windows.Forms.MessageBox]::Show($form, "Installing stopped:`n`n$($_.Exception.Message)", 'ATS Status Light', 'OK', 'Error')
    }
    $closeButton.Text = 'Close'
    $closeButton.Enabled = $true
    $closeButton.Focus()
})

[void]$form.ShowDialog()
