# Keeps ATS Status Light up to date from the GitHub releases of ATS-Analytics/ats-status-light-giveaway.
# ATSStatusLight.ps1 dot-sources this after it defines $Root, $app and Write-Activity.
#
# - About 2 minutes after it starts, and then once a day, it downloads update.json and update.json.sig
#   from the latest release. It goes no further unless the signature verifies with update-key.cer,
#   whose private key only the publisher holds (tools\New-UpdateKey.ps1, tools\Publish-Update.ps1).
# - If update.json names a newer version, it downloads the zip, checks its size and SHA-256 against
#   update.json, unpacks it, swaps the files in (keeping a copy in previous-version\) and restarts.
# - If the new version doesn't start within 30 seconds, it puts the old files back, restarts the
#   old version and skips that version from then on.
# - All of the downloading and checking runs in the background, so the tray never freezes.
#
# Files it keeps next to the app: auto-update.txt (on/off), last-update-check.txt,
# skipped-versions.txt, update-pending.txt / update-ok.txt (during a restart), previous-version\.
# update-source.txt, if present, replaces the GitHub address with a folder or URL for testing; a valid
# signature is still required.

$UpdateUrl = 'https://github.com/ATS-Analytics/ats-status-light-giveaway/releases/latest/download'
$UpdateCheckHours = 24
$UpdateStartWaitSeconds = 30

$AutoUpdateFile = Join-Path $Root 'auto-update.txt'
$LastCheckFile = Join-Path $Root 'last-update-check.txt'
$SkippedFile = Join-Path $Root 'skipped-versions.txt'
$PendingFile = Join-Path $Root 'update-pending.txt'
$UpdateOkFile = Join-Path $Root 'update-ok.txt'
$PreviousDir = Join-Path $Root 'previous-version'

function Get-AppVersion {
    try { return [version]([System.IO.File]::ReadAllText((Join-Path $Root 'VERSION')).Trim()) } catch { return [version]'0.0.0' }
}

function Read-Lines([string]$Path) {
    if (-not (Test-Path -LiteralPath $Path)) { return @() }
    return @([System.IO.File]::ReadAllLines($Path) | ForEach-Object { $_.Trim() } | Where-Object { $_ })
}

$update = @{
    Version   = Get-AppVersion
    Enabled   = ((Read-Lines $AutoUpdateFile) -notcontains 'off')
    # The first check waits for the network after sign-in; a test source is checked almost right away.
    NextCheck = (Get-Date).AddSeconds($(if (Test-Path -LiteralPath (Join-Path $Root 'update-source.txt')) { 10 } else { 120 }))
    Job       = $null
}

