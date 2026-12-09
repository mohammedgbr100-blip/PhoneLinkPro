using System.Diagnostics;
using System.Security.Cryptography;
using System.Text.Json;
using Xunit;

namespace PhoneLinkPro.Tests;

/// <summary>
/// v1.2.1 publication: what makes a build publicly releasable. Behavioural: every decision test
/// spawns Windows PowerShell, dot-sources the real ReleasePolicy.ps1 exactly as release.ps1 does,
/// and calls its functions. Never runs any build, publish or signing step.
///
/// Policy (publisher decisions of 2026-12-10):
/// - a TEST-signed build is never releasable;
/// - an unsigned build is releasable only with the explicit -AllowUnsignedRelease opt-in;
/// - nothing is releasable while a licensing blocker is open, and the Platform-Tools NOTICE only
///   clears its blocker when it is the exact, verified copy from the pinned package.
/// </summary>
public sealed class ReleasePolicyTests
{
    // SHA-256 of platform-tools_r36.0.0-win.zip!platform-tools/NOTICE.txt, written unmodified by
    // Security\fetch-platform-tools-notice.ps1 after it proved the package's adb files are the
    // shipped engine files.
    private const string NoticeSha256 = "b319ee2dc88f5d38b0921b0349bf6f7a1f7b30453ecef2180a74989503d7f704";
    private const long NoticeLength = 1089730;

    // ---------------------------------------------------------------- the decision table

    [Theory]
    [InlineData("trusted", false, 0, true, "")]
    [InlineData("trusted", true, 0, true, "")]
    [InlineData("trusted", false, 1, false, "-BLOCKED")]
    [InlineData("none", false, 0, false, "-UNSIGNED")]
    [InlineData("none", true, 0, true, "")]
    [InlineData("none", true, 1, false, "-BLOCKED")]
    [InlineData("none", false, 1, false, "-UNSIGNED")]
    [InlineData("test", false, 0, false, "-TESTSIGNED")]
    [InlineData("test", true, 0, false, "-TESTSIGNED")]
    [InlineData("test", true, 1, false, "-TESTSIGNED")]
    public void Decision_FollowsThePublishersPolicy(string signature, bool allowUnsigned, int blockers, bool releasable, string suffix)
    {
        var decision = RunPolicy(
            $"Get-ReleaseDecision -Signature '{signature}' -AllowUnsignedRelease ${allowUnsigned.ToString().ToLowerInvariant()} -BlockerCount {blockers}");

        Assert.Equal(releasable, decision.GetProperty("Releasable").GetBoolean());
        Assert.Equal(suffix, decision.GetProperty("Suffix").GetString());
        Assert.Equal(signature == "trusted", decision.GetProperty("Signed").GetBoolean());
        Assert.Equal(signature == "none" && allowUnsigned, decision.GetProperty("UnsignedApproved").GetBoolean());
    }

    [Fact] // an unknown signature state must not slip through as releasable
    public void Decision_RejectsAnUnknownSignatureState()
    {
        var (code, _) = RunPowerShell(
            $". '{PolicyPath()}'; Get-ReleaseDecision -Signature 'trusted-ish' -AllowUnsignedRelease $true -BlockerCount 0");
        Assert.NotEqual(0, code);
    }

    // ---------------------------------------------------------------- the Platform-Tools NOTICE

    [Fact]
    public void Blockers_MissingNotice_BlocksTheRelease()
    {
        var missing = Path.Combine(Path.GetTempPath(), "plp-policy-" + Guid.NewGuid().ToString("N"), "platform-tools-NOTICE.txt");
        var blockers = Blockers(missing);
        var blocker = Assert.Single(blockers);
        Assert.Contains("missing", blocker);
    }

    [Fact] // a truncated, edited or line-ending-converted copy is not Google's notice
    public void Blockers_ModifiedNotice_BlocksTheRelease()
    {
        var dir = Path.Combine(Path.GetTempPath(), "plp-policy-" + Guid.NewGuid().ToString("N"));
        Directory.CreateDirectory(dir);
        try
        {
            var original = File.ReadAllText(RepoNotice());
            var converted = Path.Combine(dir, "platform-tools-NOTICE.txt");
            File.WriteAllText(converted, original.Replace("\n", "\r\n"));

            var blocker = Assert.Single(Blockers(converted));
            Assert.Contains("not the verified copy", blocker);
        }
        finally
        {
            Directory.Delete(dir, recursive: true);
        }
    }

    [Fact]
    public void Blockers_TheVerifiedNotice_ClearsTheBlocker()
    {
        Assert.Empty(Blockers(RepoNotice()));
    }

