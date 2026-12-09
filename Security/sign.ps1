# ============================================================
#  PhoneLink Pro - Authenticode signing (SEC-02, v1.2.1 audit)
#
#  Certificate-agnostic and secret-free by design:
#    - NO password, thumbprint or path is ever stored in this file.
#    - Configuration comes exclusively from the environment:
#        PLP_SIGN_MODE        store | pfx | test  (unset/none => UNSIGNED)
#        PLP_SIGN_THUMBPRINT  cert thumbprint    (mode: store, CurrentUser\My)
#        PLP_SIGN_PFX_PATH    path to .pfx       (modes: pfx, test; keep OUTSIDE the repo)
#        PLP_SIGN_PFX_PASSWORD  password         (modes: pfx, test; env/CI secret only)
#        PLP_SIGN_TSA         RFC-3161 timestamp URL
#                             (default http://timestamp.digicert.com)
#    - mode "test" takes the throwaway, self-signed certificate that
#      new-test-signing-cert.ps1 creates. It proves the pipeline end to end
#      (sign, timestamp, embed, verify) without buying anything; Windows never
#      trusts it, so its outcome is reported separately (exit 3) and release.ps1
#      never marks such output releasable.
#    - The password is never echoed, never logged, never written to disk.
#    - Only FIRST-PARTY files may be passed in: PhoneLinkPro.exe,
#      PhoneLinkPro.dll, PhoneLinkPro-Setup*.exe, and uninst.e32.tmp (the
#      uninstaller stub Inno Setup hands to its SignTool hook). Third-party
#      binaries (engine, runtime) are never signed as if we authored them.
#
#  Every signature is SHA-256 with an RFC 3161 SHA-256 timestamp, and is
#  verified after signing: signed by the configured identity, timestamped, and
#  (store/pfx) trusted by Windows via `signtool verify /pa`.
#
#  Switches:
#    -VerifyOnly       verify already-signed files against the configured identity
#    -AsInnoSignTool   for ISCC's SignTool hook: success (trusted or test) => 0,
#                      anything else, including "no identity", => 1
#
#  Exit codes:  0 signed+verified (trusted) · 3 test-signed+verified (untrusted test cert)
#               2 unsigned (no identity configured) · 1 failure
# ============================================================
param(
    # Accepts a real array, or a single ';'-joined string (how release.ps1 passes the
    # list across the powershell.exe -File boundary, which cannot carry arrays).
    [Parameter(Mandatory = $true)][string[]]$Files,
    [switch]$Quiet,
    [switch]$VerifyOnly,
    [switch]$AsInnoSignTool
)

$ErrorActionPreference = 'Stop'
$Files = @($Files | ForEach-Object { $_ -split ';' } | Where-Object { $_ -ne '' } | ForEach-Object { $_.Trim('"') })

function Write-Info([string]$msg) { if (-not $Quiet) { Write-Host $msg } }
function Stop-Signing([string]$msg) { [Console]::Error.WriteLine("sign.ps1: $msg"); exit 1 }

# ---- first-party allowlist (never sign third-party binaries) ----
$allowed = @('PhoneLinkPro.exe', 'PhoneLinkPro.dll', 'uninst.e32.tmp')
foreach ($f in $Files) {
    $leaf = Split-Path $f -Leaf
    $isSetup = $leaf -like 'PhoneLinkPro-Setup*.exe'
    if (-not ($allowed -contains $leaf) -and -not $isSetup) { Stop-Signing "Refusing to sign non-first-party file: $leaf" }
    if (-not (Test-Path -LiteralPath $f)) { Stop-Signing "File not found: $f" }
}

# ---- signing identity from the environment ----
$mode = "$env:PLP_SIGN_MODE".Trim().ToLowerInvariant()
if ($mode -eq '' -or $mode -eq 'none') {
    if ($AsInnoSignTool) { Stop-Signing 'the installer asked for signing but no identity is configured (PLP_SIGN_MODE).' }
    Write-Info 'UNSIGNED: no signing identity configured (set PLP_SIGN_MODE=store|pfx|test).'
    exit 2
}

$tsa = "$env:PLP_SIGN_TSA"
if ($tsa -eq '') { $tsa = 'http://timestamp.digicert.com' }

# ---- locate signtool ----
$signtool = $null
$kitRoots = @("${env:ProgramFiles(x86)}\Windows Kits\10\bin", "$env:ProgramFiles\Windows Kits\10\bin")
foreach ($root in $kitRoots) {
    if (Test-Path $root) {
        $candidate = Get-ChildItem $root -Directory -Filter '10.*' |
            Sort-Object { [version]$_.Name } -Descending |
            ForEach-Object { Join-Path $_.FullName 'x64\signtool.exe' } |
            Where-Object { Test-Path $_ } |
            Select-Object -First 1
        if ($candidate) { $signtool = $candidate; break }
    }
}
if (-not $signtool) { Stop-Signing 'signtool.exe not found. Install the Windows 10/11 SDK.' }

