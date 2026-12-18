using System;
using System.Runtime.InteropServices;
using System.Threading.Tasks;
using System.Windows.Forms;

namespace BeatBorder;

/// The update check's dialogs, as Updater.swift shows them. Automatic checks run at most once a day,
/// stay silent when up to date or offline, and ask before installing just like a manual check.
/// Call from the UI thread.
public static class UpdaterUI
{
    static bool checking;

    /// Called a few seconds after launch (main.swift's autoCheckIfDue after 4 s).
    public static void AutoCheckIfDue(Action quit)
    {
        if (!Settings.Current.AutoCheckUpdates || checking || !Updater.IsDueForAutoCheck()) return;
        _ = CheckAsync(null, manual: false, quit);
    }

    public static async Task CheckAsync(IWin32Window? owner, bool manual, Action quit)
    {
        if (checking) return;
        checking = true;
        try
        {
            string local = Updater.CurrentVersionText;
            var release = await Updater.FetchLatestAsync();
            Updater.MarkChecked();
            if (!Updater.IsNewer(release.Tag, local))
            {
                if (manual) Alerts.Show(owner, "BeatBorder is up to date", $"You have the latest version ({local}).");
                return;
            }
            bool arm64 = RuntimeInformation.OSArchitecture == Architecture.Arm64;
            if (Updater.PickAsset(release, arm64) is not ReleaseAsset asset)
            {
                if (manual)
                    Alerts.Show(owner, "This release has no Windows download",
                                $"The latest release ({release.Tag}) does not include {Updater.PreferredAssetName(arm64)}.");
                return;
            }
            string version = Updater.DisplayVersion(release.Tag);
            int choice = Alerts.Ask(owner, $"BeatBorder {version} is available", Updater.PromptText(local, release.Notes),
                                    "Install Update", "Later", "View Release");
            if (choice == 2) { Ui.Open(release.HtmlUrl); return; }
            if (choice != 0) return;

            Cursor? previous = Cursor.Current;
            Cursor.Current = Cursors.WaitCursor;
            PreparedUpdate prepared;
            try { prepared = await Updater.DownloadAndPrepareAsync(release, asset); }
            finally { Cursor.Current = previous; }

            if (!prepared.CanReplace)
            {
                int show = Alerts.Ask(owner, $"BeatBorder {version} is ready",
                    "BeatBorder can't replace itself where it is running from. Show the new copy in File Explorer and copy it over this one to finish.",
                    "Show in File Explorer", "Later");
                if (show == 0) Ui.Open(prepared.NewAppFolder);
                return;
            }
            Updater.StartApplyScript(prepared.Script);
            quit();
        }
        catch (Exception e)
        {
            Log.Write("Update check failed: " + e);
            if (manual) Alerts.Show(owner, "Couldn't check for updates", e.Message);
        }
        finally { checking = false; }
    }
}
