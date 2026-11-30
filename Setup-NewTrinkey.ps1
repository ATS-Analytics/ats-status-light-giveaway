# Turns an Adafruit Neo Trinkey into a ready-to-give ATS Status Light. Plug in ONE board, then run:
#   powershell -NoProfile -File Setup-NewTrinkey.ps1
# It:
#   1. checks the board is a Neo Trinkey (any other board is refused)
#   2. installs CircuitPython from firmware\ if the board doesn't have it (new boards ship with a demo)
#   3. turns off touch switching (ats-status-light.txt), so nobody needs to press the plugged-in board
#   4. copies boot.py, code.py and the installer onto it (Copy-ToTrinkey.ps1)
#   5. resets it so boot.py switches off its keyboard and mouse, and checks they're gone
# ATS Status Light on this PC is paused while it runs and started again at the end.
# -Reflash reinstalls CircuitPython even when the board already has it.
# -KeepTouch leaves touch switching on (the gold pads switch programs).
param([switch]$Reflash, [switch]$KeepTouch)

$ErrorActionPreference = 'Stop'
$root = $PSScriptRoot
$NeoTrinkeyPids = @{ '80F0' = 'CircuitPython'; '80EF' = 'Arduino demo'; '00EF' = 'bootloader' }
$FirmwarePage = 'https://circuitpython.org/board/neopixel_trinkey_m0/'

function Write-Step([string]$Text) { Write-Host "-> $Text" }

function Wait-For([int]$Seconds, [scriptblock]$Test) {
    $deadline = (Get-Date).AddSeconds($Seconds)
    while ((Get-Date) -lt $deadline) {
        $result = & $Test
        if ($result) { return $result }
        Start-Sleep -Milliseconds 500
    }
    return $null
}

function Get-Boards {
    @(Get-PnpDevice -PresentOnly -ErrorAction SilentlyContinue |
        Where-Object { $_.InstanceId -match '^USB\\VID_239A&PID_([0-9A-F]{4})\\' })
}

function Get-BoardPort {
    $device = Get-PnpDevice -PresentOnly -Class Ports -ErrorAction SilentlyContinue |
        Where-Object { $_.InstanceId -match 'VID_239A&PID_(80F0|80EF)' } | Select-Object -First 1
    if ($device -and $device.FriendlyName -match '(COM\d+)') { return $Matches[1] }
    return $null
}

