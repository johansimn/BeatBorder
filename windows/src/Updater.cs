using System;
using System.Diagnostics;
using System.IO;
using System.IO.Compression;
using System.Linq;
using System.Net.Http;
using System.Reflection;
using System.Runtime.InteropServices;
using System.Text.Json;
using System.Threading;
using System.Threading.Tasks;
using System.Windows.Forms;

namespace BeatBorder;

public sealed record UpdateInfo(string Version, string Tag, string Notes, string AssetName, string DownloadUrl, long Size);

/// Checks GitHub releases for a newer Windows build, downloads it and prepares a small PowerShell
/// helper that swaps the app folder after BeatBorder exits and launches the new version.
public static class Updater
{
    const string Owner = "johansimn";
    const string Repo = "BeatBorder";
    static readonly HttpClient http = CreateClient();

    static HttpClient CreateClient()
    {
        var c = new HttpClient { Timeout = TimeSpan.FromSeconds(30) };
        c.DefaultRequestHeaders.UserAgent.ParseAdd("BeatBorder-Windows-Updater");
        c.DefaultRequestHeaders.Accept.ParseAdd("application/vnd.github+json");
        return c;
    }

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

    static Version ParseVersion(string tag)
    {
        string s = (tag ?? "").Trim();
        if (s.StartsWith("v", StringComparison.OrdinalIgnoreCase)) s = s.Substring(1);
        int dash = s.IndexOf('-');
        if (dash >= 0) s = s.Substring(0, dash);
        var parts = s.Split('.');
        int major = 0, minor = 0, build = 0;
        if (parts.Length > 0) int.TryParse(parts[0], out major);
        if (parts.Length > 1) int.TryParse(parts[1], out minor);
        if (parts.Length > 2) int.TryParse(parts[2], out build);
        return new Version(Math.Max(major, 0), Math.Max(minor, 0), Math.Max(build, 0));
    }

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

    /// Returns the newest non-draft GitHub release that has a newer Windows zip asset, or null.
    /// Network errors propagate so manual checks can explain them; auto-checks catch and log.
    public static async Task<UpdateInfo?> CheckAsync(CancellationToken ct = default)
    {
        string url = $"https://api.github.com/repos/{Owner}/{Repo}/releases?per_page=30";
        using var resp = await http.GetAsync(url, ct).ConfigureAwait(false);
        resp.EnsureSuccessStatusCode();
        using var doc = JsonDocument.Parse(await resp.Content.ReadAsStringAsync(ct).ConfigureAwait(false));
        if (doc.RootElement.ValueKind != JsonValueKind.Array) return null;

        var current = CurrentVersion;
        bool arm = RuntimeInformation.OSArchitecture == Architecture.Arm64;
        UpdateInfo? best = null;
        Version? bestVersion = null;
        string bestPublished = "";
        foreach (var rel in doc.RootElement.EnumerateArray())
        {
            if (rel.TryGetProperty("draft", out var draft) && draft.ValueKind == JsonValueKind.True) continue;
            string tag = rel.TryGetProperty("tag_name", out var t) ? t.GetString() ?? "" : "";
            string notes = rel.TryGetProperty("body", out var b) ? b.GetString() ?? "" : "";
            string published = rel.TryGetProperty("published_at", out var p) ? p.GetString() ?? "" : "";
            var version = ParseVersion(tag);
            if (version <= current) continue;

            string? assetName = null, download = null;
            long size = 0;
            string? fallbackName = null, fallbackDownload = null;
            long fallbackSize = 0;
            if (rel.TryGetProperty("assets", out var assets) && assets.ValueKind == JsonValueKind.Array)
            {
                foreach (var a in assets.EnumerateArray())
                {
                    string an = a.TryGetProperty("name", out var nn) ? nn.GetString() ?? "" : "";
                    string lower = an.ToLowerInvariant();
                    if (!lower.EndsWith(".zip", StringComparison.Ordinal) || !lower.Contains("windows")) continue;
                    string au = a.TryGetProperty("browser_download_url", out var u) ? u.GetString() ?? "" : "";
                    if (au.Length == 0) continue;
                    long asz = a.TryGetProperty("size", out var sz) && sz.TryGetInt64(out long l) ? l : 0;
                    if (fallbackName == null) { fallbackName = an; fallbackDownload = au; fallbackSize = asz; }
                    bool assetArm = lower.Contains("arm");
                    if (arm == assetArm) { assetName = an; download = au; size = asz; break; }
                }
            }
            if (assetName == null && fallbackName != null)
            {
                assetName = fallbackName; download = fallbackDownload; size = fallbackSize;
            }
            if (assetName == null || download == null) continue;
            if (bestVersion == null || version > bestVersion
                || (version == bestVersion && string.CompareOrdinal(published, bestPublished) > 0))
            {
                bestVersion = version;
                bestPublished = published;
                best = new UpdateInfo(version.ToString(3), tag, notes, assetName, download, size);
            }
        }
        MarkChecked();
        return best;
    }

