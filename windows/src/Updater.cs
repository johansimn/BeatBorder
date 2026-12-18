using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.IO;
using System.IO.Compression;
using System.Linq;
using System.Net.Http;
using System.Reflection;
using System.Security.Cryptography;
using System.Text.Json;
using System.Threading;
using System.Threading.Tasks;

namespace BeatBorder;

public sealed record ReleaseAsset(string Name, string Url, long Size);

public sealed record ReleaseInfo(string Tag, string Name, string Notes, string HtmlUrl, IReadOnlyList<ReleaseAsset> Assets);

/// An updater failure with a message for people (the Mac's UpdaterError).
public sealed class UpdateException : Exception
{
    public UpdateException(string message) : base(message) { }
}

/// The downloaded update, unpacked and ready for the helper script.
public sealed record PreparedUpdate(string Script, string NewAppFolder, bool CanReplace);

/// Checks GitHub's latest release (never prereleases or drafts) for a newer Windows build, downloads
/// it, verifies its published SHA-256 and prepares a small PowerShell helper that swaps the app folder
/// after BeatBorder exits and starts the new version. Mirrors Updater.swift; no UI in here.
public static class Updater
{
    const string Owner = "johansimn";
    const string Repo = "BeatBorder";
    public const string LatestUrl = "https://api.github.com/repos/" + Owner + "/" + Repo + "/releases/latest";
    public const int NotesLimit = 3500;
    static readonly HttpClient http = new() { Timeout = Timeout.InfiniteTimeSpan };

    static string LastCheckPath => Path.Combine(Settings.Folder, "update-check.txt");

    public static Version CurrentVersion
    {
        get
        {
            var v = Assembly.GetEntryAssembly()?.GetName().Version ?? new Version(1, 3, 0);
            return new Version(v.Major, v.Minor, Math.Max(v.Build, 0));
        }
    }

    public static string CurrentVersionText => CurrentVersion.ToString(3);

    public static bool IsDueForAutoCheck()
    {
        try
        {
            if (!File.Exists(LastCheckPath)) return true;
            if (long.TryParse(File.ReadAllText(LastCheckPath).Trim(), out long unix))
                return DateTimeOffset.UtcNow.ToUnixTimeSeconds() - unix >= 24 * 3600;
        }
        catch { }
        return true;
    }

    public static void MarkChecked()
    {
        try { File.WriteAllText(LastCheckPath, DateTimeOffset.UtcNow.ToUnixTimeSeconds().ToString()); }
        catch { }
    }

    // MARK: Pure helpers (tested)

    public static string DisplayVersion(string tag)
    {
        var t = (tag ?? "").Trim();
        return t.StartsWith("v", StringComparison.OrdinalIgnoreCase) ? t.Substring(1) : t;
    }

    static int[] Components(string version)
    {
        var core = DisplayVersion(version).Split('-')[0];
        return core.Split('.').Select(p => int.TryParse(p, out int n) ? n : 0).ToArray();
    }

    /// True when `remote` is a newer version than `local` (Updater.isNewer on the Mac).
    public static bool IsNewer(string remote, string local)
    {
        var r = Components(remote);
        var l = Components(local);
        for (int i = 0; i < Math.Max(r.Length, l.Length); i++)
        {
            int a = i < r.Length ? r[i] : 0, b = i < l.Length ? l[i] : 0;
            if (a != b) return a > b;
        }
        return false;
    }

    /// The Mac's messages for GitHub's answers; null for 200.
    public static string? ErrorForStatus(int code) => code switch
    {
        200 => null,
        404 => "No BeatBorder release was found on GitHub.",
        403 or 429 => "GitHub's request limit was reached. Try again later.",
        _ => $"GitHub returned HTTP {code}.",
    };

    public static ReleaseInfo ParseRelease(string json)
    {
        using var doc = JsonDocument.Parse(json);
        var root = doc.RootElement;
        string tag = root.GetProperty("tag_name").GetString() ?? throw new InvalidDataException("tag_name");
        string html = root.GetProperty("html_url").GetString() ?? throw new InvalidDataException("html_url");
        string name = root.TryGetProperty("name", out var n) && n.ValueKind == JsonValueKind.String ? n.GetString() ?? "" : "";
        string body = root.TryGetProperty("body", out var b) && b.ValueKind == JsonValueKind.String ? b.GetString() ?? "" : "";
        var assets = new List<ReleaseAsset>();
        foreach (var a in root.GetProperty("assets").EnumerateArray())
        {
            string an = a.GetProperty("name").GetString() ?? "";
            string url = a.GetProperty("browser_download_url").GetString() ?? "";
            long size = a.TryGetProperty("size", out var sz) && sz.TryGetInt64(out long l) ? l : 0;
            if (an.Length > 0 && url.Length > 0) assets.Add(new ReleaseAsset(an, url, size));
        }
        return new ReleaseInfo(tag, name, body, html, assets);
    }

    public static string PreferredAssetName(bool arm64) => arm64 ? "BeatBorder-Windows-ARM64.zip" : "BeatBorder-Windows-x64.zip";

