using System.Text.RegularExpressions;
using System.Xml.Linq;
using ScrcpyDeck.Services;
using Xunit;

namespace PhoneLinkPro.Tests;

/// <summary>
/// v1.2.1 security audit: third-party engine files ship under their UPSTREAM names.
///
/// <para>Up to v1.2.0 the build renamed scrcpy.exe, adb.exe and scrcpy-server to
/// PhoneLink.Engine.exe, PhoneLink.Bridge.exe and core.dat ("identity hidden"). Hiding the
/// identity of a known tool, and giving an Android JAR a .dat extension, is exactly the
/// masquerading pattern antivirus heuristics look for, and it stops users and security tools
/// from recognising what is running. These tests keep the original names in every place that
/// decides what ships, and allow the legacy names only where an upgrade has to clean them up.</para>
/// </summary>
[Collection(GlobalStateCollection.Name)]
public sealed class UpstreamEngineIdentityTests
{
    private static readonly string[] LegacyNames = { "PhoneLink.Engine.exe", "PhoneLink.Bridge.exe", "core.dat" };

    [Fact]
    public void Generator_RequiresTheUpstreamCoreFiles()
    {
        Assert.Equal(new[] { "scrcpy.exe", "adb.exe", "scrcpy-server" }, EngineManifestGenerator.CoreFiles);
    }

    [Fact]
    public void TrackedManifest_ListsTheUpstreamNamesOnly()
    {
        var manifest = TestPaths.ReadRepoFile("Resources", "engine.manifest");

        Assert.Matches(new Regex(@"^[0-9a-f]{64} engine/scrcpy\.exe$", RegexOptions.Multiline), manifest);
        Assert.Matches(new Regex(@"^[0-9a-f]{64} engine/adb\.exe$", RegexOptions.Multiline), manifest);
        Assert.Matches(new Regex(@"^[0-9a-f]{64} engine/scrcpy-server$", RegexOptions.Multiline), manifest);
        foreach (var legacy in LegacyNames) Assert.DoesNotContain(legacy, manifest);
    }

    [Fact] // a DestinationFiles copy can rename; a DestinationFolder copy cannot
    public void BuildTargets_CopyEngineFilesWithoutRenamingThem()
    {
        var project = XDocument.Parse(TestPaths.ReadRepoFile("ScrcpyDeck.csproj"));
        var engineCopies = project.Descendants("Target")
            .Where(t => (string?)t.Attribute("Name") is "CopyEngineToBuild" or "CopyEngineToPublish")
            .SelectMany(t => t.Elements("Copy"))
            .ToList();

        Assert.Equal(2, engineCopies.Select(c => c.Parent).Distinct().Count());
        Assert.NotEmpty(engineCopies);
        foreach (var copy in engineCopies)
        {
            Assert.Null(copy.Attribute("DestinationFiles"));
            Assert.EndsWith("engine", ((string?)copy.Attribute("DestinationFolder") ?? "").TrimEnd('\\'));
        }

        var sources = string.Join(";", engineCopies.Select(c => (string?)c.Attribute("SourceFiles")));
        var items = string.Join(";", project.Descendants("EngineFile").Select(e => (string?)e.Attribute("Include")));
        foreach (var upstream in new[] { "scrcpy.exe", "adb.exe", "scrcpy-server" })
            Assert.Contains(@"..\scrcpy\" + upstream, sources + ";" + items);
    }

    [Fact] // an upgrade from v1.2.0 must not leave the renamed copies behind
    public void Installer_DeletesTheLegacyRenamedEngineFilesOnUpgrade()
    {
        var script = TestPaths.ReadRepoFile("installer", "PhoneLinkPro.iss");
        var section = Regex.Match(script, @"^\[InstallDelete\]\s*$(?<body>[\s\S]*?)^\[", RegexOptions.Multiline);
        Assert.True(section.Success, "the installer has no [InstallDelete] section");

        foreach (var legacy in LegacyNames)
            Assert.Contains($"Type: files; Name: \"{{app}}\\engine\\{legacy}\"", section.Groups["body"].Value);
    }

    [Fact] // legacy names survive only as upgrade clean-up, never as something that ships
    public void LegacyNames_AppearOnlyWhereAnUpgradeCleansThemUp()
    {
        var root = TestPaths.RepoRoot();
        var allowed = new HashSet<string>(StringComparer.OrdinalIgnoreCase)
        {
            Path.Combine("installer", "PhoneLinkPro.iss"),          // [InstallDelete] migration
            Path.Combine("Services", "AdbServerOwnership.cs"),      // a v1.2.0 bridge is still a candidate
            "README.md",                                            // changelog history
            Path.Combine("Security", "DISTRIBUTION-SECURITY.md"),   // the audit finding itself
            Path.Combine("installer", "test-clean-install.ps1"),    // plants a v1.2.0 layout to test the upgrade
        };
        var skippedDirs = new[] { ".git", "bin", "obj", "dist", "artifacts", "tests", ".vs" };
        var extensions = new[] { ".cs", ".xaml", ".csproj", ".props", ".targets", ".iss", ".ps1", ".bat", ".yml", ".md", ".txt", ".manifest", ".json" };

        var offenders = new List<string>();
        foreach (var file in Directory.EnumerateFiles(root, "*", SearchOption.AllDirectories))
        {
            var relative = Path.GetRelativePath(root, file);
            var firstSegment = relative.Split(Path.DirectorySeparatorChar)[0];
            if (skippedDirs.Contains(firstSegment, StringComparer.OrdinalIgnoreCase)) continue;
            if (!extensions.Contains(Path.GetExtension(file), StringComparer.OrdinalIgnoreCase)) continue;
            if (allowed.Contains(relative)) continue;

            var text = File.ReadAllText(file);
            foreach (var legacy in LegacyNames.Append("PhoneLink.Engine").Append("PhoneLink.Bridge"))
                if (text.Contains(legacy, StringComparison.OrdinalIgnoreCase)) offenders.Add($"{relative}: {legacy}");
        }

        Assert.True(offenders.Count == 0, "legacy engine names still ship in:\n" + string.Join("\n", offenders.Distinct()));
    }

    [Fact] // a server left by a v1.2.0 install lives at a different path: never ours to stop
    public void AdbOwnership_TreatsALegacyBridgeAsNotOurs()
    {
        var ours = @"C:\Users\u\AppData\Local\Programs\PhoneLink Pro\engine\adb.exe";
        var legacy = @"C:\Users\u\AppData\Local\Programs\PhoneLink Pro\engine\PhoneLink.Bridge.exe";

        var decision = AdbServerOwnership.Decide(ours, new[] { new AdbServerProcess(42, legacy) });

        Assert.Equal(AdbOwnershipDecision.NotOurs, decision);
    }
}
