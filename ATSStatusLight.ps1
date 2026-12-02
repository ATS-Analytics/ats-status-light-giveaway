# ATS Status Light: drives an Adafruit Neo Trinkey from "programs" you choose between.
#
# - Each file in programs\ is one program (Teams status, Claude status, Off, ...).
#   The tray icon by the clock lists them (right-click it). Touching a gold pad on the
#   Trinkey switches to the next one, and the board blinks that program's color.
# - The choice is remembered in selected-program.txt.
# - Brightness is picked from the tray menu too, and remembered in brightness.txt.
#   Colors are scaled here before they're sent, so the board shows exactly what it gets.
# - The board side is code.py on the CIRCUITPY drive; board\code.py is a copy.
#
# Start hidden:  powershell -NoProfile -WindowStyle Hidden -File ATSStatusLight.ps1
# Activity log:  ATSStatusLight.log
#
# A program file sets $Name, $Order (menu position) and $FlashColor, and defines
# Get-Light, which returns @{ Color = 'rrggbb'; Label = 'what the color means' }.

$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.Windows.Forms, System.Drawing

$Root = $PSScriptRoot
$BoardDeviceId = 'VID_239A&PID_80F0'   # Adafruit Neo Trinkey running CircuitPython
$TickMs = 250
$ProgramPollMs = 1000
$ResendSeconds = 30                     # the board turns itself off after 90 s of silence
$PortRetrySeconds = 10
$ActivityLog = Join-Path $Root 'ATSStatusLight.log'
$SelectedFile = Join-Path $Root 'selected-program.txt'
$BrightnessFile = Join-Path $Root 'brightness.txt'
$BrightnessLevels = 2, 5, 10, 15, 25, 50, 100   # percent, offered in the tray menu
$DefaultBrightness = 15

# Only one copy may run, since only one program can hold the serial port. A copy that was stopped
# (say, a new version that didn't start in time) leaves the mutex abandoned; that still counts as ours.
$mutex = New-Object System.Threading.Mutex($false, 'Local\ATSStatusLight')
try { $haveMutex = $mutex.WaitOne(0) } catch [System.Threading.AbandonedMutexException] { $haveMutex = $true }
if (-not $haveMutex) { exit }

function Write-Activity([string]$Message) {
    # Best effort: a locked or missing log file must never stop the light.
    try {
        $line = '{0:yyyy-MM-dd HH:mm:ss}  {1}' -f (Get-Date), $Message
        Add-Content -Path $ActivityLog -Value $line -Encoding UTF8
    }
    catch { }
}

# The log carries over restarts (so an update's lines survive it) until it passes 200 KB.
try { if ((Get-Item -LiteralPath $ActivityLog -ErrorAction Stop).Length -gt 200KB) { Remove-Item -LiteralPath $ActivityLog } } catch { }
Write-Activity 'ATS Status Light started'

# --- Programs -------------------------------------------------------------------------

$programs = @(@(
    foreach ($file in Get-ChildItem -LiteralPath (Join-Path $Root 'programs') -Filter '*.ps1' -File) {
        try {
            $code = [scriptblock]::Create([System.IO.File]::ReadAllText($file.FullName))
            $module = New-Module -Name "ATSStatusLight.$($file.BaseName)" -ScriptBlock $code -ArgumentList $Root
            [pscustomobject]@{
                Id         = $file.BaseName
                Name       = & $module { $Name }
                Order      = & $module { $Order }
                FlashColor = & $module { $FlashColor }
                Module     = $module
            }
        }
        catch { Write-Activity "Could not load program $($file.Name): $($_.Exception.Message)" }
    }
) | Sort-Object Order, Name)

if (-not $programs) { Write-Activity 'No programs found; exiting'; exit }

# --- State ----------------------------------------------------------------------------

$app = @{
    Port          = $null
    PortName      = $null
    NextPortCheck = [datetime]::MinValue
    SerialBuffer  = ''
    Program       = $null
    Color         = '000000'
    Label         = 'Starting'
    Brightness    = $DefaultBrightness
    SentColor     = $null
    LastSend      = [datetime]::MinValue
    NextPoll      = [datetime]::MinValue
    LastTouch     = [datetime]::MinValue
    LastRestart   = [datetime]::MinValue
    Icons         = @{}
    ShownIcon     = $null
    ShownText     = $null
    Started       = $false
}

# Self-updates from signed GitHub releases. If the updater can't load, the light still works.
$updater = $false
try { . (Join-Path $Root 'Updater.ps1'); $updater = $true; Write-Activity "Version $($update.Version)" }
catch { Write-Activity "Could not load the updater: $($_.Exception.Message)" }

