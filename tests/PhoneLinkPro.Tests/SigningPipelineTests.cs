using System.Diagnostics;
using System.Security.Cryptography.X509Certificates;
using System.Text.Json;
using System.Text.RegularExpressions;
using Xunit;

namespace PhoneLinkPro.Tests;

/// <summary>
/// v1.2.1 security audit: the Authenticode pipeline (Security\sign.ps1, the installer's SignTool
/// hook, release.ps1 ordering). These tests run offline: they never contact a timestamp server.
/// The networked round trip (sign with an ephemeral test certificate, timestamp, verify) runs in
/// CI and in release.ps1 whenever a signing identity is configured.
/// </summary>
public sealed class SigningPipelineTests : IDisposable
{
    private readonly string _dir = Path.Combine(Path.GetTempPath(), "plp-sign-test-" + Guid.NewGuid().ToString("N"));

    public SigningPipelineTests() => Directory.CreateDirectory(_dir);

    public void Dispose()
    {
        try { Directory.Delete(_dir, recursive: true); } catch { }
    }

    /// <summary>An unsigned first-party PE file (the app's own assembly) copied under <paramref name="name"/>.</summary>
    private string UnsignedCopy(string name)
    {
        var target = Path.Combine(_dir, name);
        File.Copy(Path.Combine(AppContext.BaseDirectory, "PhoneLinkPro.dll"), target);
        return target;
    }

    // ---------------------------------------------------------------- sign.ps1, offline behaviour

    [Fact]
    public async Task Unconfigured_ExitsUnsigned_AndLeavesTheFileUntouched()
    {
        var file = UnsignedCopy("PhoneLinkPro.dll");
        var before = await File.ReadAllBytesAsync(file);

        var (code, _) = await RunScriptAsync("sign.ps1", $"-Files \"{file}\"", new());

        Assert.Equal(2, code);
        Assert.Equal(before, await File.ReadAllBytesAsync(file));
    }

    [Fact] // Inno's hook must never let a build that asked for signing ship unsigned
    public async Task AsInnoSignTool_FailsClosed_WhenNoIdentityIsConfigured()
    {
        var file = UnsignedCopy("uninst.e32.tmp");

        var (code, _) = await RunScriptAsync("sign.ps1", $"-Files \"{file}\" -AsInnoSignTool", new());

        Assert.Equal(1, code);
    }

    [Theory] // third-party and runtime binaries are never signed as if we wrote them
    [InlineData("adb.exe")]
    [InlineData("scrcpy.exe")]
    [InlineData("SDL2.dll")]
    [InlineData("unins000.exe")]
    public async Task RefusesFilesThatAreNotFirstParty(string name)
    {
        var file = UnsignedCopy(name);

        var (code, output) = await RunScriptAsync("sign.ps1", $"-Files \"{file}\"",
            new() { ["PLP_SIGN_MODE"] = "test", ["PLP_SIGN_PFX_PATH"] = Path.Combine(_dir, "none.pfx") });

        Assert.Equal(1, code);
        Assert.Contains("Refusing to sign non-first-party file", output);
    }

    [Fact] // the uninstaller stub ISCC hands to its SignTool hook is ours to sign
    public async Task AcceptsTheInnoUninstallerStub()
    {
        var file = UnsignedCopy("uninst.e32.tmp");

        var (code, output) = await RunScriptAsync("sign.ps1", $"-Files \"{file}\"", new());

        Assert.Equal(2, code); // passed the allowlist, stopped only for lack of an identity
        Assert.DoesNotContain("Refusing", output);
    }

    [Fact]
    public async Task TestMode_RequiresAPfx()
    {
        var file = UnsignedCopy("PhoneLinkPro.exe");

        var (code, output) = await RunScriptAsync("sign.ps1", $"-Files \"{file}\"", new() { ["PLP_SIGN_MODE"] = "test" });

        Assert.Equal(1, code);
        Assert.Contains("PLP_SIGN_PFX_PATH", output);
    }

    [Fact]
    public async Task VerifyOnly_RejectsAnUnsignedFile()
    {
        var pfx = await NewTestCertificateAsync();
        var file = UnsignedCopy("PhoneLinkPro-Setup.exe");

        var (code, output) = await RunScriptAsync("sign.ps1", $"-Files \"{file}\" -VerifyOnly",
            new() { ["PLP_SIGN_MODE"] = "test", ["PLP_SIGN_PFX_PATH"] = pfx.PfxPath });

        Assert.Equal(1, code);
        Assert.Contains("not signed", output);
    }

    // ---------------------------------------------------------------- ephemeral test certificate

