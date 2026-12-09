# ============================================================
#  PhoneLink Pro - scan build outputs with Microsoft Defender Antivirus
#
#  Usage:
#    powershell -NoProfile -ExecutionPolicy Bypass -File Security\scan-with-defender.ps1 -Path <file-or-folder>[,...] [-ReportOnly] [-UpdateSignatures]
#
#  A custom scan (MpCmdRun -Scan -ScanType 3) of each path. Nothing is disabled,
#  excluded or bypassed:
#    - default: a normal scan, Defender's own remediation stays in charge;
#    - -ReportOnly adds -DisableRemediation, which Microsoft documents as "report
#      detections, take no action, ignore file exclusions". It exists for the
#      throwaway GitHub-hosted runner, whose image excludes whole drives from
#      Defender; there it makes the scan meaningful instead of trivially clean.
#  Limits (stated, not hidden): this is the local signature engine only. Cloud and
#  ML verdicts and SmartScreen reputation are not exercised by a scan.
#
#  Exit codes: 0 no threats · 2 threat(s) found · 3 Defender unavailable · 1 error
# ============================================================
param(
    [Parameter(Mandatory = $true)][string[]]$Path,
    [switch]$ReportOnly,
    [switch]$UpdateSignatures
)

$ErrorActionPreference = 'Stop'
$Path = @($Path | ForEach-Object { $_ -split ';' } | Where-Object { $_ -ne '' })

$mp = Join-Path $env:ProgramFiles 'Windows Defender\MpCmdRun.exe'
if (-not (Test-Path -LiteralPath $mp)) { Write-Host "Defender unavailable: $mp not found"; exit 3 }

if ($UpdateSignatures) {
    & $mp -SignatureUpdate | Out-Null
    if ($LASTEXITCODE -ne 0) { Write-Host "WARNING: signature update failed (exit $LASTEXITCODE); scanning with the installed definitions" }
}
try {
    $status = Get-MpComputerStatus
    Write-Host ("Defender engine {0}, definitions {1} ({2:yyyy-MM-dd})" -f $status.AMEngineVersion, $status.AntivirusSignatureVersion, $status.AntivirusSignatureLastUpdated)
}
catch { Write-Host 'Defender status unavailable (Get-MpComputerStatus failed)'; exit 3 }

$found = 0
foreach ($p in $Path) {
    if (-not (Test-Path -LiteralPath $p)) { Write-Host "Scan target missing: $p"; exit 1 }
    $full = (Resolve-Path -LiteralPath $p).Path
    $scanArgs = @('-Scan', '-ScanType', '3', '-File', $full)
    if ($ReportOnly) { $scanArgs += '-DisableRemediation' }
    $output = & $mp @scanArgs 2>&1
    $code = $LASTEXITCODE
    $output | Where-Object { "$_".Trim() -ne '' } | ForEach-Object { Write-Host "   $_" }
    switch ($code) {
        0 { Write-Host "CLEAN    $full" }
        2 { Write-Host "THREAT   $full"; $found++ }
        default { Write-Host "ERROR    $full (MpCmdRun exit $code)"; exit 1 }
    }
}
if ($found -gt 0) { exit 2 }
exit 0