# Runs in a background runspace: download, verify, unpack. Returns a hashtable with Result =
# Ready (and Stage), UpToDate, Skipped or Error (and Message).
$UpdateCheckScript = {
    param([string]$Source, [string]$Root, [string]$Current, [string[]]$Skipped)
    $ErrorActionPreference = 'Stop'
    try {
        [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
        $web = New-Object System.Net.WebClient
        $web.Headers['User-Agent'] = "ATSStatusLight/$Current"
        $web.Proxy = [System.Net.WebRequest]::GetSystemWebProxy()
        $web.Proxy.Credentials = [System.Net.CredentialCache]::DefaultCredentials
        $get = {
            param($name)
            if ($Source -match '^https?://') { return $web.DownloadData("$Source/$name") }
            return [System.IO.File]::ReadAllBytes((Join-Path $Source $name))
        }

        $manifestBytes = & $get 'update.json'
        $signature = [Convert]::FromBase64String([System.Text.Encoding]::ASCII.GetString((& $get 'update.json.sig')).Trim())
        $cert = New-Object System.Security.Cryptography.X509Certificates.X509Certificate2(, [System.IO.File]::ReadAllBytes((Join-Path $Root 'update-key.cer')))
        $key = [System.Security.Cryptography.X509Certificates.RSACertificateExtensions]::GetRSAPublicKey($cert)
        if (-not $key.VerifyData($manifestBytes, $signature, [System.Security.Cryptography.HashAlgorithmName]::SHA256, [System.Security.Cryptography.RSASignaturePadding]::Pkcs1)) {
            return @{ Result = 'Error'; Message = "update.json from $Source isn't signed by the ATS Status Light key" }
        }
        $manifest = [System.Text.Encoding]::UTF8.GetString($manifestBytes) | ConvertFrom-Json
        $version = [version]$manifest.version
        if ($version -le [version]$Current) { return @{ Result = 'UpToDate'; Version = "$version" } }
        if ($Skipped -contains "$version") { return @{ Result = 'Skipped'; Version = "$version" } }
        if ([string]$manifest.zip -notmatch '^[A-Za-z0-9._-]+\.zip$') { return @{ Result = 'Error'; Message = "update.json names an odd file: $($manifest.zip)" } }

        $zipBytes = & $get $manifest.zip
        $sha = [System.Security.Cryptography.SHA256]::Create()
        $hash = [BitConverter]::ToString($sha.ComputeHash($zipBytes)).Replace('-', '')
        if ($zipBytes.Length -ne [long]$manifest.size -or $hash -ne ([string]$manifest.sha256).ToUpper()) {
            return @{ Result = 'Error'; Message = "$($manifest.zip) doesn't match update.json (size or SHA-256)" }
        }

        $stage = Join-Path $env:TEMP "ATSStatusLight-update-$version"
        if (Test-Path -LiteralPath $stage) { Remove-Item -LiteralPath $stage -Recurse -Force }
        New-Item -ItemType Directory -Path $stage | Out-Null
        $zipPath = "$stage.zip"
        [System.IO.File]::WriteAllBytes($zipPath, $zipBytes)
        Expand-Archive -LiteralPath $zipPath -DestinationPath $stage
        Remove-Item -LiteralPath $zipPath -Force
        Get-ChildItem -LiteralPath $stage -Recurse -File | Unblock-File

        $files = @([System.IO.File]::ReadAllLines((Join-Path $stage 'files.txt')) | Where-Object { $_.Trim() })
        foreach ($file in $files) {
            if ([System.IO.Path]::IsPathRooted($file) -or $file -match '\.\.' -or -not (Test-Path -LiteralPath (Join-Path $stage $file))) {
                return @{ Result = 'Error'; Message = "Version $version's files.txt lists $file, which isn't in the zip" }
            }
        }
        $staged = [version]([System.IO.File]::ReadAllText((Join-Path $stage 'VERSION')).Trim())
        if ($staged -ne $version -or $files -notcontains 'ATSStatusLight.ps1') {
            return @{ Result = 'Error'; Message = "Version $version's zip isn't a complete app" }
        }
        return @{ Result = 'Ready'; Version = "$version"; Stage = $stage }
    }
    catch {
        # "Exception calling DownloadData..." wraps the useful part, such as "Unable to connect to the remote server".
        $e = $_.Exception; if ($e.InnerException) { $e = $e.InnerException }
        return @{ Result = 'Error'; Message = $e.Message }
    }
}

function Show-Note([string]$Text) {
    try { $notify.ShowBalloonTip(5000, 'ATS Status Light', $Text, [System.Windows.Forms.ToolTipIcon]::Info) } catch { }
}

function Start-UpdateCheck([switch]$Manual) {
    if ($update.Job) { if ($Manual) { Show-Note 'Already checking for updates.' }; return }
    $source = $UpdateUrl
    $override = @(Read-Lines (Join-Path $Root 'update-source.txt'))
    if ($override) { $source = $override[0]; Write-Activity "Checking for updates at $source (from update-source.txt)" }
    $ps = [PowerShell]::Create()
    [void]$ps.AddScript($UpdateCheckScript.ToString()).AddArgument($source).AddArgument($Root).AddArgument("$($update.Version)").AddArgument([string[]](Read-Lines $SkippedFile))
    $update.Job = @{ PS = $ps; Handle = $ps.BeginInvoke(); Manual = [bool]$Manual }
}

# Called every tick: starts a scheduled check when one is due, and handles a finished one.
function Invoke-UpdateTick {
    $now = Get-Date
    if (-not $update.Job -and $update.Enabled -and $now -ge $update.NextCheck) {
        $update.NextCheck = $now.AddHours(1)   # look again in an hour; checks themselves are daily
        $last = [datetime]::MinValue
        try { $last = [datetime]::Parse(@(Read-Lines $LastCheckFile)[0], $null, 'RoundtripKind') } catch { }
        if (($now - $last).TotalHours -ge $UpdateCheckHours) { Start-UpdateCheck }
    }
    if (-not $update.Job -or -not $update.Job.Handle.IsCompleted) { return }

    $job = $update.Job
    $update.Job = $null
    $result = @{ Result = 'Error'; Message = 'The update check returned nothing' }
    try { $output = @($job.PS.EndInvoke($job.Handle)); if ($output) { $result = $output[-1] } }
    catch { $result = @{ Result = 'Error'; Message = $_.Exception.Message } }
    finally { $job.PS.Dispose() }

    if ($result.Result -ne 'Error') {
        # A failed check isn't recorded, so the next hourly look tries again.
        try { [System.IO.File]::WriteAllText($LastCheckFile, (Get-Date).ToString('o')) } catch { }
    }
    switch ($result.Result) {
        'Ready' { Install-StagedUpdate $result.Stage $result.Version }
        'UpToDate' { if ($job.Manual) { Show-Note "You have the latest version ($($update.Version))." } }
        'Skipped' { if ($job.Manual) { Show-Note "Version $($result.Version) didn't start on this PC before, so it's skipped." } }
        default {
            Write-Activity "Update check failed: $($result.Message)"
            if ($job.Manual) { Show-Note "Couldn't check for updates: $($result.Message)" }
        }
    }
}

function Copy-AppFile([string]$From, [string]$To) {
    New-Item -ItemType Directory -Path (Split-Path $To) -Force | Out-Null
    for ($try = 1; ; $try++) {
        try { Copy-Item -LiteralPath $From -Destination $To -Force; return }
        catch { if ($try -ge 5) { throw }; Start-Sleep -Milliseconds 200 }   # e.g. a Claude hook reading it
    }
}

# Every file under $Folder as a relative path, built by walking the folders (FullName can come back as
# C:\Users\chris.spurlock where $Folder says C:\Users\CHRIS~1, so cutting it by length isn't safe).
function Get-RelativeFiles([string]$Folder, [string]$Prefix = '') {
    foreach ($item in Get-ChildItem -LiteralPath $Folder -Force) {
        if ($item.PSIsContainer) { Get-RelativeFiles $item.FullName "$Prefix$($item.Name)\" }
        else { "$Prefix$($item.Name)" }
    }
}

# Puts the files back from previous-version\: $Added are the files the update brought that the old
# version didn't have.
function Restore-PreviousVersion([string[]]$Added) {
    foreach ($file in $Added) { Remove-Item -LiteralPath (Join-Path $Root $file) -Force -ErrorAction SilentlyContinue }
    foreach ($file in Get-RelativeFiles $PreviousDir) { Copy-AppFile (Join-Path $PreviousDir $file) (Join-Path $Root $file) }
}

function Install-StagedUpdate([string]$Stage, [string]$Version) {
    Write-Activity "Installing version $Version (signature and SHA-256 checked)"
    $newFiles = @(Read-Lines (Join-Path $Stage 'files.txt'))
    # Installs from before files.txt existed: replace what the new version has, delete nothing.
    $oldFiles = @(Read-Lines (Join-Path $Root 'files.txt'))
    $present = @(($oldFiles + $newFiles) | Sort-Object -Unique | Where-Object { Test-Path -LiteralPath (Join-Path $Root $_) -PathType Leaf })
    $added = @($newFiles | Where-Object { $present -notcontains $_ })
    try {
        if (Test-Path -LiteralPath $PreviousDir) { Remove-Item -LiteralPath $PreviousDir -Recurse -Force }
        foreach ($file in $present) { Copy-AppFile (Join-Path $Root $file) (Join-Path $PreviousDir $file) }
    }
    catch { Write-Activity "Update stopped before changing anything: $($_.Exception.Message)"; return }
    try {
        foreach ($file in $newFiles) { Copy-AppFile (Join-Path $Stage $file) (Join-Path $Root $file) }
        foreach ($file in $oldFiles) {
            if ($newFiles -notcontains $file) { Remove-Item -LiteralPath (Join-Path $Root $file) -Force -ErrorAction SilentlyContinue }
        }
    }
    catch {
        Write-Activity "Update failed while copying, so the old files are back: $($_.Exception.Message)"
        try { Restore-PreviousVersion $added } catch { Write-Activity "Restoring failed too: $($_.Exception.Message)" }
        return
    }
    Remove-Item -LiteralPath $Stage -Recurse -Force -ErrorAction SilentlyContinue
    [System.IO.File]::WriteAllText($PendingFile, $Version)
    Restart-ForUpdate $Version $added
}

# Hands over to the new version, and takes the old one back if it doesn't start.
function Restart-ForUpdate([string]$Version, [string[]]$Added) {
    $timer.Stop()
    [void](Send-Board 'SET 000000')
    Close-Board "restarting into version $Version"
    $notify.Visible = $false
    $mutex.ReleaseMutex()

    # Start the new version exactly the way this copy was started (keeps -ExecutionPolicy, if any).
    $commandLine = (Get-CimInstance Win32_Process -Filter "ProcessId=$PID").CommandLine
    $exe = (Get-Process -Id $PID).Path
    $arguments = if ($commandLine -match '^\s*("[^"]*"|\S+)\s*(.*)$') { $Matches[2] } else { "-NoProfile -WindowStyle Hidden -File `"$PSCommandPath`"" }
    Remove-Item -LiteralPath $UpdateOkFile -Force -ErrorAction SilentlyContinue
    $new = Start-Process -FilePath $exe -ArgumentList $arguments -WindowStyle Hidden -PassThru

    $deadline = (Get-Date).AddSeconds($UpdateStartWaitSeconds)
    while ((Get-Date) -lt $deadline -and -not (Test-Path -LiteralPath $UpdateOkFile) -and -not $new.HasExited) {
        Start-Sleep -Milliseconds 250
    }
    if (Test-Path -LiteralPath $UpdateOkFile) {
        Write-Activity "Version $Version is running; the old copy is exiting"
    }
    else {
        $why = if ($new.HasExited) { 'stopped as soon as it started' } else { "didn't start within $UpdateStartWaitSeconds seconds" }
        Write-Activity "Version $Version $why; going back to $($update.Version) and skipping $Version"
        if (-not $new.HasExited) { try { Stop-Process -Id $new.Id -Force } catch { } }
        try {
            Restore-PreviousVersion $Added
            [System.IO.File]::AppendAllText($SkippedFile, "$Version`r`n")
        }
        catch { Write-Activity "Going back failed: $($_.Exception.Message)" }
        Remove-Item -LiteralPath $PendingFile -Force -ErrorAction SilentlyContinue
        Start-Process -FilePath $exe -ArgumentList $arguments -WindowStyle Hidden
    }
    $notify.Dispose()
    [System.Windows.Forms.Application]::Exit()
}

# Called once the app has run its first tick: tells a waiting old copy that this version works.
function Confirm-AppStarted {
    if (-not (Test-Path -LiteralPath $PendingFile)) { return }
    $version = (Read-Lines $PendingFile) | Select-Object -First 1
    try { [System.IO.File]::WriteAllText($UpdateOkFile, "$version") } catch { }
    Remove-Item -LiteralPath $PendingFile -Force -ErrorAction SilentlyContinue
    Write-Activity "Updated to version $version"
    Show-Note "Updated to version $version."
}

function Set-AutoUpdate([bool]$On) {
    $update.Enabled = $On
    try { [System.IO.File]::WriteAllText($AutoUpdateFile, $(if ($On) { 'on' } else { 'off' })) } catch { }
    Write-Activity "Automatic updates: $(if ($On) { 'on' } else { 'off' })"
}
