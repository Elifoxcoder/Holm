using System.Buffers.Binary;
using System.Formats.Tar;
using System.IO.Compression;
using System.Net;
using System.Net.Http;
using System.Security.Cryptography;
using System.Text;
using WinNotch.Updates;

namespace WinNotch.Tests;

/// <summary>The desktop updater asks HolyNotch's own update server first and GitHub only when that fails.</summary>
public class UpdateServiceTests
{
    const string Sha = "a3f1c2d4e5b60718293a4b5c6d7e8f90a1b2c3d4e5f60718293a4b5c6d7e8f90";

    sealed class FakeHandler(Func<HttpRequestMessage, HttpResponseMessage> answer) : HttpMessageHandler
    {
        public List<string> Asked { get; } = new();
        protected override Task<HttpResponseMessage> SendAsync(HttpRequestMessage request, CancellationToken ct)
        {
            Asked.Add(request.RequestUri!.AbsoluteUri);
            return Task.FromResult(answer(request));
        }
    }

    static HttpResponseMessage Json(string json) => new(HttpStatusCode.OK) { Content = new StringContent(json, Encoding.UTF8, "application/json") };

    static string ServerJson(string version)
    {
        string win = UpdateService.AssetName(version, linux: false);
        string lin = UpdateService.AssetName(version, linux: true);
        return $$"""
            {"version":"{{version}}","file":"{{win}}","size":1234,"sha256":"{{Sha}}",
             "linux":{"file":"{{lin}}","size":1234,"sha256":"{{Sha}}"}
            }
            """;
    }

    static string GitHubRelease(string tag)
    {
        string asset = UpdateService.AssetName(tag);
        return $$"""
            {"tag_name":"{{tag}}","draft":false,"prerelease":false,"assets":[{"name":"{{asset}}",
             "state":"uploaded","size":1234,"digest":"sha256:{{Sha}}",
             "browser_download_url":"https://github.com/Elifoxcoder/Holm/releases/download/{{tag}}/{{asset}}"}]}
            """;
    }

    [Fact]
    public async Task A_newer_version_on_the_own_server_downloads_from_there_and_GitHub_is_not_asked()
    {
        var handler = new FakeHandler(_ => Json(ServerJson("2.4.1")));
        using var updates = new UpdateService(new HttpClient(handler));

        var release = await updates.CheckAsync(new Version(2, 4, 0, 0));

        Assert.NotNull(release);
        Assert.Equal(new Version(2, 4, 1), release!.Version);
        Assert.Equal(UpdateService.ServerBase + UpdateService.AssetName("v2.4.1"), release.DownloadUrl.AbsoluteUri);
        Assert.Equal(Sha, release.Sha256);
        Assert.Equal(new[] { UpdateService.ServerBase + "latest.json" }, handler.Asked);
    }

    [Fact]
    public async Task The_same_version_on_both_servers_means_no_update()
    {
        var handler = new FakeHandler(r => r.RequestUri!.Host == "api.github.com"
            ? Json(GitHubRelease("v2.4.1"))
            : Json(ServerJson("2.4.1")));
        using var updates = new UpdateService(new HttpClient(handler));

        Assert.Null(await updates.CheckAsync(new Version(2, 4, 1, 0)));
        Assert.Equal(2, handler.Asked.Count);
    }

    [Fact]
    public async Task A_lagging_own_server_falls_back_to_a_newer_GitHub_release()
    {
        var handler = new FakeHandler(r => r.RequestUri!.Host == "api.github.com"
            ? Json(GitHubRelease("v2.10.1"))
            : Json(ServerJson("2.5.19")));
        using var updates = new UpdateService(new HttpClient(handler));

        var release = await updates.CheckAsync(new Version(2, 9, 1, 0));

        Assert.NotNull(release);
        Assert.Equal(new Version(2, 10, 1), release!.Version);
        Assert.StartsWith("https://github.com/Elifoxcoder/Holm/releases/download/v2.10.1/", release.DownloadUrl.AbsoluteUri);
        Assert.Equal(2, handler.Asked.Count);
    }

