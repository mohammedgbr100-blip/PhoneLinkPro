using System.IO;

namespace ScrcpyDeck.Services;

/// <summary>Locates the bundled third-party engine binaries in the "engine" folder. They keep
/// their upstream names (scrcpy.exe, adb.exe, scrcpy-server) so users and security tools can
/// recognise exactly what is running; see Security\DISTRIBUTION-SECURITY.md.</summary>
public static class ToolLocator
{
    private const string EngineExe = "scrcpy.exe";    // mirroring engine (Genymobile scrcpy)
    private const string BridgeExe = "adb.exe";       // device bridge (Android SDK Platform-Tools)
    private const string ServerDat = "scrcpy-server"; // device-side server payload (scrcpy)

    private static string? _bridge;
    private static string? _engine;
    private static string? _server;

    public static string BaseDir => AppContext.BaseDirectory;

    public static string AdbPath => _bridge ??= Find(BridgeExe);
    public static string ScrcpyPath => _engine ??= Find(EngineExe);
    public static string ServerPath => _server ??= Find(ServerDat);

    public static bool AdbAvailable => File.Exists(AdbPath);
    public static bool ScrcpyAvailable => File.Exists(ScrcpyPath);

    /// <summary>Test/tool-mode-only override for <see cref="MissingEngineFiles"/>, so the Batch
    /// 4E settings snapshot can render a truthful "tools unavailable" state without deleting real
    /// engine files from a developer's build output. Null in production.</summary>
    internal static IReadOnlyList<string>? MissingFilesOverrideForTests;

    /// <summary>
    /// Files that must exist before a mirroring session can start: the engine itself, the
    /// device bridge it drives, and the device-side server payload it pushes.
    /// Returns the display names of whatever is missing (empty = ready to launch).
    /// </summary>
    public static IReadOnlyList<string> MissingEngineFiles()
    {
        if (MissingFilesOverrideForTests != null) return MissingFilesOverrideForTests;

        var missing = new List<string>();
        foreach (var (path, name) in new[]
                 {
                     (ScrcpyPath, EngineExe),
                     (AdbPath, BridgeExe),
                     (ServerPath, ServerDat),
                 })
        {
            if (!File.Exists(path)) missing.Add(name);
        }
        return missing;
    }

    private static string Find(string file)
    {
        var candidates = new[]
        {
            Path.Combine(BaseDir, "engine", file),
            Path.Combine(BaseDir, file),
        };
        foreach (var c in candidates)
        {
            var full = Path.GetFullPath(c);
            if (File.Exists(full)) return full;
        }
        return Path.Combine(BaseDir, "engine", file);
    }
}
