# The files a PC runs, and how they're zipped. Copy-ToTrinkey.ps1 and tools\Publish-Update.ps1 both
# dot-source this, so the Trinkey's installer and the GitHub releases always carry the same set.
# Not this PC's saved choices, log or Claude session states, and not the tools for setting up boards
# or publishing, which stay in the repo.

$AppFileNames = 'ATSStatusLight.ps1', 'Updater.ps1', 'claude-hook.ps1', 'VERSION', 'update-key.cer', 'LICENSE'
$AppFolders = 'programs'

# Every file under $Folder as a relative path (programs\Teams.ps1). Built by walking the folders, since
# FullName can come back in a different form (C:\Users\CHRIS~1 vs C:\Users\chris.spurlock) than $Folder.
function Get-RelativeFiles([string]$Folder, [string]$Prefix = '') {
    foreach ($item in Get-ChildItem -LiteralPath $Folder -Force) {
        if ($item.PSIsContainer) { Get-RelativeFiles $item.FullName "$Prefix$($item.Name)\" }
        else { "$Prefix$($item.Name)" }
    }
}

# Zips the app from $Root into $ZipPath, with files.txt listing every file in it. The updater uses
# files.txt to remove files a newer version no longer has, without touching anything else.
function New-AppZip([string]$Root, [string]$ZipPath) {
    $stage = Join-Path $env:TEMP "ATSStatusLight-stage-$PID"
    if (Test-Path -LiteralPath $stage) { Remove-Item -LiteralPath $stage -Recurse -Force }
    New-Item -ItemType Directory -Path $stage | Out-Null
    foreach ($name in $AppFileNames) {
        $source = Join-Path $Root $name
        if (-not (Test-Path -LiteralPath $source)) { throw "Missing $source. (update-key.cer comes from tools\New-UpdateKey.ps1.)" }
        Copy-Item -LiteralPath $source -Destination $stage
    }
    foreach ($folder in $AppFolders) { Copy-Item -LiteralPath (Join-Path $Root $folder) -Destination $stage -Recurse }
    $files = @(Get-RelativeFiles $stage | Sort-Object)
    [System.IO.File]::WriteAllLines((Join-Path $stage 'files.txt'), [string[]]($files + 'files.txt'))
    if (Test-Path -LiteralPath $ZipPath) { Remove-Item -LiteralPath $ZipPath -Force }
    Compress-Archive -Path (Join-Path $stage '*') -DestinationPath $ZipPath
    Remove-Item -LiteralPath $stage -Recurse -Force
}
