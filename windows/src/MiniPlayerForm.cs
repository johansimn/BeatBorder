using System;
using System.Drawing;
using System.Windows.Forms;

namespace BeatBorder;

/// Compact always-on-top mini player: album art, track info, transport buttons and quick mode and
/// color-source pickers. Matches the Mac/Linux mini player.
sealed class MiniPlayerForm : Form
{
    sealed class Choice
    {
        public readonly string Label;
        public readonly object Value;
        public Choice(string label, object value) { Label = label; Value = value; }
        public override string ToString() => Label;
    }

    readonly NowPlayingMonitor player;
    readonly PictureBox art = new();
    readonly Label title = new();
    readonly Label artist = new();
    readonly Button previous = new();
    readonly Button playPause = new();
    readonly Button next = new();
    readonly ComboBox modeCombo = new();
    readonly ComboBox colorCombo = new();
    readonly Timer timer = new() { Interval = 500 };
    bool loading;
    bool placed;
    bool allowClose;
    string? lastArtKey;

    /// Raised when the user closes the mini player window with its close button.
    public event Action? HiddenByUser;

    public void ForceClose()
    {
        allowClose = true;
        Close();
    }

    public MiniPlayerForm(NowPlayingMonitor player)
    {
        this.player = player;
        Text = "BeatBorder Mini Player";
        FormBorderStyle = FormBorderStyle.FixedToolWindow;
        TopMost = true;
        ShowInTaskbar = false;
        StartPosition = FormStartPosition.Manual;
        ClientSize = new Size(376, 150);
        BackColor = Color.FromArgb(22, 22, 28);
        ForeColor = Color.White;
        Font = new Font("Segoe UI", 9f);
        Padding = new Padding(10);

        art.SetBounds(10, 10, 112, 112);
        art.SizeMode = PictureBoxSizeMode.Zoom;
        art.BackColor = Color.FromArgb(38, 38, 48);

        title.SetBounds(134, 10, 230, 24);
        title.AutoEllipsis = true;
        title.Font = new Font("Segoe UI", 10.5f, FontStyle.Bold);
        title.ForeColor = Color.White;
        artist.SetBounds(134, 34, 230, 20);
        artist.AutoEllipsis = true;
        artist.ForeColor = Color.FromArgb(175, 175, 190);

        void StyleButton(Button b, string text)
        {
            b.Text = text;
            b.FlatStyle = FlatStyle.Flat;
            b.BackColor = Color.FromArgb(42, 42, 54);
            b.ForeColor = Color.White;
            b.FlatAppearance.BorderSize = 0;
            b.Cursor = Cursors.Hand;
            b.TabStop = false;
        }
        StyleButton(previous, "Prev");
        StyleButton(playPause, "Play");
        StyleButton(next, "Next");
        previous.SetBounds(134, 58, 68, 26);
        playPause.SetBounds(208, 58, 78, 26);
        next.SetBounds(292, 58, 70, 26);
        previous.Click += (_, _) => player.Previous();
        playPause.Click += (_, _) => player.PlayPause();
        next.Click += (_, _) => player.Next();

        var modeLabel = new Label { Text = "Mode", AutoSize = true, ForeColor = Color.FromArgb(160, 160, 175), Location = new Point(134, 92) };
        var colorLabel = new Label { Text = "Colors", AutoSize = true, ForeColor = Color.FromArgb(160, 160, 175), Location = new Point(250, 92) };
        modeCombo.DropDownStyle = ComboBoxStyle.DropDownList;
        modeCombo.FlatStyle = FlatStyle.Flat;
        modeCombo.BackColor = Color.FromArgb(38, 38, 48);
        modeCombo.ForeColor = Color.White;
        modeCombo.SetBounds(134, 112, 112, 24);
        colorCombo.DropDownStyle = ComboBoxStyle.DropDownList;
        colorCombo.FlatStyle = FlatStyle.Flat;
        colorCombo.BackColor = Color.FromArgb(38, 38, 48);
        colorCombo.ForeColor = Color.White;
        colorCombo.SetBounds(250, 112, 112, 24);

        foreach (var m in Enum.GetValues<AnimationMode>()) modeCombo.Items.Add(new Choice(m.Title(), m));
        foreach (var c in Enum.GetValues<ColorSource>()) colorCombo.Items.Add(new Choice(c.Title(), c));
        modeCombo.SelectedIndexChanged += (_, _) =>
        {
            if (loading || modeCombo.SelectedItem is not Choice c || c.Value is not AnimationMode mode) return;
            Settings.Update(s => s.Mode = mode);
        };
        colorCombo.SelectedIndexChanged += (_, _) =>
        {
            if (loading || colorCombo.SelectedItem is not Choice c || c.Value is not ColorSource source) return;
            Settings.Update(s => s.ColorSource = source);
        };

        Controls.AddRange(new Control[] { art, title, artist, previous, playPause, next, modeLabel, colorLabel, modeCombo, colorCombo });

        Settings.Changed += OnSettingsChanged;
        timer.Tick += (_, _) => RefreshTrack();
        FormClosing += (_, e) =>
        {
            if (e.CloseReason == CloseReason.UserClosing && !allowClose)
            {
                e.Cancel = true;
                Hide();
                HiddenByUser?.Invoke();
            }
        };
        FormClosed += (_, _) =>
        {
            timer.Stop();
            Settings.Changed -= OnSettingsChanged;
            var old = art.Image;
            art.Image = null;
            old?.Dispose();
        };

        LoadFromSettings();
        RefreshTrack();
        timer.Start();
    }

