using System.Buffers.Binary;
using System.Formats.Tar;
using System.IO.Compression;
using System.Net;
using System.Net.Http;
using System.Text;
using WinNotch.Updates;

namespace WinNotch.Tests;

/// <summary>Cross-platform tests for Linux x64 asset naming, server metadata parsing, safe tar.gz extraction, and atomic replacement.</summary>
public class LinuxUpdateTests : IDisposable
{
    const string Sha = "a3f1c2d4e5b60718293a4b5c6d7e8f90a1b2c3d4e5f60718293a4b5c6d7e8f90";
    readonly string _tempDir = Path.Combine(Path.GetTempPath(), "holynotch-linux-update-tests-" + Guid.NewGuid().ToString("N"));

    public LinuxUpdateTests() => Directory.CreateDirectory(_tempDir);

    public void Dispose()
    {
        try { if (Directory.Exists(_tempDir)) Directory.Delete(_tempDir, recursive: true); } catch { }
    }

    sealed class FakeHandler(Func<HttpRequestMessage, HttpResponseMessage> answer) : HttpMessageHandler
    {
        protected override Task<HttpResponseMessage> SendAsync(HttpRequestMessage request, CancellationToken ct)
            => Task.FromResult(answer(request));
    }

    static HttpResponseMessage Json(string json)
        => new(HttpStatusCode.OK) { Content = new StringContent(json, Encoding.UTF8, "application/json") };

    static byte[] FakeElfX64(int totalLength = 64)
    {
        var bytes = new byte[Math.Max(20, totalLength)];
        bytes[0] = 0x7F;
        bytes[1] = (byte)'E';
        bytes[2] = (byte)'L';
        bytes[3] = (byte)'F';
        bytes[4] = 2; // ELFCLASS64
        bytes[5] = 1; // ELFDATA2LSB
        BinaryPrimitives.WriteUInt16LittleEndian(bytes.AsSpan(18, 2), 0x3E); // EM_X86_64
        return bytes;
    }

    string WriteTarGz(string fileName, Action<TarWriter> populate)
    {
        string path = Path.Combine(_tempDir, fileName);
        using var file = File.Create(path);
        using var gzip = new GZipStream(file, CompressionLevel.Fastest);
        using var writer = new TarWriter(gzip, TarEntryFormat.Pax);
        populate(writer);
        return path;
    }

    static void AddRegularFile(TarWriter writer, string name, byte[] data)
    {
        var entry = new PaxTarEntry(TarEntryType.RegularFile, name)
        {
            DataStream = new MemoryStream(data),
        };
        writer.WriteEntry(entry);
    }

    [Theory]
    [InlineData("v2.10.3", true, "HolyNotch-2.10.3-linux-x64.tar.gz")]
    [InlineData("2.10.3", true, "HolyNotch-2.10.3-linux-x64.tar.gz")]
    [InlineData("v2.10.3", false, "HolyNotch-2.10.3-win-x64.zip")]
    [InlineData("2.10.3", false, "HolyNotch-2.10.3-win-x64.zip")]
    public void AssetName_matches_platform(string tag, bool linux, string expected)
    {
        Assert.Equal(expected, UpdateService.AssetName(tag, linux));
    }

    [Fact]
    public async Task CheckServerAsync_parses_linux_object_on_both_platforms()
    {
        var payload = $$"""
            {
              "version": "2.10.3",
              "file": "HolyNotch-2.10.3-win-x64.zip",
              "size": 1234,
              "sha256": "{{Sha}}",
              "linux": {
                "file": "HolyNotch-2.10.3-linux-x64.tar.gz",
                "size": 5678,
                "sha256": "{{Sha}}"
              }
            }
            """;
        var handler = new FakeHandler(_ => Json(payload));
        using var updates = new UpdateService(new HttpClient(handler));

        var release = await updates.CheckServerAsync(new Version(2, 10, 2, 0), linux: true, CancellationToken.None);

        Assert.NotNull(release);
        Assert.Equal(new Version(2, 10, 3), release!.Version);
        Assert.Equal(UpdateService.ServerBase + "HolyNotch-2.10.3-linux-x64.tar.gz", release.DownloadUrl.AbsoluteUri);
        Assert.Equal(5678, release.Size);
        Assert.Equal(Sha, release.Sha256);
    }