function Get-BootDrive {
    # The UF2 bootloader drive; its INFO_UF2.TXT names the board.
    foreach ($v in Get-Volume | Where-Object { $_.DriveLetter -and $_.DriveType -eq 'Removable' }) {
        $info = "$($v.DriveLetter):\INFO_UF2.TXT"
        if (Test-Path -LiteralPath $info) { return @{ Root = "$($v.DriveLetter):\"; Info = (Get-Content -LiteralPath $info -Raw) } }
    }
    return $null
}

function Get-CircuitPyDrive {
    foreach ($v in Get-Volume -FileSystemLabel CIRCUITPY -ErrorAction SilentlyContinue) {
        $bootOut = "$($v.DriveLetter):\boot_out.txt"
        if ((Test-Path -LiteralPath $bootOut) -and (Get-Content -LiteralPath $bootOut -Raw -Force) -match 'neopixel_trinkey_m0') {
            return "$($v.DriveLetter):\"
        }
    }
    return $null
}

function Send-Serial([string]$Port, [int]$Baud, [scriptblock]$Talk) {
    $serial = New-Object System.IO.Ports.SerialPort $Port, $Baud
    $serial.DtrEnable = $true
    $serial.Open()
    try { & $Talk $serial } finally { try { $serial.Close() } catch { } }
}

# --- Which board is plugged in? -----------------------------------------------------------
$boards = Get-Boards
if ($boards.Count -eq 0) { throw 'No Adafruit board found. Plug in one Neo Trinkey and try again.' }
if ($boards.Count -gt 1) { throw 'More than one Adafruit board is plugged in. Leave just the Neo Trinkey to set up.' }
$pidHex = [regex]::Match($boards[0].InstanceId, 'PID_([0-9A-F]{4})').Groups[1].Value
if (-not $NeoTrinkeyPids.ContainsKey($pidHex)) {
    throw "The board plugged in (USB product ID $pidHex) isn't a Neo Trinkey. This script only sets up Neo Trinkeys."
}
Write-Step "Found a Neo Trinkey running $($NeoTrinkeyPids[$pidHex])"

# --- Pause ATS Status Light on this PC (it holds the board's serial port) ----------------------
# It may run from an install folder rather than here, so find it by its script name and remember
# which copy to start again.
$running = @(Get-CimInstance Win32_Process -Filter "Name='powershell.exe'" |
    Where-Object { $_.CommandLine -match 'ATSStatusLight\.ps1' })
$restartScript = $null
foreach ($process in $running) {
    if ($process.CommandLine -match '-File\s+"([^"]+ATSStatusLight\.ps1)"') { $restartScript = $Matches[1] }
    Stop-Process -Id $process.ProcessId -Force
}
if ($running) { Write-Step 'Paused ATS Status Light on this PC'; Start-Sleep -Seconds 1 }

try {
    # --- CircuitPython ------------------------------------------------------------------
    $needsFlash = $Reflash -or $pidHex -ne '80F0' -or -not (Wait-For 5 { Get-CircuitPyDrive })
    if ($needsFlash) {
        $firmware = Get-ChildItem -LiteralPath (Join-Path $root 'firmware') -Filter 'adafruit-circuitpython-neopixel_trinkey_m0-*.uf2' -ErrorAction SilentlyContinue |
            Sort-Object Name -Descending | Select-Object -First 1
        if (-not $firmware) {
            throw "No CircuitPython firmware in $(Join-Path $root 'firmware'). Download the Neo Trinkey .uf2 from $FirmwarePage into that folder."
        }

        $boot = Get-BootDrive
        if (-not $boot) {
            $port = Get-BoardPort
            if ($port) {
                Write-Step "Asking the board to restart into its bootloader ($port)"
                try { Send-Serial $port 1200 { param($s) Start-Sleep -Milliseconds 300; $s.DtrEnable = $false } } catch { }
                $boot = Wait-For 15 { Get-BootDrive }
            }
        }
        if (-not $boot) {
            Write-Host ''
            Write-Host 'Double-tap the small reset button on the Trinkey now (two quick taps).'
            $boot = Wait-For 60 { Get-BootDrive }
        }
        if (-not $boot) { throw "The board's bootloader drive didn't appear." }
        if ($boot.Info -notmatch 'Board-ID:\s*SAMD21E18A-NeoTrinkey') {
            throw "The bootloader drive at $($boot.Root) isn't a Neo Trinkey's. Nothing was changed."
        }

        Write-Step "Installing $($firmware.Name)"
        try { Copy-Item -LiteralPath $firmware.FullName -Destination $boot.Root -Force } catch { }   # the drive vanishes as the board restarts
        if (-not (Wait-For 45 { Get-CircuitPyDrive })) { throw "CircuitPython didn't come up after installing the firmware." }
        Write-Step 'CircuitPython is running'
    }
    else {
        Write-Step 'CircuitPython is already installed'
    }

    # --- Touch switching ------------------------------------------------------------------
    $circuitPy = Wait-For 10 { Get-CircuitPyDrive }
    if (-not $circuitPy) { throw "The board's CIRCUITPY drive isn't showing." }
    $boardSettings = Join-Path $circuitPy 'ats-status-light.txt'
    if (Test-Path -LiteralPath $boardSettings) { Remove-Item -LiteralPath $boardSettings -Force }   # may be hidden
    if ($KeepTouch) {
        Write-Step 'Touch switching stays on (-KeepTouch)'
    }
    else {
        $settingsText = "# ATS Status Light board settings. touch = off: the gold pads don't switch programs.`r`ntouch = off`r`n"
        [System.IO.File]::WriteAllText($boardSettings, $settingsText)
        Write-Step 'Turned off touch switching (ats-status-light.txt)'
    }

    # --- ATS Status Light files ---------------------------------------------------------------
    Write-Step 'Copying the board program and the installer'
    & (Join-Path $root 'Copy-ToTrinkey.ps1') | Out-Null

    # --- Reset so boot.py applies, then check the keyboard and mouse are gone ------------
    $port = Wait-For 15 { Get-BoardPort }
    if (-not $port) { throw "The board's serial port didn't appear." }
    Write-Step 'Resetting the board so boot.py takes effect'
    Send-Serial $port 115200 {
        param($s)
        Start-Sleep -Milliseconds 300
        $s.Write([string][char]3); Start-Sleep -Milliseconds 600
        $s.Write("`r"); Start-Sleep -Milliseconds 800
        $s.Write("import microcontroller; microcontroller.reset()`r`n"); Start-Sleep -Milliseconds 500
    }
    Start-Sleep -Seconds 3
    if (-not (Wait-For 20 { Get-BoardPort })) { throw "The board didn't come back after the reset." }
    Start-Sleep -Seconds 2
    $inputs = @(Get-PnpDevice -PresentOnly -ErrorAction SilentlyContinue |
        Where-Object { $_.InstanceId -match 'VID_239A' -and $_.Class -in 'Keyboard', 'Mouse', 'HIDClass', 'MEDIA' })
    if ($inputs) { throw "The board still shows keyboard/mouse/MIDI interfaces: $(($inputs.FriendlyName | Sort-Object -Unique) -join ', ')" }
    Write-Step 'Checked: the board shows only its serial port and drive (no keyboard, mouse or MIDI)'

    Write-Host ''
    Write-Host 'This Trinkey is ready. Its new owner plugs it in, opens the CIRCUITPY drive and runs Install ATS Status Light.cmd.'
}
finally {
    if ($restartScript) {
        Start-Process -FilePath "$env:SystemRoot\System32\WindowsPowerShell\v1.0\powershell.exe" `
            -ArgumentList '-NoProfile', '-WindowStyle', 'Hidden', '-File', "`"$restartScript`"" -WindowStyle Hidden
        Write-Step 'Started ATS Status Light on this PC again'
    }
    elseif ($running) {
        Write-Step 'Start ATS Status Light again from its Startup shortcut (its location was not found)'
    }
}
