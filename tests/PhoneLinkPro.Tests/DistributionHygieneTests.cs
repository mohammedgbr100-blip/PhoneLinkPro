using System.Text.RegularExpressions;
using System.Xml.Linq;
using Xunit;

namespace PhoneLinkPro.Tests;

/// <summary>
/// v1.2.1 security audit: what the shipped app and installer declare about themselves, and what
/// the build must never do. Microsoft's malware and unwanted-software criteria list obfuscation and
/// evasion as detection signals, and SmartScreen reputation rests on a stable, honest identity.
/// </summary>
public sealed class DistributionHygieneTests
{
    private const string RepoUrl = "https://github.com/mohammedgbr100-blip/PhoneLinkPro";

    [Fact] // the app never asks for elevation and never uses UI access
    public void AppManifest_RunsAsInvoker()
    {
        var manifest = XDocument.Parse(TestPaths.ReadRepoFile("app.manifest"));
        var level = Assert.Single(manifest.Descendants(), e => e.Name.LocalName == "requestedExecutionLevel");

        Assert.Equal("asInvoker", (string?)level.Attribute("level"));
        Assert.Equal("false", (string?)level.Attribute("uiAccess"));
    }

    [Fact] // Add/Remove Programs and the Setup file both point users to the real project
    public void Installer_DeclaresThePublisherAndSupportLinks()
    {
        var script = TestPaths.ReadRepoFile("installer", "PhoneLinkPro.iss");

        Assert.Contains($"#define MyAppUrl \"{RepoUrl}\"", script);
        Assert.Contains("AppPublisherURL={#MyAppUrl}", script);
        Assert.Contains("AppSupportURL={#MyAppUrl}/issues", script);
        Assert.Contains("AppUpdatesURL={#MyAppUrl}/releases", script);
        Assert.Contains("VersionInfoDescription={#MyAppName} Setup", script);
        Assert.Contains("VersionInfoProductName={#MyAppName}", script);
    }

    [Fact] // /SUPPRESSMSGBOXES does not suppress a plain [Code] MsgBox: a silent install would hang
    public void Installer_NeverBlocksASilentInstallWithADialog()
    {
        foreach (var file in new[] { "PhoneLinkPro.iss", "InstallerSwitches.iss" })
        {
            var script = TestPaths.ReadRepoFile("installer", file);
            Assert.DoesNotMatch(new Regex(@"(?<!Suppressible)MsgBox\s*\("), script);
        }
        Assert.Contains("SuppressibleMsgBox(", TestPaths.ReadRepoFile("installer", "PhoneLinkPro.iss"));
    }

    // Inno Setup 6.7 (the GitHub runner image) writes the uninstaller's messages to unins000.msg next
    // to unins000.exe/.dat; 6.4 does not. All are Setup's own files, removed again by the uninstaller.
    [Theory]
    [InlineData("unins000.exe", true)]
    [InlineData("unins000.dat", true)]
    [InlineData("unins000.msg", true)]
    [InlineData("UNINS001.MSG", true)]
    [InlineData("unins000.dll", false)]
    [InlineData(@"engine\unins000.msg", false)]
    [InlineData("unins.msg", false)]
    public void CleanInstallTest_AcceptsExactlyTheUninstallerFilesInnoSetupWrites(string relativePath, bool accepted)
    {
        var script = TestPaths.ReadRepoFile("installer", "test-clean-install.ps1");
        var pattern = Regex.Match(script, @"-notmatch '(\^unins[^']+)'").Groups[1].Value;
        Assert.NotEqual("", pattern);

        // PowerShell's -match is case-insensitive
        Assert.Equal(accepted, Regex.IsMatch(relativePath, pattern, RegexOptions.IgnoreCase));
    }

    [Fact] // obfuscators and packers are classic false-positive (and evasion) signals: never used
    public void Build_UsesNoObfuscatorOrPacker()
    {
        var buildFiles = new[]
        {
            TestPaths.ReadRepoFile("ScrcpyDeck.csproj"),
            TestPaths.ReadRepoFile("Directory.Build.props"),
            TestPaths.ReadRepoFile("release.ps1"),
            TestPaths.ReadRepoFile("installer", "PhoneLinkPro.iss"),
            TestPaths.ReadRepoFile(".github", "workflows", "ci.yml"),
        };
        var tools = new Regex(@"Confuser|Eazfuscator|\.NET Reactor|Dotfuscator|Babel|Obfuscar|\bUPX\b|Themida|VMProtect|Enigma", RegexOptions.IgnoreCase);

        foreach (var file in buildFiles) Assert.DoesNotMatch(tools, file);
        Assert.False(File.Exists(Path.Combine(TestPaths.RepoRoot(), "Security", "OBFUSCATION.md")),
            "Security\\OBFUSCATION.md recommended obfuscators; the policy now lives in DISTRIBUTION-SECURITY.md");
        Assert.Contains("ConfuserEx", TestPaths.ReadRepoFile("Security", "DISTRIBUTION-SECURITY.md"));
    }

    [Fact] // the installer is blocked from public distribution: CI builds and tests it, never uploads it
    public void Ci_UploadsTestResultsOnly()
    {
        var workflow = TestPaths.ReadRepoFile(".github", "workflows", "ci.yml");
        var uploads = Regex.Matches(workflow, @"uses:\s*actions/upload-artifact@\S+[\s\S]*?path:\s*(?<path>.+)");

        Assert.NotEmpty(uploads);
        foreach (Match upload in uploads)
            Assert.StartsWith("TestResults/", upload.Groups["path"].Value.Trim());
        Assert.DoesNotContain("action-gh-release", workflow);
        Assert.DoesNotContain("gh release", workflow);
    }
}