    [Fact] // the committed file is byte-for-byte the one taken from the pinned package
    public void Notice_InTheRepository_IsTheVerifiedCopy()
    {
        var bytes = File.ReadAllBytes(RepoNotice());
        Assert.Equal(NoticeLength, bytes.LongLength);
        Assert.Equal(NoticeSha256, Convert.ToHexString(SHA256.HashData(bytes)).ToLowerInvariant());
    }

    [Fact] // core.autocrlf would otherwise rewrite it to CRLF on checkout and break the hash
    public void Notice_IsStoredByteExactByGit()
    {
        Assert.Contains("Licenses/platform-tools-NOTICE.txt -text", TestPaths.ReadRepoFile(".gitattributes"));
    }

    [Fact]
    public void Notice_HashIsRecordedWhereTheBlockerAndTheNoticesNeedIt()
    {
        Assert.Contains(NoticeSha256, TestPaths.ReadRepoFile("ReleasePolicy.ps1"));
        Assert.Contains(NoticeSha256, TestPaths.ReadRepoFile("THIRD-PARTY-NOTICES.txt"));
    }

    // ---------------------------------------------------------------- release.ps1 wiring

    [Fact]
    public void ReleaseScript_DecidesThroughThePolicy()
    {
        var script = TestPaths.ReadRepoFile("release.ps1");
        Assert.Contains("[switch]$AllowUnsignedRelease", script);
        Assert.Contains(". (Join-Path $PSScriptRoot 'ReleasePolicy.ps1')", script);
        Assert.Contains("$distributionBlockers = @(Get-DistributionBlockers -NoticePath 'Licenses\\platform-tools-NOTICE.txt')", script);
        Assert.Contains("$decision = Get-ReleaseDecision -Signature $signature -AllowUnsignedRelease $AllowUnsignedRelease.IsPresent -BlockerCount $distributionBlockers.Count", script);
        Assert.Contains("unsignedReleaseApproved = $decision.UnsignedApproved", script);
        Assert.DoesNotContain("$releasable = $signed -and", script);

        var decided = script.IndexOf("$decision = Get-ReleaseDecision", StringComparison.Ordinal);
        var firstName = script.IndexOf("PhoneLinkPro-Setup-v$version$suffix.exe", StringComparison.Ordinal);
        Assert.True(decided >= 0 && firstName > decided, "the decision must be made before any artifact is named");
    }

    // ---------------------------------------------------------------- harness

    private static string PolicyPath() => Path.Combine(TestPaths.RepoRoot(), "ReleasePolicy.ps1");

    private static string RepoNotice() => Path.Combine(TestPaths.RepoRoot(), "Licenses", "platform-tools-NOTICE.txt");

    private static string[] Blockers(string noticePath)
    {
        var (code, stdout) = RunPowerShell(
            $". '{PolicyPath()}'; ConvertTo-Json -Compress -InputObject @(Get-DistributionBlockers -NoticePath '{noticePath.Replace("'", "''")}')");
        Assert.Equal(0, code);
        using var doc = JsonDocument.Parse(stdout);
        return doc.RootElement.EnumerateArray().Select(e => e.GetString() ?? "").ToArray();
    }

    private static JsonElement RunPolicy(string call)
    {
        var (code, stdout) = RunPowerShell($". '{PolicyPath()}'; {call} | ConvertTo-Json -Compress");
        Assert.Equal(0, code);
        using var doc = JsonDocument.Parse(stdout);
        return doc.RootElement.Clone();
    }

    private static (int Code, string Stdout) RunPowerShell(string command)
    {
        Assert.True(File.Exists(PolicyPath()), $"policy script not found at '{PolicyPath()}'");
        var psi = new ProcessStartInfo("powershell.exe")
        {
            UseShellExecute = false,
            CreateNoWindow = true,
            RedirectStandardOutput = true,
            RedirectStandardError = true,
        }.WithOwnModulePath();
        psi.ArgumentList.Add("-NoProfile");
        psi.ArgumentList.Add("-NonInteractive");
        psi.ArgumentList.Add("-ExecutionPolicy");
        psi.ArgumentList.Add("Bypass");
        psi.ArgumentList.Add("-Command");
        psi.ArgumentList.Add("$ErrorActionPreference = 'Stop'; " + command);

        using var process = Process.Start(psi)!;
        var stdout = process.StandardOutput.ReadToEndAsync();
        var stderr = process.StandardError.ReadToEndAsync();
        var exited = process.WaitForExit(30_000);
        if (!exited) { try { process.Kill(entireProcessTree: true); } catch { } }
        Assert.True(exited, "policy subprocess did not exit within 30s");
        return (process.ExitCode, stdout.Result + (process.ExitCode == 0 ? "" : stderr.Result));
    }
}