    [Fact]
    public async Task A_lagging_own_server_with_unreachable_GitHub_returns_null()
    {
        var handler = new FakeHandler(r => r.RequestUri!.Host == "api.github.com"
            ? new HttpResponseMessage(HttpStatusCode.Forbidden)
            : Json(ServerJson("2.5.19")));
        using var updates = new UpdateService(new HttpClient(handler));

        Assert.Null(await updates.CheckAsync(new Version(2, 9, 1, 0)));
    }

    [Theory]
    [InlineData("""{"version":"2.4.1","file":"../evil.zip","size":1234,"sha256":"SHA"}""")]
    [InlineData("""{"version":"2.4.1","file":"HolyNotch-2.4.1-win-x64.zip","size":1234,"sha256":"nope"}""")]
    [InlineData("""{"version":"2.4.1","file":"HolyNotch-2.4.1-win-x64.zip","size":999999999999,"sha256":"SHA"}""")]
    [InlineData("""not json""")]
    public async Task A_broken_answer_from_the_own_server_falls_back_to_GitHub(string answer)
    {
        var handler = new FakeHandler(r => r.RequestUri!.Host == "api.github.com"
            ? Json(GitHubRelease("v2.4.1"))
            : Json(answer.Replace("SHA", Sha)));
        using var updates = new UpdateService(new HttpClient(handler));

        var release = await updates.CheckAsync(new Version(2, 4, 0, 0));

        Assert.NotNull(release);
        Assert.StartsWith("https://github.com/Elifoxcoder/Holm/releases/download/v2.4.1/", release!.DownloadUrl.AbsoluteUri);
        Assert.Equal(2, handler.Asked.Count);
    }

    /// <summary>The real update server: what it offers downloads, matches its checksum and is a HolyNotch exe.</summary>
    [Fact, Trait("Category", "Online")]
    public async Task The_live_update_server_offers_a_release_the_updater_accepts()
    {
        if (!OperatingSystem.IsWindows()) return;
        using var updates = new UpdateService();
        var release = await updates.CheckServerAsync(new Version(0, 0, 1, 0), CancellationToken.None);
        Assert.NotNull(release);
        string staging = Path.Combine(Path.GetTempPath(), "holynotch-update-check-" + Guid.NewGuid().ToString("N"));
        try
        {
            string exe = await updates.DownloadAsync(release!, staging);
            Assert.True(File.Exists(exe));
        }
        finally { try { Directory.Delete(staging, true); } catch (IOException) { } }
    }

    [Fact]
    public async Task An_unreachable_own_server_falls_back_to_GitHub()
    {
        var handler = new FakeHandler(r => r.RequestUri!.Host == "api.github.com"
            ? Json(GitHubRelease("v2.4.2"))
            : new HttpResponseMessage(HttpStatusCode.BadGateway));
        using var updates = new UpdateService(new HttpClient(handler));

        var release = await updates.CheckAsync(new Version(2, 4, 1, 0));

        Assert.Equal(new Version(2, 4, 2), release!.Version);
    }

    [Fact]
    public async Task DownloadAsync_downloads_directly_from_ServerBase()
    {
        byte[] payload = BuildPlatformTestArchive();
        string sha = Convert.ToHexString(SHA256.HashData(payload)).ToLowerInvariant();
        string asset = UpdateService.AssetName("v2.10.3");
        var downloadUrl = new Uri(UpdateService.ServerBase + asset);
        var release = new UpdateRelease(new Version(2, 10, 3), "v2.10.3", new Uri(UpdateService.DownloadPage), downloadUrl, payload.Length, sha);
        var handler = new FakeHandler(_ => new HttpResponseMessage(HttpStatusCode.OK) { Content = new ByteArrayContent(payload) });
        using var updates = new UpdateService(new HttpClient(handler));
        string staging = Path.Combine(Path.GetTempPath(), "holynotch-server-dl-" + Guid.NewGuid().ToString("N"));
        try
        {
            if (OperatingSystem.IsLinux())
            {
                string staged = await updates.DownloadAsync(release, staging);
                Assert.True(File.Exists(staged));
                Assert.Equal("HolyNotch", Path.GetFileName(staged));
            }
            else
            {
                // On Windows, fabricating a signed HolyNotch PE resource is out of scope here;
                // reaching PE validation proves ServerBase downloaded cleanly past the GitHub guard.
                var ex = await Assert.ThrowsAnyAsync<Exception>(() => updates.DownloadAsync(release, staging));
                Assert.True(ex is BadImageFormatException or InvalidDataException, ex.ToString());
                Assert.DoesNotContain("non-GitHub", ex.Message, StringComparison.OrdinalIgnoreCase);
            }
            Assert.Equal(new[] { downloadUrl.AbsoluteUri }, handler.Asked);
        }
        finally { try { if (Directory.Exists(staging)) Directory.Delete(staging, true); } catch { } }
    }

