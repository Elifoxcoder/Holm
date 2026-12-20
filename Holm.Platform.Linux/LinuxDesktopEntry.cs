using System;
using System.IO;
using System.Text;
using Holm.Platform;
using WinNotch;

namespace Holm.Platform.Linux;

/// <summary>
/// Registers HolyNotch in the user's XDG application menu (<c>$XDG_DATA_HOME/applications/holynotch.desktop</c>)
/// and installs its desktop icon idempotently on startup, skipping test hosts and read-only runs.
/// </summary>
public static class LinuxDesktopEntry
{
    internal const string DesktopFileName = "holynotch.desktop";
    internal const string IconFileName = "holynotch.png";
    internal const string IconSizeDir = "512x512";

    /// <summary>Ensures the desktop entry and optional PNG icon exist and match the current executable.</summary>
    public static void EnsureRegistered(byte[]? iconBytes = null)
        => EnsureRegistered(DefaultDataHome(), AppCommand.Current(), iconBytes, readOnly: AppSettings.ReadOnly);

    internal static bool EnsureRegistered(string dataHome, string[]? command, byte[]? iconBytes = null, bool readOnly = false)
    {
        try
        {
            if (readOnly || !ShouldRegisterCommand(command)) return false;
            if (string.IsNullOrWhiteSpace(dataHome) || SecurityGuards.IsLink(dataHome)) return false;

            bool changed = false;
            if (iconBytes is { Length: > 0 })
                changed |= WriteIfChanged(IconPath(dataHome), iconBytes);

            string entry = Entry(command!);
            changed |= WriteIfChanged(DesktopFilePath(dataHome), Encoding.UTF8.GetBytes(entry));
            return changed;
        }
        catch
        {
            return false;
        }
    }

    internal static string DefaultDataHome()
        => Environment.GetEnvironmentVariable("XDG_DATA_HOME") is { Length: > 0 } dataHome
            ? dataHome
            : Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.UserProfile), ".local", "share");

    internal static string DesktopFilePath(string dataHome)
        => Path.Combine(dataHome, "applications", DesktopFileName);

    internal static string IconPath(string dataHome)
        => Path.Combine(dataHome, "icons", "hicolor", IconSizeDir, "apps", IconFileName);

    /// <summary>Skips empty commands, <c>dotnet</c> host runs, and <c>testhost</c> unit test runners.</summary>
    internal static bool ShouldRegisterCommand(string[]? command)
    {
        if (command == null || command.Length == 0 || string.IsNullOrWhiteSpace(command[0])) return false;
        string exeName = Path.GetFileNameWithoutExtension(command[0]);
        if (string.IsNullOrEmpty(exeName)) return false;
        if (exeName.Equals("dotnet", StringComparison.OrdinalIgnoreCase)) return false;
        if (exeName.StartsWith("testhost", StringComparison.OrdinalIgnoreCase)) return false;
        return true;
    }

    internal static string Entry(string[] command) => string.Join("\n",
        "[Desktop Entry]",
        "Type=Application",
        "Name=HolyNotch",
        "GenericName=Desktop Notch",
        "Comment=The notch at the top of the screen",
        "Exec=" + LinuxAutostartPlatform.Exec(command),
        "Icon=holynotch",
        "Terminal=false",
        "Categories=Utility;",
        "StartupWMClass=HolyNotch",
        "");

    static bool WriteIfChanged(string path, byte[] bytes)
    {
        if (HasSymlinkInChain(path)) return false;
        if (Directory.Exists(path)) return false;
        if (File.Exists(path))
        {
            byte[] existing = File.ReadAllBytes(path);
            if (existing.AsSpan().SequenceEqual(bytes)) return false;
        }
        SecurityGuards.WritePrivateFile(path, bytes);
        return true;
    }

    static bool HasSymlinkInChain(string filePath)
    {
        if (SecurityGuards.IsLink(filePath)) return true;
        string? dir = Path.GetDirectoryName(filePath);
        while (!string.IsNullOrEmpty(dir))
        {
            if (SecurityGuards.IsLink(dir)) return true;
            string? parent = Path.GetDirectoryName(dir);
            if (parent == dir) break;
            dir = parent;
        }
        return false;
    }
}