    protected override void OnShown(EventArgs e)
    {
        base.OnShown(e);
        if (!placed)
        {
            placed = true;
            var area = Screen.PrimaryScreen?.WorkingArea ?? new Rectangle(0, 0, 1280, 720);
            Location = new Point(Math.Max(area.Left + 12, area.Right - Width - 24), Math.Max(area.Top + 12, area.Bottom - Height - 24));
        }
    }

    void OnSettingsChanged()
    {
        if (IsDisposed) return;
        if (InvokeRequired) { try { BeginInvoke(new Action(OnSettingsChanged)); } catch { } return; }
        LoadFromSettings();
        RefreshTrack();
    }

    void LoadFromSettings()
    {
        loading = true;
        try
        {
            var s = Settings.Current;
            for (int i = 0; i < modeCombo.Items.Count; i++)
                if (modeCombo.Items[i] is Choice c && c.Value is AnimationMode m && m == s.Mode) { modeCombo.SelectedIndex = i; break; }
            for (int i = 0; i < colorCombo.Items.Count; i++)
                if (colorCombo.Items[i] is Choice c && c.Value is ColorSource src && src == s.ColorSource) { colorCombo.SelectedIndex = i; break; }
        }
        finally { loading = false; }
    }

    void RefreshTrack()
    {
        if (IsDisposed) return;
        var t = player.Track;
        title.Text = t?.Title ?? "Nothing playing";
        artist.Text = t != null
            ? (string.IsNullOrWhiteSpace(t.Artist) ? t.Album : t.Artist)
            : (player.SessionApp is MusicApp app ? app.Name() + " is idle" : "Open Spotify or Apple Music");
        playPause.Text = t?.IsPlaying == true ? "Pause" : "Play";

        string key = t?.Key ?? "";
        if ((key != lastArtKey || (player.Artwork != null && art.Image == null)) && player.Artwork != null)
        {
            try
            {
                var old = art.Image;
                art.Image = new Bitmap(player.Artwork, new Size(112, 112));
                old?.Dispose();
            }
            catch { }
            lastArtKey = key;
        }
        else if (player.Artwork == null && art.Image != null)
        {
            var old = art.Image;
            art.Image = null;
            old?.Dispose();
            lastArtKey = "";
        }
    }
}
