# ============================================================
#  PhoneLink Pro - compile the installer (Inno Setup 6)
#
#  Usage:
#    powershell -NoProfile -ExecutionPolicy Bypass -File installer\build-installer.ps1 [-Iscc <path>]
#
#  One implementation for release.ps1, CI and build-installer.bat:
#    - no signing identity (PLP_SIGN_MODE unset/none): a plainly UNSIGNED Setup;
#    - an identity configured (store | pfx | test, see Security\SIGNING.md): ISCC gets the
#      PlpSign define and the "plpsign" SignTool, i.e. Security\sign.ps1 -AsInnoSignTool, and
#      signs the uninstaller stub AND the finished Setup itself. A signing failure fails the
#      build; nothing falls back to unsigned.
#
#  Output: dist\PhoneLinkPro-Setup.exe.   Exit codes: 0 built, 1 failed, 2 Inno Setup missing.
# ============================================================
param(
    [string]$Iscc = "${env:ProgramFiles(x86)}\Inno Setup 6\ISCC.exe"
)

$ErrorActionPreference = 'Stop'

if (-not (Test-Path -LiteralPath $Iscc)) {
    Write-Host "Inno Setup 6 not found at $Iscc" -ForegroundColor Red
    exit 2
}

$script = Join-Path $PSScriptRoot 'PhoneLinkPro.iss'
$signScript = (Resolve-Path (Join-Path $PSScriptRoot '..\Security\sign.ps1')).Path

$isccArgs = @('/Q')
$mode = "$env:PLP_SIGN_MODE".Trim().ToLowerInvariant()
if ($mode -ne '' -and $mode -ne 'none') {
    # $q and $f are ISCC's own placeholders (quote, quoted file name); the identity itself
    # travels only through the inherited PLP_SIGN_* environment, never the command line.
    $isccArgs += '/DPlpSign'
    $isccArgs += "/Splpsign=powershell.exe -NoProfile -NonInteractive -ExecutionPolicy Bypass -File `$q$signScript`$q -Files `$f -Quiet -AsInnoSignTool"
    Write-Host "Installer: signing enabled (PLP_SIGN_MODE=$mode)"
}
else {
    Write-Host 'Installer: UNSIGNED (no signing identity configured)'
}

& $Iscc @isccArgs $script
if ($LASTEXITCODE -ne 0) {
    Write-Host "Installer build failed (ISCC exit $LASTEXITCODE)" -ForegroundColor Red
    exit 1
}
Write-Host 'Installer ready: dist\PhoneLinkPro-Setup.exe'
exit 0