    [Fact] // no purchase, no trust change: an in-memory, one-day, self-signed code-signing cert
    public async Task TestCertificate_IsAnUntrustedOneDayCodeSigningPfx_AndTouchesNoStore()
    {
        var pfx = await NewTestCertificateAsync();

        using var cert = X509CertificateLoader.LoadPkcs12FromFile(pfx.PfxPath, null, X509KeyStorageFlags.EphemeralKeySet);
        Assert.Equal(pfx.Thumbprint, cert.Thumbprint);
        Assert.Contains("TEST SIGNING ONLY", cert.Subject);
        Assert.Equal(cert.Subject, cert.Issuer);
        Assert.True(cert.NotAfter <= DateTime.Now.AddDays(1).AddMinutes(1));
        var eku = Assert.Single(cert.Extensions.OfType<X509EnhancedKeyUsageExtension>());
        Assert.Contains(eku.EnhancedKeyUsages.Cast<System.Security.Cryptography.Oid>(), o => o.Value == "1.3.6.1.5.5.7.3.3");

        foreach (var (name, location) in new[] { (StoreName.My, StoreLocation.CurrentUser), (StoreName.Root, StoreLocation.CurrentUser) })
        {
            using var store = new X509Store(name, location);
            store.Open(OpenFlags.ReadOnly);
            Assert.Empty(store.Certificates.Find(X509FindType.FindByThumbprint, pfx.Thumbprint, validOnly: false));
        }
    }

    // ---------------------------------------------------------------- installer + release wiring

    [Fact] // ISCC signs the uninstaller stub and Setup itself through sign.ps1 when signing is on
    public void Installer_SignsSetupAndUninstaller_ThroughTheHook()
    {
        var script = TestPaths.ReadRepoFile("installer", "PhoneLinkPro.iss");
        var block = Regex.Match(script, @"^#ifdef PlpSign\s*$(?<body>[\s\S]*?)^#endif", RegexOptions.Multiline);
        Assert.True(block.Success, "the [Setup] signing block is missing");
        Assert.Contains("SignTool=plpsign", block.Groups["body"].Value);
        Assert.Contains("SignedUninstaller=yes", block.Groups["body"].Value);

        var builder = TestPaths.ReadRepoFile("installer", "build-installer.ps1");
        Assert.Contains("/DPlpSign", builder);
        Assert.Contains("/Splpsign=", builder);
        Assert.Contains("-AsInnoSignTool", builder);
    }

    [Fact] // the installer must package SIGNED app binaries, so they are signed before ISCC runs
    public void Release_SignsFirstPartyBinariesBeforeBuildingTheInstaller_ThenVerifiesIt()
    {
        var script = TestPaths.ReadRepoFile("release.ps1");
        var signBinaries = script.IndexOf("Step 'Signing first-party binaries'", StringComparison.Ordinal);
        var installer = script.IndexOf("Step 'Installer (Inno Setup)'", StringComparison.Ordinal);
        var verify = script.IndexOf("-VerifyOnly", StringComparison.Ordinal);

        Assert.True(signBinaries >= 0, "release.ps1 has no first-party signing step");
        Assert.True(installer > signBinaries, "binaries must be signed before the installer packages them");
        Assert.True(verify > installer, "the installer's signature must be verified after it is built");
        Assert.Contains("installer\\build-installer.ps1", script);
        Assert.Contains("-TESTSIGNED", TestPaths.ReadRepoFile("ReleasePolicy.ps1")); // naming rules live in the policy
    }

    // ---------------------------------------------------------------- helpers

    private sealed record TestCertificate(string PfxPath, string Thumbprint);

    private async Task<TestCertificate> NewTestCertificateAsync()
    {
        var (code, output) = await RunScriptAsync("new-test-signing-cert.ps1", $"-OutDir \"{Path.Combine(_dir, "cert")}\"", new());
        Assert.True(code == 0, output);
        var json = JsonDocument.Parse(output.Trim().Split('\n').Last()).RootElement;
        return new TestCertificate(json.GetProperty("PfxPath").GetString()!, json.GetProperty("Thumbprint").GetString()!);
    }

    /// <summary>Runs a Security\ script in Windows PowerShell with ONLY the given PLP_SIGN_* values set.</summary>
    private static async Task<(int Code, string Output)> RunScriptAsync(
        string script, string arguments, Dictionary<string, string> signingEnvironment)
    {
        var path = Path.Combine(TestPaths.RepoRoot(), "Security", script);
        var psi = new ProcessStartInfo("powershell.exe",
            $"-NoProfile -NonInteractive -ExecutionPolicy Bypass -File \"{path}\" {arguments}")
        {
            UseShellExecute = false,
            RedirectStandardOutput = true,
            RedirectStandardError = true,
            CreateNoWindow = true,
        }.WithOwnModulePath();
        foreach (var key in psi.Environment.Keys.Where(k => k.StartsWith("PLP_", StringComparison.OrdinalIgnoreCase)).ToList())
            psi.Environment.Remove(key);
        foreach (var (key, value) in signingEnvironment) psi.Environment[key] = value;

        using var p = Process.Start(psi)!;
        var stdout = p.StandardOutput.ReadToEndAsync();
        var stderr = p.StandardError.ReadToEndAsync();
        using var timeout = new CancellationTokenSource(TimeSpan.FromSeconds(60));
        await p.WaitForExitAsync(timeout.Token);
        return (p.ExitCode, await stdout + await stderr);
    }
}