    /// The Windows zip for this PC: the exact release name first, then any Windows zip of the same
    /// architecture. ARM64 PCs fall back to x64 (it runs emulated); x64 PCs never take an ARM64 build.
    public static ReleaseAsset? PickAsset(ReleaseInfo release, bool arm64)
    {
        var exact = release.Assets.FirstOrDefault(a => string.Equals(a.Name, PreferredAssetName(arm64), StringComparison.OrdinalIgnoreCase));
        if (exact != null) return exact;
        var zips = release.Assets.Where(a =>
        {
            var n = a.Name.ToLowerInvariant();
            return n.EndsWith(".zip", StringComparison.Ordinal) && n.Contains("windows");
        }).ToList();
        static bool IsArm(ReleaseAsset a) => a.Name.Contains("arm", StringComparison.OrdinalIgnoreCase);
        if (arm64)
            return zips.FirstOrDefault(IsArm)
                ?? release.Assets.FirstOrDefault(a => string.Equals(a.Name, PreferredAssetName(false), StringComparison.OrdinalIgnoreCase))
                ?? zips.FirstOrDefault(a => !IsArm(a));
        return zips.FirstOrDefault(a => !IsArm(a));
    }

    /// `<asset>.sha256`, if the release publishes one.
    public static ReleaseAsset? ChecksumAsset(ReleaseInfo release, ReleaseAsset asset) =>
        release.Assets.FirstOrDefault(a => a.Name == asset.Name + ".sha256");

    /// The first word of a .sha256 file, lowercased, if it is a 64-character hex digest.
    public static string? ParseChecksum(string? text)
    {
        var first = (text ?? "").Split((char[]?)null, StringSplitOptions.RemoveEmptyEntries).FirstOrDefault()?.ToLowerInvariant();
        if (first == null || first.Length != 64 || !first.All(Uri.IsHexDigit)) return null;
        return first;
    }

    public static string Sha256Hex(Stream stream) => Convert.ToHexString(SHA256.HashData(stream)).ToLowerInvariant();

    public static string Sha256Hex(byte[] data) => Convert.ToHexString(SHA256.HashData(data)).ToLowerInvariant();

    public static string ClipNotes(string? body)
    {
        var notes = (body ?? "").Trim();
        return notes.Length > NotesLimit ? notes.Substring(0, NotesLimit) + "…" : notes;
    }

    /// The install prompt's text: "You have X." plus the release notes.
    public static string PromptText(string local, string? body)
    {
        var clipped = ClipNotes(body);
        return $"You have {local}." + (clipped.Length == 0 ? "" : "\n\n" + clipped);
    }

    // MARK: Network

    static HttpRequestMessage Request(string url, bool api)
    {
        var req = new HttpRequestMessage(HttpMethod.Get, url);
        if (api) req.Headers.Accept.ParseAdd("application/vnd.github+json");
        req.Headers.UserAgent.ParseAdd($"BeatBorder/{CurrentVersionText}");
        return req;
    }

    static async Task<HttpResponseMessage> Send(HttpRequestMessage req, TimeSpan timeout, HttpCompletionOption option = HttpCompletionOption.ResponseContentRead)
    {
        using var cts = new CancellationTokenSource(timeout);
        try { return await http.SendAsync(req, option, cts.Token).ConfigureAwait(false); }
        catch (OperationCanceledException) { throw new UpdateException("The request timed out."); }
        catch (HttpRequestException e) { throw new UpdateException(e.Message); }
    }

    /// GET /releases/latest (20 s), with the Mac's error messages.
    public static async Task<ReleaseInfo> FetchLatestAsync()
    {
        using var req = Request(LatestUrl, api: true);
        using var resp = await Send(req, TimeSpan.FromSeconds(20)).ConfigureAwait(false);
        if (ErrorForStatus((int)resp.StatusCode) is string error) throw new UpdateException(error);
        string text = await resp.Content.ReadAsStringAsync().ConfigureAwait(false);
        try { return ParseRelease(text); }
        catch { throw new UpdateException("The release information from GitHub could not be read."); }
    }

    /// Downloads the zip (120 s), checks it against `<asset>.sha256` when published, unpacks it and
    /// writes the helper script.
    public static async Task<PreparedUpdate> DownloadAndPrepareAsync(ReleaseInfo release, ReleaseAsset asset)
    {
        string root = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "BeatBorder", "update");
        string work = Path.Combine(root, "BeatBorderUpdate-" + Guid.NewGuid().ToString("N"));
        string payload = Path.Combine(work, "extracted");
        Directory.CreateDirectory(payload);
        string zipPath = Path.Combine(work, "update.zip");

        using (var req = Request(asset.Url, api: false))
        using (var resp = await Send(req, TimeSpan.FromSeconds(120), HttpCompletionOption.ResponseHeadersRead).ConfigureAwait(false))
        {
            if ((int)resp.StatusCode != 200) throw new UpdateException("The update download failed.");
            using var cts = new CancellationTokenSource(TimeSpan.FromSeconds(120));
            try
            {
                await using var fs = File.Create(zipPath);
                await resp.Content.CopyToAsync(fs, cts.Token).ConfigureAwait(false);
            }
            catch (OperationCanceledException) { throw new UpdateException("The request timed out."); }
            catch (IOException e) { throw new UpdateException(e.Message); }
        }