    [Fact]
    public async Task DownloadAsync_blocks_redirects_from_ServerBase()
    {
        string asset = UpdateService.AssetName("v2.10.3");
        var downloadUrl = new Uri(UpdateService.ServerBase + asset);
        var release = new UpdateRelease(new Version(2, 10, 3), "v2.10.3", new Uri(UpdateService.DownloadPage), downloadUrl, 128, Sha);
        var handler = new FakeHandler(_ =>
        {
            var resp = new HttpResponseMessage(HttpStatusCode.Found);
            resp.Headers.Location = new Uri("https://evil.example/" + asset);
            return resp;
        });
        using var updates = new UpdateService(new HttpClient(handler));
        string staging = Path.Combine(Path.GetTempPath(), "holynotch-server-redir-" + Guid.NewGuid().ToString("N"));
        try
        {
            var ex = await Assert.ThrowsAsync<InvalidDataException>(() => updates.DownloadAsync(release, staging));
            Assert.Contains("redirect", ex.Message, StringComparison.OrdinalIgnoreCase);
            Assert.Equal(new[] { downloadUrl.AbsoluteUri }, handler.Asked);
        }
        finally { try { if (Directory.Exists(staging)) Directory.Delete(staging, true); } catch { } }
    }

    [Fact]
    public async Task DownloadAsync_rejects_untrusted_url_without_making_a_request()
    {
        string asset = UpdateService.AssetName("v2.10.3");
        var release = new UpdateRelease(new Version(2, 10, 3), "v2.10.3", new Uri(UpdateService.DownloadPage),
            new Uri("https://evil.example/" + asset), 128, Sha);
        var handler = new FakeHandler(_ => throw new InvalidOperationException("Should not be called."));
        using var updates = new UpdateService(new HttpClient(handler));
        string staging = Path.Combine(Path.GetTempPath(), "holynotch-untrusted-dl-" + Guid.NewGuid().ToString("N"));
        try
        {
            await Assert.ThrowsAsync<InvalidDataException>(() => updates.DownloadAsync(release, staging));
            Assert.Empty(handler.Asked);
        }
        finally { try { if (Directory.Exists(staging)) Directory.Delete(staging, true); } catch { } }
    }

    static byte[] BuildPlatformTestArchive()
    {
        using var ms = new MemoryStream();
        if (OperatingSystem.IsLinux())
        {
            var elf = new byte[64];
            elf[0] = 0x7F;
            elf[1] = (byte)'E';
            elf[2] = (byte)'L';
            elf[3] = (byte)'F';
            elf[4] = 2;
            elf[5] = 1;
            BinaryPrimitives.WriteUInt16LittleEndian(elf.AsSpan(18, 2), 0x3E);
            using (var gzip = new GZipStream(ms, CompressionLevel.Fastest, leaveOpen: true))
            using (var tar = new TarWriter(gzip, TarEntryFormat.Pax))
            {
                tar.WriteEntry(new PaxTarEntry(TarEntryType.RegularFile, "HolyNotch") { DataStream = new MemoryStream(elf) });
            }
        }
        else
        {
            using var zip = new ZipArchive(ms, ZipArchiveMode.Create, leaveOpen: true);
            var entry = zip.CreateEntry("HolyNotch.exe");
            using var s = entry.Open();
            s.Write(Encoding.UTF8.GetBytes("not-a-pe"));
        }
        return ms.ToArray();
    }
}
