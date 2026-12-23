using System;
using System.Drawing;
using System.Windows.Forms;

namespace BeatBorder;

/// First-run welcome, matching the Mac/Linux welcome flow: a short explanation, a Start with
/// Windows option and a Get Started button.
sealed class WelcomeForm : Form
{
    readonly CheckBox startWithWindows = new();

    public WelcomeForm()
    {
        Text = "Welcome to BeatBorder";
        FormBorderStyle = FormBorderStyle.FixedDialog;
        MaximizeBox = false;
        MinimizeBox = false;
        ShowInTaskbar = false;
        StartPosition = FormStartPosition.CenterScreen;
        ClientSize = new Size(520, 380);
        BackColor = Color.FromArgb(22, 22, 28);
        ForeColor = Color.White;
        Font = new Font("Segoe UI", 9.5f);

        var title = new Label
        {
            Text = "A glow around the edges of your screen",
            Font = new Font("Segoe UI", 17f, FontStyle.Bold),
            ForeColor = Color.White,
            AutoSize = true,
            Location = new Point(28, 26),
        };
        var body = new Label
        {
            Text = "BeatBorder reads the sound your computer already plays - no microphone, no screen recording, nothing saved - and takes its colors from the album art of whatever is playing in Spotify or Apple Music.\n\n" +
                   "Play something in Spotify or Apple Music. BeatBorder syncs its rim light to the beat. Click the tray icon to turn the light on or off, or right-click it to open Settings.",
            Font = new Font("Segoe UI", 10f),
            ForeColor = Color.FromArgb(205, 205, 215),
            AutoSize = false,
            Location = new Point(30, 78),
            Size = new Size(460, 138),
        };
        var note = new Label
        {
            Text = "Tips: try Tide for a wide, soft album-color wash, or Constellation for linked stars around the rim. Right-click the tray icon > Settings to change modes, colors, frame rate and resolution.",
            Font = new Font("Segoe UI", 9f),
            ForeColor = Color.FromArgb(160, 160, 175),
            AutoSize = false,
            Location = new Point(30, 222),
            Size = new Size(460, 54),
        };
        startWithWindows.Text = "Start BeatBorder with Windows";
        startWithWindows.ForeColor = Color.FromArgb(225, 225, 235);
        startWithWindows.AutoSize = true;
        startWithWindows.Location = new Point(30, 288);
        startWithWindows.Checked = TrayApp.StartsWithWindows;

        var getStarted = new Button
        {
            Text = "Get Started",
            DialogResult = DialogResult.OK,
            FlatStyle = FlatStyle.Flat,
            BackColor = Color.FromArgb(124, 92, 255),
            ForeColor = Color.White,
            Font = new Font("Segoe UI", 10f, FontStyle.Bold),
            Size = new Size(140, 36),
            Location = new Point(350, 320),
            Cursor = Cursors.Hand,
        };
        getStarted.FlatAppearance.BorderSize = 0;
        getStarted.Click += (_, _) =>
        {
            try { TrayApp.SetStartWithWindows(startWithWindows.Checked); }
            catch (Exception e) { Log.Write("Couldn't update Start with Windows: " + e.Message); }
            Close();
        };
        AcceptButton = getStarted;

        Controls.AddRange(new Control[] { title, body, note, startWithWindows, getStarted });
    }
}
