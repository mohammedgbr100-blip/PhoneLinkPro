# ============================================================
#  PhoneLink Pro - what makes a build publicly releasable
#
#  Dot-sourced by release.ps1, and by tests in a lightweight PowerShell subprocess, so the gate
#  and its tests share ONE definition (same pattern as SelfTestReportValidator.ps1).
#
#  Publisher decisions (2026-12-10):
#    - The Android SDK License Agreement was accepted to obtain the Platform-Tools NOTICE for the
#      bundled adb.exe (Security\fetch-platform-tools-notice.ps1). Only that exact file clears the
#      licensing blocker: a missing, edited or line-ending-converted copy does not.
#    - v1.2.1 may be published UNSIGNED, but only through the explicit -AllowUnsignedRelease
#      switch of release.ps1. Users will see SmartScreen's "unknown publisher" warning until the
#      file earns reputation; see Security\SIGNING.md.
#    - A build signed with the throwaway TEST certificate is never releasable.
# ============================================================

# SHA-256 of platform-tools_r36.0.0-win.zip!platform-tools/NOTICE.txt (1089730 bytes), copied
# unmodified after the package's adb.exe, AdbWinApi.dll and AdbWinUsbApi.dll were proven
# byte-identical to the shipped engine files. Also recorded in THIRD-PARTY-NOTICES.txt item (d).
$PlatformToolsNoticeSha256 = 'b319ee2dc88f5d38b0921b0349bf6f7a1f7b30453ecef2180a74989503d7f704'

function Get-DistributionBlockers {
    param([Parameter(Mandatory)][string]$NoticePath)

    if (-not (Test-Path -LiteralPath $NoticePath -PathType Leaf)) {
        return 'Licenses\platform-tools-NOTICE.txt is missing: the notices of the libraries statically linked into the bundled adb.exe (Android SDK Platform-Tools 36.0.0) are not reproduced - run Security\fetch-platform-tools-notice.ps1 (see THIRD-PARTY-NOTICES.txt item (d)).'
    }
    $actual = (Get-FileHash -LiteralPath $NoticePath -Algorithm SHA256).Hash.ToLowerInvariant()
    if ($actual -ne $PlatformToolsNoticeSha256) {
        return "Licenses\platform-tools-NOTICE.txt is not the verified copy from Platform-Tools 36.0.0 (SHA-256 $actual, expected $PlatformToolsNoticeSha256): restore it with Security\fetch-platform-tools-notice.ps1; it must never be edited or have its line endings converted."
    }
}

function Get-ReleaseDecision {
    param(
        [Parameter(Mandatory)][ValidateSet('trusted', 'test', 'none')][string]$Signature,
        [bool]$AllowUnsignedRelease = $false,
        [int]$BlockerCount = 0
    )

    $signed = $Signature -eq 'trusted'
    $unsignedApproved = $AllowUnsignedRelease -and $Signature -eq 'none'
    $releasable = ($signed -or $unsignedApproved) -and $BlockerCount -eq 0

    # Non-releasable artifacts never get release-looking names.
    $suffix = ''
    if ($Signature -eq 'test') { $suffix = '-TESTSIGNED' }
    elseif (-not $signed -and -not $unsignedApproved) { $suffix = '-UNSIGNED' }
    elseif (-not $releasable) { $suffix = '-BLOCKED' }

    [pscustomobject]@{
        Signed           = $signed
        UnsignedApproved = $unsignedApproved
        Releasable       = $releasable
        Suffix           = $suffix
    }
}
