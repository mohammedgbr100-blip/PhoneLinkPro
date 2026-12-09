# ============================================================
#  PhoneLink Pro - clean install / upgrade / uninstall test (real Setup, real machine)
#
#  Usage (on a CLEAN machine or throwaway VM, e.g. a GitHub-hosted runner):
#    powershell -NoProfile -ExecutionPolicy Bypass -File installer\test-clean-install.ps1 `
#        -ExpectedVersion 1.2.1 [-Installer dist\PhoneLinkPro-Setup.exe] [-PublishDir <publish>] `
#        [-Signature none|test|trusted -SignerThumbprint <thumbprint>] [-DefenderScan]
#
#  Safety: it REFUSES to run where PhoneLink Pro is, or was, installed (uninstall entry,
#  install folder, Start-menu folder or a running app), so it can never upgrade or remove a
#  real user's installation. It only ever deletes what its own install created.
#
#  What it proves, end to end, with the shipped installer:
#   1. silent per-user install (no elevation) registers the right version, publisher and links;
#   2. every published file lands byte-for-byte; nothing unexpected is added; the engine uses
#      its upstream names; the installed exe embeds requestedExecutionLevel=asInvoker;
#   3. the INSTALLED app verifies its own engine bundle (PLP_INTEGRITY_TOOL=verify);
#   4. Authenticode on PhoneLinkPro.exe/.dll and the uninstaller matches -Signature;
#   5. no autostart entries, scheduled tasks, services, startup items or file-type classes
#      appear, and Setup never launches the app on its own;
#   6. an upgrade over a v1.2.0-style layout removes the renamed engine copies;
#   7. silent uninstall removes the app, its uninstall entry and its shortcuts, and leaves
#      the machine exactly as it found it (persistence surfaces compared again);
#   8. optionally (-DefenderScan) the installed files are scanned by Microsoft Defender.
#
#  Exit codes: 0 all passed · 1 a check failed · 2 refused (not a clean machine / bad input)
# ============================================================
param(
    [Parameter(Mandatory = $true)][string]$ExpectedVersion,
    [string]$Installer = '',
    [string]$PublishDir = '',
    [ValidateSet('none', 'test', 'trusted')][string]$Signature = 'none',
    [string]$SignerThumbprint = '',
    [switch]$DefenderScan
)

$ErrorActionPreference = 'Stop'
# Windows PowerShell 5.1 leaves $PSScriptRoot empty inside param() defaults.
if ($Installer -eq '') { $Installer = Join-Path $PSScriptRoot '..\dist\PhoneLinkPro-Setup.exe' }
if ($PublishDir -eq '') { $PublishDir = Join-Path $PSScriptRoot '..\bin\Release\net9.0-windows\win-x64\publish' }

$AppId = '{A3F5C1E2-9B4D-4A7E-8C6F-2D1E9B7A4C30}'
$UninstallKey = "Software\Microsoft\Windows\CurrentVersion\Uninstall\${AppId}_is1"
$RepoUrl = 'https://github.com/mohammedgbr100-blip/PhoneLinkPro'
$ExpectedDir = Join-Path $env:LOCALAPPDATA 'Programs\PhoneLink Pro'
$StartMenuDir = Join-Path $env:APPDATA 'Microsoft\Windows\Start Menu\Programs\PhoneLink Pro'
$DesktopLink = Join-Path ([Environment]::GetFolderPath('Desktop')) 'PhoneLink Pro.lnk'
$LegacyEngine = @('PhoneLink.Engine.exe', 'PhoneLink.Bridge.exe', 'core.dat')
$UpstreamEngine = @('scrcpy.exe', 'adb.exe', 'scrcpy-server')

$script:failures = New-Object System.Collections.Generic.List[string]
$script:passed = 0
function Check([bool]$ok, [string]$what) {
    if ($ok) { $script:passed++; Write-Host "  PASS  $what" }
    else { $script:failures.Add($what); Write-Host "  FAIL  $what" -ForegroundColor Red }
}
function Section([string]$name) { Write-Host "== $name" -ForegroundColor Cyan }
function Refuse([string]$why) { Write-Host "REFUSED: $why" -ForegroundColor Yellow; exit 2 }