        if (ChecksumAsset(release, asset) is ReleaseAsset checksum)
        {
            string? expected = null;
            try
            {
                using var req = Request(checksum.Url, api: false);
                using var resp = await Send(req, TimeSpan.FromSeconds(20)).ConfigureAwait(false);
                if ((int)resp.StatusCode == 200) expected = ParseChecksum(await resp.Content.ReadAsStringAsync().ConfigureAwait(false));
            }
            catch (UpdateException) { }
            if (expected == null) throw new UpdateException("The update checksum could not be read. Try again.");
            string actual;
            using (var fs = File.OpenRead(zipPath)) actual = Sha256Hex(fs);
            if (actual != expected) throw new UpdateException("The downloaded update failed its checksum. Try again.");
        }

        try { ZipFile.ExtractToDirectory(zipPath, payload, true); }
        catch (Exception e) { throw new UpdateException("Could not unpack the update. " + e.Message); }
        string? exe = Directory.EnumerateFiles(payload, "BeatBorder.exe", SearchOption.AllDirectories).FirstOrDefault();
        if (exe == null) throw new UpdateException("The update archive does not contain BeatBorder.exe.");
        string sourceDir = Path.GetDirectoryName(exe) ?? payload;
        string destination = AppContext.BaseDirectory.TrimEnd(Path.DirectorySeparatorChar, Path.AltDirectorySeparatorChar);
        string exeName = Path.GetFileName(Environment.ProcessPath ?? exe);
        string script = Path.Combine(work, "apply-update.ps1");
        File.WriteAllText(script, ApplyScript(work, sourceDir, destination, exeName));
        return new PreparedUpdate(script, sourceDir, CanReplace(destination));
    }

    /// BeatBorder can swap its own folder (not, say, under Program Files without admin rights).
    static bool CanReplace(string destination)
    {
        try
        {
            string? parent = Path.GetDirectoryName(destination);
            if (parent == null) return false;
            foreach (var dir in new[] { parent, destination })
            {
                string probe = Path.Combine(dir, ".beatborder-write-test-" + Guid.NewGuid().ToString("N"));
                File.WriteAllText(probe, "");
                File.Delete(probe);
            }
            return true;
        }
        catch { return false; }
    }

    static string PsQuote(string s) => "'" + s.Replace("'", "''") + "'";

    static string ApplyScript(string work, string sourceDir, string destination, string exeName)
    {
        int pid = Environment.ProcessId;
        return string.Join("\n", new[]
        {
            "$ErrorActionPreference = 'Stop'",
            $"$pidToWait = {pid}",
            $"$source = {PsQuote(sourceDir)}",
            $"$dest = {PsQuote(destination)}",
            $"$exeName = {PsQuote(exeName)}",
            $"$work = {PsQuote(work)}",
            "try { Wait-Process -Id $pidToWait -Timeout 40 -ErrorAction SilentlyContinue } catch { }",
            "Start-Sleep -Milliseconds 700",
            "$backup = $dest + '.old'",
            "if (Test-Path -LiteralPath $backup) { Remove-Item -LiteralPath $backup -Recurse -Force -ErrorAction SilentlyContinue }",
            "$moved = $false",
            "if (Test-Path -LiteralPath $dest) {",
            "  try { Rename-Item -LiteralPath $dest -NewName (Split-Path $backup -Leaf) -ErrorAction Stop; $moved = $true } catch { }",
            "}",
            "try {",
            "  New-Item -ItemType Directory -Path $dest -Force | Out-Null",
            "  Copy-Item -Path (Join-Path $source '*') -Destination $dest -Recurse -Force",
            "  Start-Process -FilePath (Join-Path $dest $exeName)",
            "  if ($moved) { Remove-Item -LiteralPath $backup -Recurse -Force -ErrorAction SilentlyContinue }",
            "  Set-Location -LiteralPath $env:TEMP",
            "  Remove-Item -LiteralPath $work -Recurse -Force -ErrorAction SilentlyContinue",
            "} catch {",
            "  if ($moved) {",
            "    try { if (Test-Path -LiteralPath $dest) { Remove-Item -LiteralPath $dest -Recurse -Force -ErrorAction SilentlyContinue } } catch { }",
            "    try { Rename-Item -LiteralPath $backup -NewName (Split-Path $dest -Leaf) -ErrorAction Stop } catch { }",
            "  }",
            "  try { Start-Process -FilePath (Join-Path $dest $exeName) } catch { }",
            "}",
        }) + "\n";
    }

    public static Process StartApplyScript(string scriptPath)
    {
        var psi = new ProcessStartInfo("powershell.exe",
            $"-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File \"{scriptPath}\"")
        {
            UseShellExecute = false,
            CreateNoWindow = true,
            WindowStyle = ProcessWindowStyle.Hidden,
        };
        return Process.Start(psi) ?? throw new UpdateException("Could not start the installer.");
    }
}
