# Puts an installable copy of ATS Status Light on the Trinkey's CIRCUITPY drive, so another PC can
# install it by double-clicking "Install ATS Status Light.cmd" on that drive.
# Run it after changing anything in this folder. It also updates code.py on the board when
# board\code.py has changed. (Any write to the drive restarts the board's program; the app
# resends the color within a second or two.)
$ErrorActionPreference = 'Stop'
$root = $PSScriptRoot

$volume = Get-Volume -FileSystemLabel CIRCUITPY -ErrorAction SilentlyContinue | Select-Object -First 1
if (-not $volume) { throw "The Trinkey's CIRCUITPY drive isn't connected." }
$drive = "$($volume.DriveLetter):\"
$installerDir = Join-Path $drive 'ATSStatusLight-installer'

# Stage only what a PC runs: not this PC's saved choices, log or Claude session states, and not the
# tools for setting up boards (Setup-NewTrinkey, this script, board\), which the drive has no room for.
$stage = Join-Path $env:TEMP "ATSStatusLight-stage-$PID"
if (Test-Path -LiteralPath $stage) { Remove-Item -LiteralPath $stage -Recurse -Force }
foreach ($relative in 'ATSStatusLight.ps1', 'claude-hook.ps1', 'LICENSE') {
    Copy-Item -LiteralPath (Join-Path $root $relative) -Destination (New-Item -ItemType Directory -Path $stage -Force)
}
foreach ($folder in 'programs') {
    Copy-Item -LiteralPath (Join-Path $root $folder) -Destination $stage -Recurse
}
$zip = Join-Path $env:TEMP "ATSStatusLight-PC-$PID.zip"
if (Test-Path -LiteralPath $zip) { Remove-Item -LiteralPath $zip -Force }
Compress-Archive -Path (Join-Path $stage '*') -DestinationPath $zip
Remove-Item -LiteralPath $stage -Recurse -Force

$copies = @(
    @{ From = $zip; To = Join-Path $installerDir 'ATSStatusLight-PC.zip' }
    @{ From = Join-Path $root 'installer\Install-ATSStatusLight.ps1'; To = Join-Path $installerDir 'Install-ATSStatusLight.ps1' }
    @{ From = Join-Path $root 'installer\README.txt'; To = Join-Path $installerDir 'README.txt' }
    @{ From = Join-Path $root 'installer\ats-logo.png'; To = Join-Path $installerDir 'ats-logo.png' }
    @{ From = Join-Path $root 'installer\Install ATS Status Light.cmd'; To = Join-Path $drive 'Install ATS Status Light.cmd' }
)
$bootChanged = $false
foreach ($name in 'code.py', 'boot.py') {
    $source = Join-Path $root "board\$name"
    $onDevice = Join-Path $drive $name
    if (-not (Test-Path -LiteralPath $onDevice) -or
        (Get-FileHash -LiteralPath $source).Hash -ne (Get-FileHash -LiteralPath $onDevice).Hash) {
        $copies += @{ From = $source; To = $onDevice }
        if ($name -eq 'boot.py') { $bootChanged = $true }
    }
}

# Make sure it all fits before writing anything (files being replaced free up their space).
$needed = 0L
foreach ($c in $copies) {
    $needed += (Get-Item -LiteralPath $c.From).Length
    if (Test-Path -LiteralPath $c.To) { $needed -= (Get-Item -LiteralPath $c.To -Force).Length }
}
$free = (Get-Volume -DriveLetter $volume.DriveLetter).SizeRemaining
if ($needed -gt $free - 2KB) { throw "Not enough room on CIRCUITPY: need $needed more bytes, $free free." }

New-Item -ItemType Directory -Path $installerDir -Force | Out-Null
foreach ($c in $copies) {
    Copy-Item -LiteralPath $c.From -Destination $c.To -Force
    Write-Host "Copied $($c.To)"
}
Remove-Item -LiteralPath $zip -Force

# Show only the installer in File Explorer: everything else on the drive gets the hidden flag,
# which CircuitPython ignores. Anyone who turns on "Hidden items" in Explorer still sees it all.
$hidden = [System.IO.FileAttributes]::Hidden
foreach ($entry in Get-ChildItem -LiteralPath $drive -Force) {
    try {
        if ($entry.Name -eq 'Install ATS Status Light.cmd') { $entry.Attributes = $entry.Attributes -band (-bnot $hidden) }
        elseif (-not ($entry.Attributes -band $hidden)) { $entry.Attributes = $entry.Attributes -bor $hidden }
    }
    catch { }   # e.g. System Volume Information, which Windows already hides
}
Write-Host ("Done. {0:N0} bytes free on CIRCUITPY. Only Install ATS Status Light.cmd shows in File Explorer." -f (Get-Volume -DriveLetter $volume.DriveLetter).SizeRemaining)
if ($bootChanged) { Write-Host 'boot.py changed: unplug and replug the Trinkey to apply it.' }