    /// Downloads and extracts the update, then writes an apply script and returns its path.
    public static async Task<string> DownloadAndPrepareAsync(UpdateInfo info, CancellationToken ct = default)
    {
        string root = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "BeatBorder", "update");
        string safeTag = string.Concat(info.Tag.Select(ch => char.IsLetterOrDigit(ch) || ch == '.' || ch == '-' || ch == '_' ? ch : '_'));
        if (safeTag.Length == 0) safeTag = "update";
        string work = Path.Combine(root, safeTag);
        if (Directory.Exists(work)) Directory.Delete(work, true);
        string payload = Path.Combine(work, "payload");
        Directory.CreateDirectory(payload);
        string zipPath = Path.Combine(work, "update.zip");
        using (var resp = await http.GetAsync(info.DownloadUrl, HttpCompletionOption.ResponseHeadersRead, ct).ConfigureAwait(false))
        {
            resp.EnsureSuccessStatusCode();
            using var fs = File.Create(zipPath);
            await resp.Content.CopyToAsync(fs, ct).ConfigureAwait(false);
        }
        ZipFile.ExtractToDirectory(zipPath, payload, true);
        string? exe = Directory.EnumerateFiles(payload, "BeatBorder.exe", SearchOption.AllDirectories).FirstOrDefault();
        if (exe == null) throw new InvalidDataException("The update zip did not contain BeatBorder.exe.");
        string sourceDir = Path.GetDirectoryName(exe) ?? payload;
        string destination = AppContext.BaseDirectory.TrimEnd(Path.DirectorySeparatorChar, Path.AltDirectorySeparatorChar);
        string exeName = Path.GetFileName(Environment.ProcessPath ?? exe);
        string script = Path.Combine(work, "apply-update.ps1");
        File.WriteAllText(script, ApplyScript(work, sourceDir, destination, exeName));
        return script;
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
            $"Set-Location -LiteralPath {PsQuote(work)}",
            "try { Wait-Process -Id $pidToWait -Timeout 40 -ErrorAction SilentlyContinue } catch { }",
            "Start-Sleep -Milliseconds 700",
            "$backup = $dest + '.old'",
            "if (Test-Path -LiteralPath $backup) { Remove-Item -LiteralPath $backup -Recurse -Force -ErrorAction SilentlyContinue }",
            "try {",
            "  $moved = $false",
            "  if (Test-Path -LiteralPath $dest) {",
            "    try { Rename-Item -LiteralPath $dest -NewName (Split-Path $backup -Leaf) -ErrorAction Stop; $moved = $true } catch { }",
            "  }",
            "  New-Item -ItemType Directory -Path $dest -Force | Out-Null",
            "  Copy-Item -Path (Join-Path $source '*') -Destination $dest -Recurse -Force",
            "  Start-Process -FilePath (Join-Path $dest $exeName)",
            "  if ($moved -and (Test-Path -LiteralPath $backup)) { Remove-Item -LiteralPath $backup -Recurse -Force -ErrorAction SilentlyContinue }",
            "} catch {",
            "  try { Start-Process -FilePath (Join-Path $source $exeName) } catch { }",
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
        return Process.Start(psi) ?? throw new InvalidOperationException("Couldn't start the update helper.");
    }
}

/// Shared UI flow for manual and automatic update checks. Call from the UI thread.
public static class UpdaterUI
{
    static DialogResult Show(IWin32Window? owner, string text, string caption, MessageBoxButtons buttons, MessageBoxIcon icon) =>
        owner != null ? MessageBox.Show(owner, text, caption, buttons, icon) : MessageBox.Show(text, caption, buttons, icon);

    static string Short(string text, int max = 700)
    {
        if (string.IsNullOrWhiteSpace(text)) return "A new version of BeatBorder is ready.";
        text = text.Trim();
        return text.Length <= max ? text : text.Substring(0, max).TrimEnd() + "…";
    }

    /// Checks for an update. In automatic mode it shows nothing on "up to date" or network errors,
    /// and reports a found update through `notify`. In manual mode it prompts and can install.
    public static async Task CheckAsync(IWin32Window? owner, bool automatic, Action quit, Action<string>? notify)
    {
        if (automatic && !Updater.IsDueForAutoCheck()) return;
        try
        {
            var info = await Updater.CheckAsync();
            if (info == null)
            {
                if (!automatic)
                    Show(owner, $"BeatBorder {Updater.CurrentVersionText} is up to date.", "BeatBorder Updates", MessageBoxButtons.OK, MessageBoxIcon.Information);
                return;
            }
            if (automatic)
            {
                notify?.Invoke($"BeatBorder {info.Version} is available. Open Settings to install it.");
                return;
            }
            var answer = Show(owner,
                $"BeatBorder {info.Version} is available.\n\n{Short(info.Notes)}\n\nInstall now? BeatBorder will close, replace its files, and reopen.",
                "BeatBorder Updates", MessageBoxButtons.YesNo, MessageBoxIcon.Information);
            if (answer != DialogResult.Yes) return;
            Cursor? previous = Cursor.Current;
            Cursor.Current = Cursors.WaitCursor;
            string script;
            try { script = await Updater.DownloadAndPrepareAsync(info); }
            finally { Cursor.Current = previous; }
            var confirm = Show(owner,
                "The update is ready. BeatBorder will close now and reopen as the new version.",
                "BeatBorder Updates", MessageBoxButtons.OKCancel, MessageBoxIcon.Information);
            if (confirm != DialogResult.OK) return;
            Updater.StartApplyScript(script);
            quit();
        }
        catch (Exception e)
        {
            Log.Write("Update check failed: " + e);
            if (!automatic)
                Show(owner, "Couldn't check for updates.\n\n" + e.Message, "BeatBorder Updates", MessageBoxButtons.OK, MessageBoxIcon.Warning);
        }
    }
}
