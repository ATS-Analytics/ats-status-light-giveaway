# Creates the key that signs ATS Status Light updates. Run it once, yourself, in a PowerShell window:
#
#   powershell -NoProfile -File .\tools\New-UpdateKey.ps1
#
# It:
#   1. creates a self-signed code-signing certificate, "ATS Status Light update signing" (RSA 3072),
#      in your personal certificate store (Cert:\CurrentUser\My). The private key stays there.
#   2. writes the public half to update-key.cer in the repo. Installed apps trust only updates
#      signed by the matching private key.
#   3. asks for a backup password and saves a password-protected .pfx backup outside the repo
#      (Documents by default). Keep that file and its password somewhere safe, like a password manager.
#
# To restore the key on a new PC:
#   Import-PfxCertificate -FilePath <backup.pfx> -CertStoreLocation Cert:\CurrentUser\My -Exportable `
#       -Password (Read-Host -AsSecureString 'Backup password')
param([string]$BackupFolder = [Environment]::GetFolderPath('MyDocuments'))

$ErrorActionPreference = 'Stop'
$root = Split-Path $PSScriptRoot
$subject = 'CN=ATS Status Light update signing'

$existing = @(Get-ChildItem Cert:\CurrentUser\My | Where-Object { $_.Subject -eq $subject })
if ($existing) {
    throw "A signing key already exists (thumbprint $($existing[0].Thumbprint)). Making another would stop installed apps from trusting new updates."
}
$backupDir = [System.IO.Path]::GetFullPath($BackupFolder).TrimEnd('\')
if (($backupDir + '\').StartsWith($root.TrimEnd('\') + '\', [System.StringComparison]::OrdinalIgnoreCase)) {
    throw 'Pick a backup folder outside the repo, so the private key can never be committed.'
}
if (-not (Test-Path -LiteralPath $backupDir)) { throw "Can't find the backup folder $backupDir." }

$password = Read-Host -AsSecureString 'Backup password (needed to restore the key on another PC)'
$again = Read-Host -AsSecureString 'Type it again'
$plain = { param($s) [System.Runtime.InteropServices.Marshal]::PtrToStringUni([System.Runtime.InteropServices.Marshal]::SecureStringToBSTR($s)) }
if ((& $plain $password) -ne (& $plain $again)) { throw "The passwords didn't match. Nothing was created." }
if ($password.Length -lt 12) { throw 'Use at least 12 characters. Nothing was created.' }

$cert = New-SelfSignedCertificate -Subject $subject -Type CodeSigningCert -KeyAlgorithm RSA -KeyLength 3072 `
    -HashAlgorithm SHA256 -KeyExportPolicy Exportable -CertStoreLocation Cert:\CurrentUser\My -NotAfter (Get-Date).AddYears(30)

$backup = Join-Path $backupDir 'ATS Status Light update signing key.pfx'
Export-PfxCertificate -Cert $cert -FilePath $backup -Password $password | Out-Null
[System.IO.File]::WriteAllBytes((Join-Path $root 'update-key.cer'), $cert.Export('Cert'))

Write-Host "Created the signing key (thumbprint $($cert.Thumbprint))."
Write-Host "Public key:  $(Join-Path $root 'update-key.cer')  (commit this)"
Write-Host "Backup:      $backup"
Write-Host 'Move the backup and its password somewhere safe, like a password manager. Never commit it.'