# --- Board ----------------------------------------------------------------------------

function Find-BoardPort {
    $device = Get-PnpDevice -PresentOnly -Class Ports -ErrorAction SilentlyContinue |
        Where-Object { $_.InstanceId -like "*$BoardDeviceId*" } |
        Select-Object -First 1
    if ($device -and $device.FriendlyName -match '(COM\d+)') { return $Matches[1] }
    return $null
}

function Close-Board([string]$Why) {
    if ($app.Port) {
        Write-Activity "Lost the board: $Why"
        try { $app.Port.Dispose() } catch { }
    }
    $app.Port = $null
    $app.PortName = $null
}

function Connect-Board {
    if ($app.Port -or (Get-Date) -lt $app.NextPortCheck) { return }
    $app.NextPortCheck = (Get-Date).AddSeconds($PortRetrySeconds)
    $name = Find-BoardPort
    if (-not $name) { return }
    $port = $null
    try {
        $port = New-Object System.IO.Ports.SerialPort $name, 115200
        $port.DtrEnable = $true
        $port.WriteTimeout = 1000
        $port.Open()
        $app.Port = $port
        $app.PortName = $name
        $app.SentColor = $null
        $app.SerialBuffer = ''
        Write-Activity "Connected to the board on $name"
        # Start from a known state: if the board's program had stopped, this gets it running again.
        Restart-BoardProgram
    }
    catch {
        Write-Activity "Could not open ${name}: $($_.Exception.Message)"
        if ($port) { $port.Dispose() }
    }
}

function Get-ScaledColor([string]$Hex) {
    # Applies the brightness setting to a full-strength color.
    $scale = $app.Brightness / 100
    $channels = @(foreach ($i in 0, 2, 4) { [Convert]::ToInt32($Hex.Substring($i, 2), 16) })
    $scaled = @(foreach ($c in $channels) { [int][Math]::Round($c * $scale) })
    # Keep a lit color from rounding all the way to off at the lowest settings.
    $brightest = 0
    for ($i = 1; $i -lt 3; $i++) { if ($channels[$i] -gt $channels[$brightest]) { $brightest = $i } }
    if ($channels[$brightest] -gt 0 -and $scaled[$brightest] -eq 0) { $scaled[$brightest] = 1 }
    return '{0:X2}{1:X2}{2:X2}' -f $scaled[0], $scaled[1], $scaled[2]
}

function Send-Board([string]$Line) {
    if (-not $app.Port) { return $false }
    try { $app.Port.Write("$Line`n"); return $true }
    catch { Close-Board $_.Exception.Message; return $false }
}

function Restart-BoardProgram {
    # Ctrl-C clears anything typed at the board's >>> prompt (or stops its program), then
    # Ctrl-D restarts code.py, which answers READY so the color gets sent again.
    if (-not $app.Port) { return }
    $app.LastRestart = Get-Date
    try {
        $app.Port.Write([string][char]3)
        Start-Sleep -Milliseconds 150
        $app.Port.Write([string][char]4)
    }
    catch { Close-Board $_.Exception.Message }
}

function Read-Board {
    if (-not $app.Port) { return }
    try {
        if ($app.Port.BytesToRead -le 0) { return }
        $app.SerialBuffer += $app.Port.ReadExisting()
    }
    catch { Close-Board $_.Exception.Message; return }

    # The board's program has stopped if it reports that, shows its >>> prompt, or echoes our
    # own commands back (only its prompt does that). It ignores colors until it's restarted.
    if ($app.SerialBuffer -match 'Code done running|Press any key to enter the REPL|>>> ?$|(SET|FLASH) [0-9A-Fa-f]{6}') {
        $app.SerialBuffer = ''
        if (((Get-Date) - $app.LastRestart).TotalSeconds -gt 15) {
            Write-Activity 'Board program had stopped; restarting it'
            Restart-BoardProgram
        }
        return
    }

    $lines = @($app.SerialBuffer -split "`n")
    $app.SerialBuffer = $lines[-1]
    if ($app.SerialBuffer.Length -gt 256) { $app.SerialBuffer = '' }
    if ($lines.Count -lt 2) { return }   # no complete line yet
    foreach ($line in $lines[0..($lines.Count - 2)]) {
        if ($line -match '(^|[^A-Z])READY\s*$') {
            Write-Activity 'Board program restarted; sending the color again'
            $app.SentColor = $null
            continue
        }
        if ($line -match '(^|[^A-Z])TOUCH\s*$' -and ((Get-Date) - $app.LastTouch).TotalMilliseconds -gt 600) {
            $app.LastTouch = Get-Date
            $index = [array]::IndexOf(@($programs.Id), $app.Program.Id)
            Select-Program $programs[($index + 1) % $programs.Count].Id -Announce
        }
    }
}