    [Theory]
    [InlineData("""{"version":"2.10.3","file":"HolyNotch-2.10.3-win-x64.zip","size":1234,"sha256":"SHA"}""")]
    [InlineData("""{"version":"2.10.3","linux":{"file":"../evil.tar.gz","size":5678,"sha256":"SHA"}}""")]
    [InlineData("""{"version":"2.10.3","linux":{"file":"HolyNotch-2.10.3-linux-x64.tar.gz","size":5678,"sha256":"bad"}}""")]
    [InlineData("""{"version":"2.10.3","linux":{"file":"HolyNotch-2.10.3-linux-x64.tar.gz","size":999999999999,"sha256":"SHA"}}""")]
    public async Task CheckServerAsync_rejects_invalid_linux_metadata(string json)
    {
        var handler = new FakeHandler(_ => Json(json.Replace("SHA", Sha)));
        using var updates = new UpdateService(new HttpClient(handler));

        await Assert.ThrowsAsync<InvalidDataException>(
            () => updates.CheckServerAsync(new Version(2, 10, 2, 0), linux: true, CancellationToken.None));
    }

    [Fact]
    public async Task ExtractTarGzAsync_accepts_valid_release_layout_and_x86_64_elf()
    {
        byte[] elf = FakeElfX64(128);
        string tarPath = WriteTarGz("valid.tar.gz", writer =>
        {
            writer.WriteEntry(new PaxTarEntry(TarEntryType.Directory, "./"));
            AddRegularFile(writer, "./HolyNotch", elf);
            AddRegularFile(writer, "./LICENSE", Encoding.UTF8.GetBytes("Apache-2.0"));
            AddRegularFile(writer, "./README.txt", Encoding.UTF8.GetBytes("HolyNotch"));
        });

        string exePath = Path.Combine(_tempDir, "staged-HolyNotch");
        await UpdateService.ExtractTarGzAsync(tarPath, exePath, CancellationToken.None);
        UpdateService.ValidateLinuxExecutable(exePath);

        Assert.Equal(elf, await File.ReadAllBytesAsync(exePath));
    }

    [Fact]
    public async Task ExtractTarGzAsync_rejects_symlink_entry()
    {
        string tarPath = WriteTarGz("symlink.tar.gz", writer =>
        {
            writer.WriteEntry(new PaxTarEntry(TarEntryType.SymbolicLink, "./HolyNotch") { LinkName = "/bin/sh" });
        });

        string exePath = Path.Combine(_tempDir, "symlink-HolyNotch");
        await Assert.ThrowsAsync<InvalidDataException>(
            () => UpdateService.ExtractTarGzAsync(tarPath, exePath, CancellationToken.None));
    }

    [Fact]
    public async Task ExtractTarGzAsync_rejects_path_traversal()
    {
        string tarPath = WriteTarGz("traversal.tar.gz", writer =>
        {
            AddRegularFile(writer, "../HolyNotch", FakeElfX64());
        });

        string exePath = Path.Combine(_tempDir, "traversal-HolyNotch");
        await Assert.ThrowsAsync<InvalidDataException>(
            () => UpdateService.ExtractTarGzAsync(tarPath, exePath, CancellationToken.None));
    }

    [Fact]
    public async Task ExtractTarGzAsync_rejects_extra_executable()
    {
        string tarPath = WriteTarGz("extra.tar.gz", writer =>
        {
            AddRegularFile(writer, "HolyNotch", FakeElfX64());
            AddRegularFile(writer, "helper.sh", Encoding.UTF8.GetBytes("#!/bin/sh\n"));
        });

        string exePath = Path.Combine(_tempDir, "extra-HolyNotch");
        await Assert.ThrowsAsync<InvalidDataException>(
            () => UpdateService.ExtractTarGzAsync(tarPath, exePath, CancellationToken.None));
    }

