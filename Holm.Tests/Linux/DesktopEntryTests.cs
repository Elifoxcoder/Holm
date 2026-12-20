using System;
using System.IO;
using Holm.Platform.Linux;

namespace Holm.Tests.Linux;

/// <summary>Tests for Linux XDG desktop entry & icon registration.</summary>
public class DesktopEntryTests : IDisposable
{
    readonly string _dataHome = Path.Combine(Path.GetTempPath(), "holm-desktop-" + Guid.NewGuid().ToString("N"));

    public void Dispose()
    {
        try { Directory.Delete(_dataHome, true); } catch { }
    }

    [Fact]
    public void Desktop_entry_contains_expected_fields_without_NoDisplay()
    {
        string entry = LinuxDesktopEntry.Entry(new[] { "/opt/HolyNotch/HolyNotch" });
        Assert.Contains("[Desktop Entry]", entry);
        Assert.Contains("Type=Application\n", entry);
        Assert.Contains("Name=HolyNotch\n", entry);
        Assert.Contains("GenericName=Desktop Notch\n", entry);
        Assert.Contains("Comment=The notch at the top of the screen\n", entry);
        Assert.Contains("Exec=\"/opt/HolyNotch/HolyNotch\"\n", entry);
        Assert.Contains("Icon=holynotch\n", entry);
        Assert.Contains("Terminal=false\n", entry);
        Assert.Contains("Categories=Utility;\n", entry);
        Assert.Contains("StartupWMClass=HolyNotch\n", entry);
        Assert.DoesNotContain("NoDisplay=true", entry);
    }

    [Fact]
    public void Desktop_entry_escapes_command_arguments()
    {
        string entry = LinuxDesktopEntry.Entry(new[] { "/home/user/My Apps/HolyNotch", "a\"b$c%d" });
        Assert.Contains("Exec=\"/home/user/My Apps/HolyNotch\" \"a\\\"b\\$c%%d\"\n", entry);
    }

    [Fact]
    public void Registration_is_idempotent_and_updates_when_binary_moves()
    {
        byte[] icon = new byte[] { 0x89, 0x50, 0x4E, 0x47, 1, 2, 3, 4 };
        string[] firstCmd = { "/opt/v1/HolyNotch" };

        Assert.True(LinuxDesktopEntry.EnsureRegistered(_dataHome, firstCmd, icon));
        string desktopPath = LinuxDesktopEntry.DesktopFilePath(_dataHome);
        string iconPath = LinuxDesktopEntry.IconPath(_dataHome);
        Assert.True(File.Exists(desktopPath));
        Assert.True(File.Exists(iconPath));
        Assert.Equal(icon, File.ReadAllBytes(iconPath));
        Assert.Contains("Exec=\"/opt/v1/HolyNotch\"\n", File.ReadAllText(desktopPath));

        // Second call with identical command and icon performs no write.
        DateTime stamp = new(2025, 1, 1, 0, 0, 0, DateTimeKind.Utc);
        File.SetLastWriteTimeUtc(desktopPath, stamp);
        File.SetLastWriteTimeUtc(iconPath, stamp);
        Assert.False(LinuxDesktopEntry.EnsureRegistered(_dataHome, firstCmd, icon));
        Assert.Equal(stamp, File.GetLastWriteTimeUtc(desktopPath));
        Assert.Equal(stamp, File.GetLastWriteTimeUtc(iconPath));

        // Moving the binary updates Exec= cleanly without rewriting unchanged icon.
        string[] movedCmd = { "/usr/local/bin/HolyNotch" };
        Assert.True(LinuxDesktopEntry.EnsureRegistered(_dataHome, movedCmd, icon));
        Assert.Contains("Exec=\"/usr/local/bin/HolyNotch\"\n", File.ReadAllText(desktopPath));
        Assert.Equal(stamp, File.GetLastWriteTimeUtc(iconPath));
    }

    [Fact]
    public void Registration_skips_dotnet_testhost_and_readonly_runs()
    {
        Assert.False(LinuxDesktopEntry.ShouldRegisterCommand(Array.Empty<string>()));
        Assert.False(LinuxDesktopEntry.ShouldRegisterCommand(new[] { "/usr/bin/dotnet", "Holm.App.dll" }));
        Assert.False(LinuxDesktopEntry.ShouldRegisterCommand(new[] { "/tmp/testhost.dll" }));
        Assert.False(LinuxDesktopEntry.ShouldRegisterCommand(new[] { "/tmp/testhost.x64" }));
        Assert.True(LinuxDesktopEntry.ShouldRegisterCommand(new[] { "/opt/HolyNotch/HolyNotch" }));

        Assert.False(LinuxDesktopEntry.EnsureRegistered(_dataHome, new[] { "/usr/bin/dotnet", "Holm.App.dll" }));
        Assert.False(LinuxDesktopEntry.EnsureRegistered(_dataHome, new[] { "/tmp/testhost" }));
        Assert.False(LinuxDesktopEntry.EnsureRegistered(_dataHome, new[] { "/opt/HolyNotch/HolyNotch" }, readOnly: true));
        Assert.False(File.Exists(LinuxDesktopEntry.DesktopFilePath(_dataHome)));
    }

    [Fact]
    public void Registration_refuses_symlinks_for_file_and_parent_directory()
    {
        if (OperatingSystem.IsWindows()) return;

        string target = Path.Combine(_dataHome, "target.txt");
        Directory.CreateDirectory(_dataHome);
        File.WriteAllText(target, "keep");

        string appsDir = Path.Combine(_dataHome, "applications");
        Directory.CreateDirectory(appsDir);
        string desktopPath = LinuxDesktopEntry.DesktopFilePath(_dataHome);
        File.CreateSymbolicLink(desktopPath, target);

        Assert.False(LinuxDesktopEntry.EnsureRegistered(_dataHome, new[] { "/opt/HolyNotch/HolyNotch" }));
        Assert.Equal("keep", File.ReadAllText(target));

        // Also refuse a symlinked applications directory.
        File.Delete(desktopPath);
        Directory.Delete(appsDir);
        string realDir = Path.Combine(_dataHome, "real-dir");
        Directory.CreateDirectory(realDir);
        Directory.CreateSymbolicLink(appsDir, realDir);

        Assert.False(LinuxDesktopEntry.EnsureRegistered(_dataHome, new[] { "/opt/HolyNotch/HolyNotch" }));
        Assert.False(File.Exists(Path.Combine(realDir, LinuxDesktopEntry.DesktopFileName)));
    }
}