# --- Tray icon ------------------------------------------------------------------------

# The tray icon is a silly robot whose face is the light's color (gray when the light is off).

$RobotPixels = @(
    # 16 x 16 art for small tray icons: o outline, b body color, w white, p pupil
    '........oo......'
    '.......obbo.....'
    '........oo......'
    '........b.......'
    '..oooooooooooo..'
    '.obbbbbbbbbbbbo.'
    '.obbbbbbbwwwwbo.'
    '.obwwwbbbwwwwbo.'
    'bobwpwbbbwwppbob'
    'bobwwwbbbwwppbob'
    'bobbbbbbbbbbbbob'
    '.obbbbbbbbbbbbo.'
    '.obbwwowwowwbbo.'
    '.obbwwowwowwbbo.'
    '.obbbbbbbbbbbbo.'
    '..oooooooooooo..'
)

function Get-RobotBodyColor([string]$Hex) {
    if ($Hex -eq '000000') { return [System.Drawing.Color]::FromArgb(255, 150, 155, 162) }
    return [System.Drawing.Color]::FromArgb(255, [Convert]::ToInt32($Hex.Substring(0, 2), 16),
        [Convert]::ToInt32($Hex.Substring(2, 2), 16), [Convert]::ToInt32($Hex.Substring(4, 2), 16))
}

function New-RobotPixelBitmap([string]$Hex, [int]$Size) {
    # The 16 x 16 pixel art, centered in a $Size x $Size bitmap.
    $ink = [System.Drawing.Color]::FromArgb(255, 35, 35, 45)
    $palette = @{ [char]'o' = $ink; [char]'p' = $ink; [char]'w' = [System.Drawing.Color]::White; [char]'b' = Get-RobotBodyColor $Hex }
    $bitmap = New-Object System.Drawing.Bitmap $Size, $Size
    $offset = [int][Math]::Floor(($Size - 16) / 2)
    for ($y = 0; $y -lt 16; $y++) {
        for ($x = 0; $x -lt 16; $x++) {
            $c = $RobotPixels[$y][$x]
            if ($palette.ContainsKey($c)) { $bitmap.SetPixel($x + $offset, $y + $offset, $palette[$c]) }
        }
    }
    return $bitmap
}

function New-RoundedRectPath([float]$X, [float]$Y, [float]$W, [float]$H, [float]$R) {
    $path = New-Object System.Drawing.Drawing2D.GraphicsPath
    $d = $R * 2
    $path.AddArc($X, $Y, $d, $d, 180, 90)
    $path.AddArc($X + $W - $d, $Y, $d, $d, 270, 90)
    $path.AddArc($X + $W - $d, $Y + $H - $d, $d, $d, 0, 90)
    $path.AddArc($X, $Y + $H - $d, $d, $d, 90, 90)
    $path.CloseFigure()
    return $path
}

function New-RobotBitmap([string]$Hex, [int]$Size) {
    # The same robot drawn smoothly on a 32 x 32 grid, for larger tray icons.
    $bitmap = New-Object System.Drawing.Bitmap $Size, $Size
    $g = [System.Drawing.Graphics]::FromImage($bitmap)
    $g.SmoothingMode = [System.Drawing.Drawing2D.SmoothingMode]::AntiAlias
    $g.PixelOffsetMode = [System.Drawing.Drawing2D.PixelOffsetMode]::HighQuality
    $g.Clear([System.Drawing.Color]::Transparent)
    $g.ScaleTransform($Size / 32, $Size / 32)
    $ink = [System.Drawing.Color]::FromArgb(255, 35, 35, 45)
    $fill = New-Object System.Drawing.SolidBrush (Get-RobotBodyColor $Hex)
    $inkBrush = New-Object System.Drawing.SolidBrush $ink
    $outline = New-Object System.Drawing.Pen $ink, 2.2
    $outline.LineJoin = [System.Drawing.Drawing2D.LineJoin]::Round
    $thin = New-Object System.Drawing.Pen $ink, 1.4
    $head = New-RoundedRectPath 4.5 8.5 23 21.5 6

    $g.DrawLine($outline, 16, 9, 17.5, 4.5)                     # antenna
    $g.FillEllipse($fill, 15, 0.8, 6, 6); $g.DrawEllipse($outline, 15, 0.8, 6, 6)
    foreach ($x in 1.2, 26.8) { $g.FillRectangle($fill, $x, 14, 4, 8); $g.DrawRectangle($outline, $x, 14, 4, 8) }   # ears
    $g.FillPath($fill, $head); $g.DrawPath($outline, $head)
    $g.FillEllipse([System.Drawing.Brushes]::White, 7.5, 12.5, 8, 8); $g.DrawEllipse($thin, 7.5, 12.5, 8, 8)   # eyes
    $g.FillEllipse([System.Drawing.Brushes]::White, 17, 11.5, 9.5, 9.5); $g.DrawEllipse($thin, 17, 11.5, 9.5, 9.5)
    $g.FillEllipse($inkBrush, 11, 15.5, 4, 4); $g.FillEllipse($inkBrush, 19, 13, 4.4, 4.4)
    $g.FillRectangle([System.Drawing.Brushes]::White, 10, 22.5, 12, 4.5); $g.DrawRectangle($thin, 10, 22.5, 12, 4.5)   # grin
    $g.DrawLine($thin, 14, 22.5, 14, 27); $g.DrawLine($thin, 18, 22.5, 18, 27)

    foreach ($o in $fill, $inkBrush, $outline, $thin, $head, $g) { $o.Dispose() }
    return $bitmap
}

