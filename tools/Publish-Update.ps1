# Publishes the current ATS Status Light as a signed GitHub release. Installed apps pick it up within
# a day (or right away from "Check for updates now" in the tray menu).
#
#   1. Raise VERSION (for example 1.0.0 -> 1.1.0), commit and push to main.
#   2. powershell -NoProfile -File .\tools\Publish-Update.ps1 -Notes "What changed"
#
# It refuses unless the repo is clean, on main and pushed, and VERSION is newer than the latest
# release. It builds ATSStatusLight-PC.zip (tools\AppFiles.ps1), writes update.json with the zip's
# size and SHA-256, signs update.json with the key in your certificate store that matches
# update-key.cer (tools\New-UpdateKey.ps1 made it), checks that signature the way the app will, and
# creates the release v<VERSION> with those three files.
#
# -DryRun <folder> writes the three files to that folder instead, for testing (no checks, no release).
param(
    [string]$Notes,
    [string]$DryRun
)

$ErrorActionPreference = 'Stop'
$root = Split-Path $PSScriptRoot
. (Join-Path $PSScriptRoot 'AppFiles.ps1')
$version = [version]([System.IO.File]::ReadAllText((Join-Path $root 'VERSION')).Trim())
$tag = "v$version"

if (-not $DryRun) {
    Push-Location $root
    try {
        if ((git rev-parse --abbrev-ref HEAD) -ne 'main') { throw 'Switch to main first.' }
        if (git status --porcelain) { throw 'Commit or stash your changes first; a release is built from what is committed.' }
        git fetch --quiet --tags origin
        if ((git rev-parse HEAD) -ne (git rev-parse origin/main)) { throw 'Push main first (or pull, if GitHub has newer commits).' }
        if (git tag --list $tag) { throw "$tag already exists. Raise VERSION." }
        $latest = $null
        try { $latest = (gh release view --json tagName --jq .tagName 2>$null) } catch { }
        if ($latest -and [version]($latest.TrimStart('v')) -ge $version) { throw "VERSION ($version) must be newer than the latest release ($latest)." }
    }
    finally { Pop-Location }
}

$out = if ($DryRun) { $DryRun } else { Join-Path $env:TEMP "ATSStatusLight-release-$PID" }
New-Item -ItemType Directory -Path $out -Force | Out-Null
$zip = Join-Path $out 'ATSStatusLight-PC.zip'
New-AppZip $root $zip

$zipBytes = [System.IO.File]::ReadAllBytes($zip)
$hash = [BitConverter]::ToString([System.Security.Cryptography.SHA256]::Create().ComputeHash($zipBytes)).Replace('-', '')
$manifest = [ordered]@{ version = "$version"; zip = 'ATSStatusLight-PC.zip'; sha256 = $hash; size = $zipBytes.Length } | ConvertTo-Json -Compress
$manifestBytes = (New-Object System.Text.UTF8Encoding $false).GetBytes($manifest)
[System.IO.File]::WriteAllBytes((Join-Path $out 'update.json'), $manifestBytes)

$public = New-Object System.Security.Cryptography.X509Certificates.X509Certificate2(, [System.IO.File]::ReadAllBytes((Join-Path $root 'update-key.cer')))
$cert = Get-ChildItem Cert:\CurrentUser\My | Where-Object { $_.Thumbprint -eq $public.Thumbprint -and $_.HasPrivateKey } | Select-Object -First 1
if (-not $cert) {
    throw "The signing key for update-key.cer ($($public.Thumbprint)) isn't in your certificate store. Restore it from the backup (see tools\New-UpdateKey.ps1)."
}
$sha256 = [System.Security.Cryptography.HashAlgorithmName]::SHA256
$pkcs1 = [System.Security.Cryptography.RSASignaturePadding]::Pkcs1
$signature = [System.Security.Cryptography.X509Certificates.RSACertificateExtensions]::GetRSAPrivateKey($cert).SignData($manifestBytes, $sha256, $pkcs1)
[System.IO.File]::WriteAllText((Join-Path $out 'update.json.sig'), [Convert]::ToBase64String($signature))
if (-not [System.Security.Cryptography.X509Certificates.RSACertificateExtensions]::GetRSAPublicKey($public).VerifyData($manifestBytes, $signature, $sha256, $pkcs1)) {
    throw "The signature doesn't verify against update-key.cer. Nothing was published."
}
Write-Host "Built and signed $version in $out ($($zipBytes.Length) byte zip)"
if ($DryRun) { return }

if (-not $Notes) { $Notes = "ATS Status Light $version" }
Push-Location $root
try {
    gh release create $tag (Join-Path $out 'ATSStatusLight-PC.zip') (Join-Path $out 'update.json') (Join-Path $out 'update.json.sig') `
        --target main --title "ATS Status Light $version" --notes $Notes
    if ($LASTEXITCODE -ne 0) { throw 'gh release create failed.' }
    git fetch --quiet --tags origin
}
finally { Pop-Location }
Remove-Item -LiteralPath $out -Recurse -Force
Write-Host "Published $tag. Installed apps update within a day, or now from Check for updates now."