    [Fact]
    public async Task ExtractTarGzAsync_rejects_too_many_entries()
    {
        string tarPath = WriteTarGz("many.tar.gz", writer =>
        {
            AddRegularFile(writer, "HolyNotch", FakeElfX64());
            for (int i = 0; i < 20; i++)
                AddRegularFile(writer, $"note-{i}.txt", Encoding.UTF8.GetBytes("ok"));
        });

        string exePath = Path.Combine(_tempDir, "many-HolyNotch");
        await Assert.ThrowsAsync<InvalidDataException>(
            () => UpdateService.ExtractTarGzAsync(tarPath, exePath, CancellationToken.None));
    }

    [Fact]
    public void ValidateLinuxExecutable_rejects_non_elf_and_wrong_arch()
    {
        string nonElf = Path.Combine(_tempDir, "not-elf");
        File.WriteAllBytes(nonElf, Encoding.UTF8.GetBytes("#!/bin/sh\necho hi\n"));
        Assert.Throws<InvalidDataException>(() => UpdateService.ValidateLinuxExecutable(nonElf));

        byte[] arm64 = FakeElfX64();
        BinaryPrimitives.WriteUInt16LittleEndian(arm64.AsSpan(18, 2), 0xB7); // EM_AARCH64
        string wrongArch = Path.Combine(_tempDir, "arm64-elf");
        File.WriteAllBytes(wrongArch, arm64);
        Assert.Throws<InvalidDataException>(() => UpdateService.ValidateLinuxExecutable(wrongArch));
    }

    [Fact]
    public void DownloadCleanupRoot_accepts_linux_and_windows_executables()
    {
        string root = Path.Combine(Path.GetTempPath(), "Holm-update-" + Guid.NewGuid().ToString("N"));
        string op = Path.Combine(root, Guid.NewGuid().ToString("N"));

        Assert.Equal(root, UpdateInstaller.DownloadCleanupRoot(Path.Combine(op, "HolyNotch")));
        Assert.Equal(root, UpdateInstaller.DownloadCleanupRoot(Path.Combine(op, "HolyNotch.exe")));
        Assert.Null(UpdateInstaller.DownloadCleanupRoot(Path.Combine(op, "OtherBinary")));
    }

    [Fact]
    public async Task ReplaceLinuxExecutableAsync_atomically_replaces_target_and_cleans_staging()
    {
        string installDir = Path.Combine(_tempDir, "app");
        Directory.CreateDirectory(installDir);
        string target = Path.Combine(installDir, "HolyNotch");
        byte[] oldBytes = FakeElfX64(64);
        await File.WriteAllBytesAsync(target, oldBytes);

        string cleanupRoot = Path.Combine(Path.GetTempPath(), "Holm-update-" + Guid.NewGuid().ToString("N"));
        string opDir = Path.Combine(cleanupRoot, Guid.NewGuid().ToString("N"));
        Directory.CreateDirectory(opDir);
        string staged = Path.Combine(opDir, "HolyNotch");
        byte[] newBytes = FakeElfX64(96);
        newBytes[63] = 0x42;
        await File.WriteAllBytesAsync(staged, newBytes);

        try
        {
            await UpdateInstaller.ReplaceLinuxExecutableAsync(
                target, staged, new Version(2, 10, 3), launchRelaunch: false, CancellationToken.None);

            Assert.Equal(newBytes, await File.ReadAllBytesAsync(target));
            Assert.False(Directory.Exists(cleanupRoot));
            Assert.Empty(Directory.GetFiles(installDir, ".holynotch-update-*"));
            if (OperatingSystem.IsLinux())
            {
                var mode = File.GetUnixFileMode(target);
                Assert.True(mode.HasFlag(UnixFileMode.UserExecute));
                Assert.True(mode.HasFlag(UnixFileMode.GroupExecute));
                Assert.True(mode.HasFlag(UnixFileMode.OtherExecute));
            }
        }
        finally
        {
            try { if (Directory.Exists(cleanupRoot)) Directory.Delete(cleanupRoot, recursive: true); } catch { }
        }
    }
}