function Get-ColorIcon([string]$Hex) {
    if ($app.Icons.ContainsKey($Hex)) { return $app.Icons[$Hex] }
    $size = [System.Windows.Forms.SystemInformation]::SmallIconSize.Width
    if ($size -lt 24) { $bitmap = New-RobotPixelBitmap $Hex $size } else { $bitmap = New-RobotBitmap $Hex $size }
    $icon = [System.Drawing.Icon]::FromHandle($bitmap.GetHicon())
    $bitmap.Dispose()
    $app.Icons[$Hex] = $icon
    return $icon
}

function Update-Tray {
    $text = "$($app.Program.Name): $($app.Label)"
    if (-not $app.Port) { $text += ' (board not connected)' }
    if ($text.Length -gt 63) { $text = $text.Substring(0, 60) + '...' }
    if ($text -ne $app.ShownText) { $notify.Text = $text; $app.ShownText = $text }
    if ($app.Color -ne $app.ShownIcon) { $notify.Icon = Get-ColorIcon $app.Color; $app.ShownIcon = $app.Color }
}

$notify = New-Object System.Windows.Forms.NotifyIcon
$menu = New-Object System.Windows.Forms.ContextMenuStrip
$title = New-Object System.Windows.Forms.ToolStripMenuItem $(if ($updater) { "ATS Status Light $($update.Version)" } else { 'ATS Status Light' })
$title.Enabled = $false
[void]$menu.Items.Add($title)
[void]$menu.Items.Add((New-Object System.Windows.Forms.ToolStripSeparator))

$programItems = @(
    foreach ($program in $programs) {
        $item = New-Object System.Windows.Forms.ToolStripMenuItem $program.Name
        $item.Tag = $program.Id
        $item.Add_Click({
            param($sender, $e)
            try { Select-Program $sender.Tag -Announce } catch { Write-Activity "Menu error: $($_.Exception.Message)" }
        })
        [void]$menu.Items.Add($item)
        $item
    }
)

