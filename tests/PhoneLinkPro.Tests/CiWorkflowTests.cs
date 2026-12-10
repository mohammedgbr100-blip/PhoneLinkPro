using System.Text.RegularExpressions;
using Xunit;

namespace PhoneLinkPro.Tests;

/// <summary>
/// Public-release audit: GitHub-hosted CI is deliberately deferred until the repository is
/// public (the private-repository Actions minutes are exhausted). These source checks keep
/// .github/workflows/ci.yml in its reviewed state: it can never run a job on a private (or
/// internal) repository, the first public run can be started by hand, it uses the standard
/// GitHub-hosted Windows runner (not a paid larger runner), it verifies the downloaded scrcpy
/// archive AND every extracted engine file before building, and its actions are pinned.
/// </summary>
public sealed class CiWorkflowTests
{
    private static string Workflow() => TestPaths.ReadRepoFile(".github", "workflows", "ci.yml");

    [Fact]
    public void Workflow_CanBeStartedManually()
    {
        Assert.Matches(new Regex(@"^on:\s*$[\s\S]*^\s{2}workflow_dispatch:\s*$", RegexOptions.Multiline), Workflow());
    }

    [Fact] // a private or internal repository never gets a job, whatever the trigger
    public void Job_RunsOnlyWhenTheRepositoryIsPublic()
    {
        var workflow = Workflow();
        Assert.Contains("if: github.event.repository.visibility == 'public'", workflow);
        // the guard sits on the (only) job, before any step
        var job = workflow.IndexOf("  build-test:", StringComparison.Ordinal);
        var guard = workflow.IndexOf("if: github.event.repository.visibility == 'public'", StringComparison.Ordinal);
        var steps = workflow.IndexOf("    steps:", StringComparison.Ordinal);
        Assert.True(job >= 0 && guard > job && steps > guard, "the visibility guard must be on the job, before its steps");
        Assert.Equal(1, Regex.Matches(workflow, @"^\s{2}[A-Za-z0-9_-]+:\s*$", RegexOptions.Multiline)
            .Count(m => workflow.IndexOf("jobs:", StringComparison.Ordinal) < m.Index));
    }

    [Fact] // standard GitHub-hosted runner, not a larger (paid) runner label or runner group
    public void Job_UsesTheStandardHostedWindowsRunner()
    {
        var workflow = Workflow();
        var runsOn = Regex.Matches(workflow, @"^\s+runs-on:\s*(.+)$", RegexOptions.Multiline);
        Assert.Single(runsOn);
        // A plain label (no runner-group mapping, no larger-runner label such as *-8-cores).
        Assert.Equal("windows-latest", runsOn[0].Groups[1].Value.Trim());
        Assert.DoesNotMatch(@"\d+-cores?", workflow);
    }

    [Fact] // the pinned archive hash is the one the README tells people to check
    public void Workflow_VerifiesTheArchiveAgainstTheDocumentedHash()
    {
        var workflow = Workflow();
        var readme = TestPaths.ReadRepoFile("README.md");
        var pinned = Regex.Match(workflow, @"SCRCPY_ZIP_SHA256:\s*([0-9a-f]{64})").Groups[1].Value;
        Assert.Equal(64, pinned.Length);
        Assert.Contains(pinned.ToUpperInvariant(), readme);
        Assert.Contains("throw \"scrcpy zip SHA-256 mismatch", workflow);
    }

    [Fact] // every extracted engine file is checked against the manifest before the build
    public void Workflow_VerifiesEveryExtractedEngineFileBeforeBuilding()
    {
        var workflow = Workflow();
        var verify = workflow.IndexOf("name: Verify extracted engine files against Resources/engine.manifest", StringComparison.Ordinal);
        var build = workflow.IndexOf("name: Build (Release, warnings as errors)", StringComparison.Ordinal);
        Assert.True(verify >= 0, "the engine-file verification step is missing");
        Assert.True(build > verify, "engine files must be verified before the build copies them");
        // Engine files ship under their upstream names: engine/<name> is checked against <name>.
        Assert.DoesNotContain("$renamed", workflow);
        Assert.Contains("$name = $path.Substring('engine/'.Length)", workflow);
        Assert.Contains("UNLISTED", workflow); // a DLL the build would copy but the manifest lacks
        Assert.Contains("throw \"$failed engine file(s) failed verification\"", workflow);
    }

    [Fact] // third-party actions are pinned to full commit SHAs
    public void Actions_ArePinnedToCommitShas()
    {
        var uses = Regex.Matches(Workflow(), @"uses:\s*(\S+)");
        Assert.NotEmpty(uses);
        foreach (Match u in uses)
            Assert.Matches(@"^[\w.-]+/[\w.-]+@[0-9a-f]{40}$", u.Groups[1].Value);
    }

    [Fact] // v1.2.1 audit: every run builds the real installer, signs it end to end with a throwaway
           // test certificate, scans it with Defender and installs/upgrades/uninstalls it on the
           // fresh runner VM — in that order, after the integrity-gated publish
    public void Workflow_SignsScansAndCleanInstallsTheInstaller()
    {
        var workflow = Workflow();
        var order = new[]
        {
            "name: Publish (engine integrity gate)",
            "name: Locate and verify Inno Setup",
            "name: Installer switch tests",
            "name: Create an ephemeral TEST signing certificate",
            "name: Sign the app binaries (test certificate)",
            "name: Build the installer (Setup and uninstaller signed by ISCC)",
            "name: Scan with Microsoft Defender",
            "name: Clean install, upgrade and uninstall",
        };
        var positions = order.Select(step => workflow.IndexOf(step, StringComparison.Ordinal)).ToArray();
        for (var i = 0; i < order.Length; i++)
        {
            Assert.True(positions[i] >= 0, $"missing step: {order[i]}");
            if (i > 0) Assert.True(positions[i] > positions[i - 1], $"out of order: {order[i]}");
        }

        Assert.Contains("Security\\new-test-signing-cert.ps1", workflow);
        Assert.Contains("installer\\build-installer.ps1", workflow);
        Assert.Contains("Security\\scan-with-defender.ps1", workflow);
        Assert.Contains("installer\\test-clean-install.ps1", workflow);
        Assert.Contains("-Signature test", workflow);
        Assert.Contains("-DefenderScan", workflow);
    }

    [Fact] // the compiler that builds the installer must be the genuine, signed Inno Setup
    public void Workflow_VerifiesTheInnoSetupCompilerSignature()
    {
        var workflow = Workflow();
        var step = workflow.Substring(workflow.IndexOf("name: Locate and verify Inno Setup", StringComparison.Ordinal));
        step = step.Substring(0, step.IndexOf("- name:", 10, StringComparison.Ordinal));
        Assert.Contains("Get-AuthenticodeSignature", step);
        Assert.Contains("-ne 'Valid'", step);
    }

    [Fact] // test signing needs no secret at all; real signing identities are never wired into CI here
    public void Workflow_UsesNoSecrets()
    {
        Assert.DoesNotContain("secrets.", Workflow());
    }

    [Fact]
    public void Workflow_HasReadOnlyTokenAndATimeout()
    {
        var workflow = Workflow();
        Assert.Matches(new Regex(@"^permissions:\s*\n\s+contents:\s*read\s*$", RegexOptions.Multiline), workflow);
        Assert.Matches(@"timeout-minutes:\s*\d+", workflow);
    }
}
