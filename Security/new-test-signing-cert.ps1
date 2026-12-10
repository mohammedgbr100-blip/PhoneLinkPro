# ============================================================
#  PhoneLink Pro - ephemeral TEST code-signing certificate
#
#  Exercises the signing pipeline (sign.ps1 PLP_SIGN_MODE=test, the installer's
#  SignTool hook, signature checks in the clean-install test) WITHOUT buying a
#  certificate and WITHOUT changing any certificate store or trust setting:
#    - the key pair is generated in memory (.NET CertificateRequest);
#    - only a .pfx is written, to -OutDir (use a temporary folder);
#    - the certificate is self-signed, so Windows never trusts it, and it expires
#      after one day. It can never remove a SmartScreen warning, and release.ps1
#      labels anything signed with it -TESTSIGNED / NOT FOR PUBLIC RELEASE.
#
#  Usage:
#    $t = powershell -NoProfile -File Security\new-test-signing-cert.ps1 -OutDir $env:TEMP\plp-test-sign
#    # prints the .pfx path and the thumbprint as JSON: {"PfxPath": ..., "Thumbprint": ...}
#  Then: PLP_SIGN_MODE=test, PLP_SIGN_PFX_PATH=<PfxPath>.
# ============================================================
param(
    [Parameter(Mandatory = $true)][string]$OutDir
)

$ErrorActionPreference = 'Stop'

New-Item -ItemType Directory -Force -Path $OutDir | Out-Null
$pfxPath = Join-Path (Resolve-Path $OutDir).Path 'plp-test-signing.pfx'

$rsa = [System.Security.Cryptography.RSA]::Create(3072)
try {
    $subject = New-Object System.Security.Cryptography.X509Certificates.X500DistinguishedName(
        'CN=PhoneLink Pro TEST SIGNING ONLY - NOT TRUSTED, O=PhoneLink Pro test pipeline')
    $request = New-Object System.Security.Cryptography.X509Certificates.CertificateRequest(
        $subject, $rsa,
        [System.Security.Cryptography.HashAlgorithmName]::SHA256,
        [System.Security.Cryptography.RSASignaturePadding]::Pkcs1)

    $request.CertificateExtensions.Add(
        (New-Object System.Security.Cryptography.X509Certificates.X509BasicConstraintsExtension($false, $false, 0, $true)))
    $request.CertificateExtensions.Add(
        (New-Object System.Security.Cryptography.X509Certificates.X509KeyUsageExtension(
            [System.Security.Cryptography.X509Certificates.X509KeyUsageFlags]::DigitalSignature, $true)))
    $ekus = New-Object System.Security.Cryptography.OidCollection
    [void]$ekus.Add((New-Object System.Security.Cryptography.Oid('1.3.6.1.5.5.7.3.3', 'Code Signing')))
    $request.CertificateExtensions.Add(
        (New-Object System.Security.Cryptography.X509Certificates.X509EnhancedKeyUsageExtension($ekus, $true)))

    $now = [DateTimeOffset]::UtcNow
    $cert = $request.CreateSelfSigned($now.AddMinutes(-5), $now.AddDays(1))
    try {
        # No password: the file is a throwaway in a temporary folder and protects nothing.
        [IO.File]::WriteAllBytes($pfxPath, $cert.Export([System.Security.Cryptography.X509Certificates.X509ContentType]::Pfx))
        [pscustomobject]@{ PfxPath = $pfxPath; Thumbprint = $cert.Thumbprint } | ConvertTo-Json -Compress
    }
    finally { $cert.Dispose() }
}
finally { $rsa.Dispose() }