[void]$menu.Items.Add((New-Object System.Windows.Forms.ToolStripSeparator))
$brightnessMenu = New-Object System.Windows.Forms.ToolStripMenuItem 'Brightness'
$brightnessItems = @(
    foreach ($level in $BrightnessLevels) {
        $item = New-Object System.Windows.Forms.ToolStripMenuItem "$level%"
        $item.Tag = $level
        $item.Add_Click({
            param($sender, $e)
            try { Set-Brightness ([int]$sender.Tag) } catch { Write-Activity "Menu error: $($_.Exception.Message)" }
        })
        [void]$brightnessMenu.DropDownItems.Add($item)
        $item
    }
)
[void]$menu.Items.Add($brightnessMenu)
if ($updater) {
    $checkItem = New-Object System.Windows.Forms.ToolStripMenuItem 'Check for updates now'
    $checkItem.Add_Click({ try { Start-UpdateCheck -Manual } catch { Write-Activity "Menu error: $($_.Exception.Message)" } })
    [void]$menu.Items.Add($checkItem)
    $autoItem = New-Object System.Windows.Forms.ToolStripMenuItem 'Install updates automatically'
    $autoItem.CheckOnClick = $true
    $autoItem.Checked = $update.Enabled
    $autoItem.Add_Click({ try { Set-AutoUpdate $autoItem.Checked } catch { Write-Activity "Menu error: $($_.Exception.Message)" } })
    [void]$menu.Items.Add($autoItem)
}
$openItem = New-Object System.Windows.Forms.ToolStripMenuItem 'Open folder'
$openItem.Add_Click({ try { Start-Process explorer.exe "`"$Root`"" } catch { } })   # quoted: the folder name has spaces
[void]$menu.Items.Add($openItem)
$exitItem = New-Object System.Windows.Forms.ToolStripMenuItem 'Exit'
$exitItem.Add_Click({
    try {
        $timer.Stop()
        [void](Send-Board 'SET 000000')
        Close-Board 'exiting'
        Write-Activity 'Exited from the tray menu'
    }
    catch { }
    $notify.Visible = $false
    [System.Windows.Forms.Application]::Exit()
})
[void]$menu.Items.Add($exitItem)
$notify.ContextMenuStrip = $menu

# --- Main loop ------------------------------------------------------------------------

function Select-Program([string]$Id, [switch]$Announce) {
    $program = $programs | Where-Object { $_.Id -eq $Id } | Select-Object -First 1
    if (-not $program) { $program = $programs[0] }
    $app.Program = $program
    foreach ($item in $programItems) { $item.Checked = ($item.Tag -eq $program.Id) }
    try { Set-Content -Path $SelectedFile -Value $program.Id -Encoding UTF8 } catch { }
    Write-Activity "Program: $($program.Name)"
    if ($Announce) { [void](Send-Board "FLASH $(Get-ScaledColor $program.FlashColor)") }
    $app.NextPoll = [datetime]::MinValue   # the next tick polls the new program right away
    $app.SentColor = $null
    $app.Label = 'Starting'
}

function Set-Brightness([int]$Percent) {
    if ($Percent -lt 1 -or $Percent -gt 100) { $Percent = $DefaultBrightness }
    $app.Brightness = $Percent
    foreach ($item in $brightnessItems) { $item.Checked = ([int]$item.Tag -eq $Percent) }
    try { Set-Content -Path $BrightnessFile -Value $Percent -Encoding UTF8 } catch { }
    Write-Activity "Brightness: $Percent%"
    # The next tick sends the color at the new brightness.
}

function Invoke-Tick {
    Connect-Board
    Read-Board

    $now = Get-Date
    if ($now -ge $app.NextPoll) {
        $app.NextPoll = $now.AddMilliseconds($ProgramPollMs)
        try {
            $result = & $app.Program.Module { Get-Light }
            if ($result -and [string]$result.Color -match '^[0-9A-Fa-f]{6}$') {
                $newColor = ([string]$result.Color).ToUpper()
                $newLabel = [string]$result.Label
                if ($newColor -ne $app.Color -or $newLabel -ne $app.Label) {
                    Write-Activity "$($app.Program.Name): $newLabel ($newColor)"
                }
                $app.Color = $newColor
                $app.Label = $newLabel
            }
        }
        catch { Write-Activity "$($app.Program.Name) failed: $($_.Exception.Message)" }
    }

    $scaled = Get-ScaledColor $app.Color
    if ($app.Port -and ($scaled -ne $app.SentColor -or ($now - $app.LastSend).TotalSeconds -ge $ResendSeconds)) {
        if (Send-Board "SET $scaled") {
            $app.SentColor = $scaled
            $app.LastSend = $now
        }
    }
    Update-Tray
}

$saved = $null
try { $saved = (Get-Content -LiteralPath $SelectedFile -ErrorAction Stop | Select-Object -First 1).Trim() } catch { }
$savedBrightness = $DefaultBrightness
try { $savedBrightness = [int](Get-Content -LiteralPath $BrightnessFile -ErrorAction Stop | Select-Object -First 1).Trim() } catch { }
try { Set-Brightness $savedBrightness } catch { Write-Activity "Startup error: $($_.Exception.Message)" }

$timer = New-Object System.Windows.Forms.Timer
$timer.Interval = $TickMs
$timer.Add_Tick({
    try {
        Invoke-Tick
        if (-not $app.Started) { $app.Started = $true; if ($updater) { Confirm-AppStarted } }
    }
    catch { Write-Activity "Unexpected error: $($_.Exception.Message)" }
    if ($updater) { try { Invoke-UpdateTick } catch { Write-Activity "Updater error: $($_.Exception.Message)" } }
})

$notify.Visible = $true
try { Select-Program $saved } catch { Write-Activity "Startup error: $($_.Exception.Message)" }
$timer.Start()
[System.Windows.Forms.Application]::Run()

$notify.Dispose()