# ---- identity: signtool arguments + the thumbprint every signature must carry ----
function Get-PfxThumbprint([string]$path) {
    $flags = [System.Security.Cryptography.X509Certificates.X509KeyStorageFlags]::EphemeralKeySet
    $password = if ("$env:PLP_SIGN_PFX_PASSWORD" -ne '') { $env:PLP_SIGN_PFX_PASSWORD } else { [string]$null }
    $cert = New-Object System.Security.Cryptography.X509Certificates.X509Certificate2($path, $password, $flags)
    try { return $cert.Thumbprint } finally { $cert.Dispose() }
}

$identityArgs = @()
$expectedThumbprint = $null
switch ($mode) {
    'store' {
        $thumb = "$env:PLP_SIGN_THUMBPRINT".Trim() -replace '\s', ''
        if ($thumb -eq '') { Stop-Signing 'PLP_SIGN_MODE=store requires PLP_SIGN_THUMBPRINT.' }
        $identityArgs = @('/sha1', $thumb, '/s', 'My')
        $expectedThumbprint = $thumb.ToUpperInvariant()
    }
    { $_ -in 'pfx', 'test' } {
        $pfx = "$env:PLP_SIGN_PFX_PATH"
        if ($pfx -eq '' -or -not (Test-Path -LiteralPath $pfx)) { Stop-Signing "PLP_SIGN_MODE=$mode requires a valid PLP_SIGN_PFX_PATH." }
        $identityArgs = @('/f', $pfx)
        if ("$env:PLP_SIGN_PFX_PASSWORD" -ne '') { $identityArgs += @('/p', $env:PLP_SIGN_PFX_PASSWORD) }
        try { $expectedThumbprint = (Get-PfxThumbprint $pfx).ToUpperInvariant() }
        catch { Stop-Signing "cannot read the certificate in PLP_SIGN_PFX_PATH ($($_.Exception.GetType().Name))." }
    }
    default { Stop-Signing "Unknown PLP_SIGN_MODE '$mode' (use store, pfx, test or unset)." }
}

# ---- sign ----
if (-not $VerifyOnly) {
    foreach ($f in $Files) {
        $leaf = Split-Path $f -Leaf
        Write-Info "Signing $leaf ..."
        # Argument array form: the command line is never composed into an echoed string,
        # so the password cannot leak through output.
        & $signtool sign @identityArgs /fd sha256 /tr $tsa /td sha256 $f | Out-Null
        if ($LASTEXITCODE -ne 0) { Stop-Signing "Signing failed for $leaf" }
    }
}

# ---- verify: our identity, timestamped, and trusted (or, in test mode, untrusted ONLY by its root) ----
function Test-OnlyUntrustedRoot($certificate) {
    $chain = New-Object System.Security.Cryptography.X509Certificates.X509Chain
    try {
        $chain.ChainPolicy.RevocationMode = [System.Security.Cryptography.X509Certificates.X509RevocationMode]::NoCheck
        $chain.ChainPolicy.VerificationFlags = [System.Security.Cryptography.X509Certificates.X509VerificationFlags]::AllowUnknownCertificateAuthority
        if (-not $chain.Build($certificate)) { return $false }
        foreach ($status in $chain.ChainStatus) {
            if ($status.Status -ne [System.Security.Cryptography.X509Certificates.X509ChainStatusFlags]::UntrustedRoot) { return $false }
        }
        return $true
    }
    finally { $chain.Dispose() }
}

foreach ($f in $Files) {
    $leaf = Split-Path $f -Leaf
    $sig = Get-AuthenticodeSignature -LiteralPath $f
    if ($sig.Status -eq 'NotSigned' -or -not $sig.SignerCertificate) { Stop-Signing "$leaf is not signed." }
    if ($sig.SignerCertificate.Thumbprint.ToUpperInvariant() -ne $expectedThumbprint) {
        Stop-Signing "$leaf is signed by a different certificate than the configured identity."
    }
    if (-not $sig.TimeStamperCertificate) { Stop-Signing "$leaf has no RFC 3161 timestamp (it would stop validating when the certificate expires)." }

    if ($mode -eq 'test') {
        # A self-signed test certificate can never chain to a trusted root. Accept exactly that
        # one reason and nothing else (a hash mismatch, for example, is still a failure).
        if ($sig.Status -ne 'UnknownError' -or -not (Test-OnlyUntrustedRoot $sig.SignerCertificate)) {
            Stop-Signing "$leaf failed verification: $($sig.Status)."
        }
        Write-Info "Verified  $leaf (TEST certificate: signature intact, untrusted by design)"
    }
    else {
        & $signtool verify /pa $f | Out-Null
        if ($LASTEXITCODE -ne 0 -or $sig.Status -ne 'Valid') { Stop-Signing "Signature verification failed for $leaf" }
        Write-Info "Verified  $leaf"
    }
}

if ($mode -eq 'test') {
    Write-Info 'All files TEST-signed and verified (untrusted test certificate: never for release).'
    if ($AsInnoSignTool) { exit 0 }
    exit 3
}
Write-Info 'All files signed and verified.'
exit 0