# ---------------------------------------------------------------- preflight (fail closed)
Section 'Preflight'
if (-not (Test-Path -LiteralPath $Installer)) { Refuse "installer not found: $Installer" }
if (-not (Test-Path -LiteralPath (Join-Path $PublishDir 'PhoneLinkPro.exe'))) { Refuse "publish output not found: $PublishDir" }
if ($Signature -ne 'none' -and $SignerThumbprint -eq '') { Refuse "-Signature $Signature needs -SignerThumbprint" }
foreach ($hive in 'HKCU:', 'HKLM:') {
    if (Test-Path (Join-Path $hive $UninstallKey)) { Refuse "PhoneLink Pro is installed on this machine ($hive). This test only runs on a clean machine." }
}
foreach ($p in $ExpectedDir, $StartMenuDir, $DesktopLink) {
    if (Test-Path -LiteralPath $p) { Refuse "leftover from an earlier install: $p. This test only runs on a clean machine." }
}
if (Get-Process -Name PhoneLinkPro -ErrorAction SilentlyContinue) { Refuse 'PhoneLink Pro is running.' }
$Installer = (Resolve-Path -LiteralPath $Installer).Path
$PublishDir = (Resolve-Path -LiteralPath $PublishDir).Path
$work = Join-Path ([IO.Path]::GetTempPath()) ('plp-clean-install-' + [guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Path $work | Out-Null
Write-Host "  installer: $Installer"
Write-Host "  SHA-256:   $((Get-FileHash -Algorithm SHA256 -LiteralPath $Installer).Hash.ToLowerInvariant())"

# ---------------------------------------------------------------- helpers
function Invoke-Setup([string[]]$arguments, [string]$logName) {
    $log = Join-Path $work $logName
    $all = @('/VERYSILENT', '/SUPPRESSMSGBOXES', '/NORESTART', '/CURRENTUSER', "/LOG=`"$log`"") + $arguments
    return (Wait-Exe (Start-Process -FilePath $Installer -ArgumentList $all -PassThru) 600)
}

function Wait-Exe($process, [int]$seconds) {
    $null = $process.Handle # keeps ExitCode readable in Windows PowerShell 5.1
    if (-not $process.WaitForExit($seconds * 1000)) {
        try { $process.Kill() } catch { }
        throw "$($process.ProcessName) did not finish within $seconds s (a dialog in silent mode?)"
    }
    return $process.ExitCode
}

function Get-PersistenceSnapshot {
    $runKeys = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Run', 'HKCU:\Software\Microsoft\Windows\CurrentVersion\RunOnce',
               'HKLM:\Software\Microsoft\Windows\CurrentVersion\Run', 'HKLM:\Software\Microsoft\Windows\CurrentVersion\RunOnce',
               'HKLM:\Software\WOW6432Node\Microsoft\Windows\CurrentVersion\Run'
    $items = New-Object System.Collections.Generic.List[string]
    foreach ($k in $runKeys) {
        if (Test-Path $k) { (Get-Item $k).Property | ForEach-Object { $items.Add("run:$k\$_") } }
    }
    Get-ScheduledTask -ErrorAction SilentlyContinue | ForEach-Object { $items.Add("task:$($_.TaskPath)$($_.TaskName)") }
    Get-Service -ErrorAction SilentlyContinue | ForEach-Object { $items.Add("service:$($_.Name)") }
    foreach ($d in [Environment]::GetFolderPath('Startup'), [Environment]::GetFolderPath('CommonStartup')) {
        if ($d -and (Test-Path -LiteralPath $d)) { Get-ChildItem -LiteralPath $d -Force | ForEach-Object { $items.Add("startup:$($_.FullName)") } }
    }
    if (Test-Path 'HKCU:\Software\Classes') { Get-ChildItem 'HKCU:\Software\Classes' -ErrorAction SilentlyContinue | ForEach-Object { $items.Add("class:$($_.PSChildName)") } }
    return @($items | Sort-Object -Unique)
}

function Compare-Persistence([string[]]$before, [string]$when) {
    $after = Get-PersistenceSnapshot
    $added = @($after | Where-Object { $before -notcontains $_ })
    # Windows itself can add or refresh scheduled tasks/services on a busy runner; only entries
    # that mention the product would be ours, everything else is listed for the record.
    # Autostart, startup-folder and file-type entries are never expected at all; scheduled tasks
    # and services can be added by Windows itself on a busy runner, so only ones naming the
    # product count as ours. Everything new is listed for the record.
    $ours = @($added | Where-Object { $_ -match '^(run|startup|class):' -or $_ -match 'PhoneLink' })
    foreach ($a in $added) { Write-Host "        (new since start: $a)" }
    Check ($ours.Count -eq 0) "${when}: no autostart, task, service, startup or file-type entry for PhoneLink Pro"
}

function Test-Signature([string]$file, [string]$label) {
    $sig = Get-AuthenticodeSignature -LiteralPath $file
    switch ($Signature) {
        'none' { Write-Host "  INFO  $label signature: $($sig.Status) (unsigned build expected)" }
        default {
            $byUs = $sig.SignerCertificate -and ($sig.SignerCertificate.Thumbprint -eq $SignerThumbprint.ToUpperInvariant())
            Check $byUs "$label is signed by the expected certificate"
            Check ([bool]$sig.TimeStamperCertificate) "$label signature carries an RFC 3161 timestamp"
            $expectedStatus = if ($Signature -eq 'trusted') { 'Valid' } else { 'UnknownError' } # test cert: untrusted root by design
            Check ($sig.Status -eq $expectedStatus) "$label signature status is $expectedStatus (got $($sig.Status))"
        }
    }
}

function Invoke-IntegrityVerify([string]$exe) {
    $psi = New-Object System.Diagnostics.ProcessStartInfo($exe)
    $psi.UseShellExecute = $false
    foreach ($k in @($psi.EnvironmentVariables.Keys)) { if ($k -like 'PLP_*') { $psi.EnvironmentVariables.Remove($k) } }
    $psi.EnvironmentVariables['PLP_INTEGRITY_TOOL'] = 'verify'
    $p = [System.Diagnostics.Process]::Start($psi)
    if (-not $p.WaitForExit(120000)) { try { $p.Kill() } catch { }; return -1 }
    return $p.ExitCode
}

function Test-Payload([string]$app, [string]$when) {
    $publishFiles = Get-ChildItem -LiteralPath $PublishDir -Recurse -File
    $mismatch = @()
    foreach ($f in $publishFiles) {
        $rel = $f.FullName.Substring($PublishDir.Length).TrimStart('\')
        $target = Join-Path $app $rel
        if (-not (Test-Path -LiteralPath $target)) { $mismatch += "missing $rel"; continue }
        if ((Get-FileHash -Algorithm SHA256 -LiteralPath $target).Hash -ne (Get-FileHash -Algorithm SHA256 -LiteralPath $f.FullName).Hash) { $mismatch += "differs $rel" }
    }
    foreach ($m in $mismatch | Select-Object -First 10) { Write-Host "        $m" }
    Check ($mismatch.Count -eq 0) "${when}: all $($publishFiles.Count) published files installed byte-for-byte"

    $known = @{}
    foreach ($f in $publishFiles) { $known[$f.FullName.Substring($PublishDir.Length).TrimStart('\').ToLowerInvariant()] = $true }
    # Setup's own uninstaller files: unins000.exe/.dat, plus unins000.msg from Inno Setup 6.7 on.
    $extra = @(Get-ChildItem -LiteralPath $app -Recurse -File | ForEach-Object { $_.FullName.Substring($app.Length).TrimStart('\') } |
        Where-Object { -not $known.ContainsKey($_.ToLowerInvariant()) -and $_ -notmatch '^unins\d{3}\.(exe|dat|msg)$' -and $_ -notmatch '^Licenses\\[^\\]+\.txt$' -and $_ -ne 'THIRD-PARTY-NOTICES.txt' })
    foreach ($e in $extra) { Write-Host "        unexpected $e" }
    Check ($extra.Count -eq 0) "${when}: no unexpected files in the install folder"

    $engine = Join-Path $app 'engine'
    Check (@($UpstreamEngine | Where-Object { -not (Test-Path -LiteralPath (Join-Path $engine $_)) }).Count -eq 0) "${when}: engine files carry their upstream names"
    Check (@($LegacyEngine | Where-Object { Test-Path -LiteralPath (Join-Path $engine $_) }).Count -eq 0) "${when}: no renamed (legacy) engine copies"
    Check ((Invoke-IntegrityVerify (Join-Path $app 'PhoneLinkPro.exe')) -eq 0) "${when}: the installed app verifies its engine bundle"
}

$code = 0
try {
    $before = Get-PersistenceSnapshot

    # ------------------------------------------------------------ 1-5: clean install
    Section 'Clean install (silent, per-user)'
    $exit = Invoke-Setup @() 'install.log'
    Check ($exit -eq 0) "Setup exited 0 (got $exit)"
    $key = Join-Path 'HKCU:' $UninstallKey
    Check (Test-Path $key) 'per-user uninstall entry exists'
    Check (-not (Test-Path (Join-Path 'HKLM:' $UninstallKey))) 'nothing registered machine-wide (no elevation used)'
    $entry = Get-ItemProperty $key -ErrorAction SilentlyContinue
    $app = "$($entry.InstallLocation)".TrimEnd('\')
    Check ($app -eq $ExpectedDir) "installed to the per-user default folder ($app)"
    Check ($entry.DisplayVersion -eq $ExpectedVersion) "DisplayVersion is $ExpectedVersion (got $($entry.DisplayVersion))"
    Check ($entry.Publisher -eq 'ENG. Mohammed Sattar') 'Publisher is set'
    Check ($entry.URLInfoAbout -eq $RepoUrl) 'publisher URL points to the project'
    Check ($entry.HelpLink -eq "$RepoUrl/issues") 'support URL points to the project issues'
    Check ($entry.URLUpdateInfo -eq "$RepoUrl/releases") 'updates URL points to the project releases'
    Check (Test-Path -LiteralPath (Join-Path $StartMenuDir 'PhoneLink Pro.lnk')) 'Start-menu shortcut created'
    Check (-not (Get-Process -Name PhoneLinkPro -ErrorAction SilentlyContinue)) 'Setup did not launch the app on its own (silent install)'

    if (Test-Path -LiteralPath $app) {
        Test-Payload $app 'install'
        $exeText = [Text.Encoding]::UTF8.GetString([IO.File]::ReadAllBytes((Join-Path $app 'PhoneLinkPro.exe')))
        Check ($exeText.Contains('requestedExecutionLevel level="asInvoker"')) 'installed exe declares requestedExecutionLevel=asInvoker'
        Test-Signature (Join-Path $app 'PhoneLinkPro.exe') 'PhoneLinkPro.exe'
        Test-Signature (Join-Path $app 'PhoneLinkPro.dll') 'PhoneLinkPro.dll'
        $uninstaller = Get-ChildItem -LiteralPath $app -Filter 'unins*.exe' | Select-Object -First 1
        Check ([bool]$uninstaller) 'uninstaller present'
        if ($uninstaller) { Test-Signature $uninstaller.FullName 'uninstaller' }
        Get-ChildItem -LiteralPath (Join-Path $app 'engine') -File | ForEach-Object {
            $s = Get-AuthenticodeSignature -LiteralPath $_.FullName
            Write-Host ("  INFO  engine\{0,-17} {1,-12} {2}" -f $_.Name, $s.Status, ($s.SignerCertificate.Subject -replace ',.*$', ''))
        }
    }
    Compare-Persistence $before 'after install'

    if ($DefenderScan -and (Test-Path -LiteralPath $app)) {
        Section 'Microsoft Defender scan of the installed files'
        & powershell.exe -NoProfile -ExecutionPolicy Bypass -File (Join-Path $PSScriptRoot '..\Security\scan-with-defender.ps1') -Path $app -ReportOnly
        $scan = $LASTEXITCODE
        if ($scan -eq 3) { Write-Host '  SKIP  Defender unavailable on this machine' }
        else { Check ($scan -eq 0) "Defender reports no threats in the installed files (exit $scan)" }
    }

    # ------------------------------------------------------------ 6: upgrade over a v1.2.0 layout
    Section 'Upgrade over a v1.2.0-style engine layout'
    if (Test-Path -LiteralPath $app) {
        $engine = Join-Path $app 'engine'
        Copy-Item -LiteralPath (Join-Path $engine 'scrcpy.exe') (Join-Path $engine 'PhoneLink.Engine.exe')
        Copy-Item -LiteralPath (Join-Path $engine 'adb.exe') (Join-Path $engine 'PhoneLink.Bridge.exe')
        Copy-Item -LiteralPath (Join-Path $engine 'scrcpy-server') (Join-Path $engine 'core.dat')
        $exit = Invoke-Setup @() 'upgrade.log'
        Check ($exit -eq 0) "upgrade Setup exited 0 (got $exit)"
        Test-Payload $app 'upgrade'
    }

    # ------------------------------------------------------------ 7: uninstall
    Section 'Uninstall (silent)'
    $uninstallExe = Join-Path $app 'unins000.exe'
    if (Test-Path -LiteralPath $uninstallExe) {
        $p = Start-Process -FilePath $uninstallExe -ArgumentList '/VERYSILENT', '/SUPPRESSMSGBOXES', '/NORESTART', "/LOG=`"$(Join-Path $work 'uninstall.log')`"" -PassThru
        $exit = Wait-Exe $p 600
        Check ($exit -eq 0) "uninstaller exited 0 (got $exit)"
        # The uninstaller hands over to a temporary copy of itself; wait for that to finish.
        $sw = [Diagnostics.Stopwatch]::StartNew()
        while ($sw.Elapsed.TotalSeconds -lt 180 -and ((Test-Path $key) -or (Test-Path -LiteralPath $app))) { Start-Sleep -Milliseconds 500 }
    }
    Check (-not (Test-Path $key)) 'uninstall entry removed'
    Check (-not (Test-Path -LiteralPath $app)) 'install folder removed'
    Check (-not (Test-Path -LiteralPath $StartMenuDir)) 'Start-menu folder removed'
    Check (-not (Test-Path -LiteralPath $DesktopLink)) 'desktop shortcut removed'
    Compare-Persistence $before 'after uninstall'
}
catch {
    $script:failures.Add("unexpected error: $($_.Exception.Message)")
    Write-Host "  FAIL  unexpected error: $($_.Exception.Message)" -ForegroundColor Red
}
finally {
    foreach ($log in Get-ChildItem -LiteralPath $work -Filter '*.log' -ErrorAction SilentlyContinue) {
        if ($script:failures.Count -gt 0) { Write-Host "---- $($log.Name) (last 40 lines)"; Get-Content -LiteralPath $log.FullName -Tail 40 }
    }
    Remove-Item -LiteralPath $work -Recurse -Force -ErrorAction SilentlyContinue
}

Write-Host ''
if ($script:failures.Count -gt 0) {
    Write-Host "CLEAN-INSTALL TEST FAILED: $($script:failures.Count) failed, $script:passed passed" -ForegroundColor Red
    $script:failures | ForEach-Object { Write-Host "  - $_" }
    exit 1
}
Write-Host "CLEAN-INSTALL TEST PASSED: $script:passed checks" -ForegroundColor Green
exit 0
