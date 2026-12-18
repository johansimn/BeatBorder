using System;
using System.Drawing;
using System.Drawing.Drawing2D;
using System.Linq;
using System.Windows.Forms;

namespace BeatBorder;

/// First-run welcome (Welcome.swift): the app icon, "Welcome to BeatBorder", two numbered steps
/// with a button each, the launch-at-login switch, and Done. Windows needs no permissions for
/// either step, so each button checks that it works instead (and opens the music app if none is
/// running), and a step ticks itself off as soon as it does. Closing the window counts as done.
sealed class WelcomeForm : Form
{
    enum Step { Idle, Working, Done, Problem }

    sealed class StepRow
    {
        public Step State = Step.Idle;
        public string Problem = "";
        public double Since;
        public readonly Label Title = new() { AutoSize = false, UseMnemonic = false, ForeColor = Ui.Text };
        public readonly Label Detail = new() { AutoSize = false, UseMnemonic = false, ForeColor = Ui.Secondary };
        public readonly Label Message = new() { AutoSize = false, UseMnemonic = false, ForeColor = Ui.Orange, Visible = false };
        public readonly Label Status = new() { AutoSize = false, UseMnemonic = false, ForeColor = Ui.Secondary, TextAlign = ContentAlignment.MiddleRight, Visible = false };
        public readonly Button Button = new() { Text = "Check", FlatStyle = FlatStyle.Flat, UseMnemonic = false, BackColor = Ui.Control, ForeColor = Ui.Text, Cursor = Cursors.Hand };
        public Rectangle Circle;
        public int Number;
    }

    readonly NowPlayingMonitor player;
    readonly AudioCapture audio;
    readonly StepRow playerStep = new() { Number = 1 }, audioStep = new() { Number = 2 };
    readonly Label title = new() { AutoSize = false, UseMnemonic = false, Text = WelcomeLayout.Title, ForeColor = Ui.Text };
    readonly Label subtitle = new() { AutoSize = false, UseMnemonic = false, Text = WelcomeLayout.Subtitle, ForeColor = Ui.Secondary };
    readonly CheckBox launch = new() { AutoSize = false, UseMnemonic = false, Text = WelcomeLayout.LaunchAtLogin, ForeColor = Ui.Text };
    readonly Label footer = new() { AutoSize = false, UseMnemonic = false, Text = WelcomeLayout.Footer, ForeColor = Ui.Secondary, TextAlign = ContentAlignment.MiddleLeft };
    readonly Button done = new() { Text = "Done", FlatStyle = FlatStyle.Flat, UseMnemonic = false, BackColor = Ui.Accent, ForeColor = Color.White, Cursor = Cursors.Hand };
    readonly ToolTip tips = new();
    readonly System.Windows.Forms.Timer poll = new() { Interval = 500 };
    Bitmap? appIcon;
    Rectangle iconRect, powerCircle;
    float scale = 1;
    Font? titleFont, bodyFont, headlineFont, captionFont, buttonFont, numberFont;
    bool loading;

    public WelcomeForm(NowPlayingMonitor player, AudioCapture audio)
    {
        this.player = player;
        this.audio = audio;
        AutoScaleMode = AutoScaleMode.None;
        Text = WelcomeLayout.Title;
        FormBorderStyle = FormBorderStyle.FixedSingle;
        MaximizeBox = false;
        MinimizeBox = false;
        ShowInTaskbar = true;
        StartPosition = FormStartPosition.CenterScreen;
        BackColor = Ui.Background;
        ForeColor = Ui.Text;
        DoubleBuffered = true;
        try { if (Environment.ProcessPath is string exe) Icon = Icon.ExtractAssociatedIcon(exe); } catch { }
        ClientSize = new Size(WelcomeLayout.Width, WelcomeLayout.Height);

        foreach (var b in new[] { playerStep.Button, audioStep.Button, done }) b.FlatAppearance.BorderSize = 0;
        playerStep.Button.Click += (_, _) => CheckPlayer();
        audioStep.Button.Click += (_, _) => CheckAudio();
        playerStep.Button.AccessibleName = $"Check step 1: {WelcomeLayout.Step1}";
        audioStep.Button.AccessibleName = $"Check step 2: {WelcomeLayout.Step2}";
        launch.CheckedChanged += (_, _) => { if (!loading) SetLaunchAtLogin(launch.Checked); };
        done.Click += (_, _) => Close();
        AcceptButton = done;

        int tab = 0;
        foreach (var step in new[] { playerStep, audioStep })
        {
            step.Title.Text = step.Number == 1 ? WelcomeLayout.Step1 : WelcomeLayout.Step2;
            Controls.AddRange(new Control[] { step.Title, step.Detail, step.Message, step.Status, step.Button });
            step.Button.TabIndex = tab++;
        }
        launch.TabIndex = tab++;
        done.TabIndex = tab++;
        Controls.AddRange(new Control[] { title, subtitle, launch, footer, done });
        poll.Tick += (_, _) => Poll();
    }

    protected override void OnHandleCreated(EventArgs e)
    {
        base.OnHandleCreated(e);
        Native.UseDarkTitleBar(Handle);
    }

    protected override void OnLoad(EventArgs e)
    {
        base.OnLoad(e);
        ApplyScale(DeviceDpi / 96f);
        var area = Screen.FromControl(this).WorkingArea;
        Location = new Point(area.Left + Math.Max((area.Width - Width) / 2, 0), area.Top + Math.Max((area.Height - Height) / 2, 0));
        Poll();
        poll.Start();
    }

    protected override void OnShown(EventArgs e)
    {
        base.OnShown(e);
        done.Focus();
    }

    protected override void OnDpiChanged(DpiChangedEventArgs e)
    {
        base.OnDpiChanged(e);
        ApplyScale(e.DeviceDpiNew / 96f);
    }

    protected override void OnFormClosed(FormClosedEventArgs e)
    {
        poll.Stop();
        // Closing counts as done; BeatBorder shows what's missing in context (menu, Settings).
        if (!Settings.Current.WelcomeShown) Settings.Update(s => s.WelcomeShown = true);
        appIcon?.Dispose();
        base.OnFormClosed(e);
    }

    int S(int v) => Ui.S(v, scale);

    void ApplyScale(float s)
    {
        scale = Math.Max(s, 0.5f);
        var old = new[] { titleFont, bodyFont, headlineFont, captionFont, buttonFont, numberFont };
        titleFont = Ui.Font(26, scale, FontStyle.Bold);
        bodyFont = Ui.Font(13, scale);
        headlineFont = Ui.Semibold(13, scale);
        captionFont = Ui.Font(11, scale);
        buttonFont = Ui.Font(12.5f, scale);
        numberFont = Ui.Semibold(13, scale);
        title.Font = titleFont;
        subtitle.Font = bodyFont;
        foreach (var step in new[] { playerStep, audioStep })
        {
            step.Title.Font = headlineFont;
            step.Detail.Font = bodyFont;
            step.Message.Font = bodyFont;
            step.Status.Font = bodyFont;
            step.Button.Font = buttonFont;
        }
        launch.Font = bodyFont;
        footer.Font = captionFont;
        done.Font = buttonFont;
        ClientSize = new Size(S(WelcomeLayout.Width), S(WelcomeLayout.Height));
        appIcon?.Dispose();
        appIcon = null;
        try
        {
            if (Environment.ProcessPath is string exe && Icon.ExtractIcon(exe, 0, S(WelcomeLayout.Icon)) is Icon big)
            {
                using (big) appIcon = big.ToBitmap();
            }
        }
        catch { }
        foreach (var f in old) f?.Dispose();
        Relayout();
    }

    int TextHeight(Label l, int width)
    {
        if (l.Text.Length == 0) return 0;
        var size = TextRenderer.MeasureText(l.Text, l.Font, new Size(width, int.MaxValue), TextFormatFlags.WordBreak | TextFormatFlags.TextBoxControl);
        return size.Height;
    }

    void Relayout()
    {
        int pad = S(WelcomeLayout.Padding), width = ClientSize.Width - 2 * pad;
        iconRect = new Rectangle(pad, pad, S(WelcomeLayout.Icon), S(WelcomeLayout.Icon));
        int y = iconRect.Bottom + S(6);
        int th = TextHeight(title, width);
        title.Bounds = new Rectangle(pad, y, width, th);
        y += th + S(6);
        int sh = TextHeight(subtitle, width);
        subtitle.Bounds = new Rectangle(pad, y, width, sh);
        y += sh + S(WelcomeLayout.Spacing);

        string apps = UiText.AppList(NowPlayingMonitor.InstalledNames());
        playerStep.Detail.Text = WelcomeLayout.Step1Detail(apps);
        audioStep.Detail.Text = WelcomeLayout.Step2Detail(apps);
        foreach (var step in new[] { playerStep, audioStep })
        {
            int circle = S(WelcomeLayout.StepCircle), textX = pad + circle + S(WelcomeLayout.StepGap);
            int bw = S(WelcomeLayout.ButtonWidth), bh = S(28);
            int textW = ClientSize.Width - pad - bw - S(12) - textX;
            step.Circle = new Rectangle(pad, y, circle, circle);
            int ty = y + S(4);
            int h1 = TextHeight(step.Title, textW);
            step.Title.Bounds = new Rectangle(textX, ty, textW, h1);
            ty += h1 + S(4);
            int h2 = TextHeight(step.Detail, textW);
            step.Detail.Bounds = new Rectangle(textX, ty, textW, h2);
            ty += h2;
            step.Message.Text = step.State == Step.Problem ? step.Problem : "";
            step.Message.Visible = step.State == Step.Problem;
            if (step.Message.Visible)
            {
                ty += S(4);
                int h3 = TextHeight(step.Message, textW);
                step.Message.Bounds = new Rectangle(textX, ty, textW, h3);
                ty += h3;
            }
            step.Button.Bounds = new Rectangle(ClientSize.Width - pad - bw, y, bw, bh);
            step.Status.Bounds = step.Button.Bounds;
            y = Math.Max(ty, y + circle) + S(WelcomeLayout.Spacing);
        }

        powerCircle = new Rectangle(pad, y, S(WelcomeLayout.StepCircle), S(WelcomeLayout.StepCircle));
        int lx = powerCircle.Right + S(WelcomeLayout.StepGap);
        launch.Bounds = new Rectangle(lx, y, ClientSize.Width - pad - lx, powerCircle.Height);

        int dw = S(WelcomeLayout.DoneWidth), dh = S(WelcomeLayout.DoneHeight);
        done.Bounds = new Rectangle(ClientSize.Width - pad - dw, ClientSize.Height - pad - dh, dw, dh);
        footer.Bounds = new Rectangle(pad, done.Top, done.Left - S(12) - pad, dh);
        Invalidate();
    }

    void Poll()
    {
        if (IsDisposed) return;
        loading = true;
        var startup = TrayApp.StartupStatus;
        launch.Checked = startup is StartupState.On or StartupState.NeedsApproval;
        launch.Enabled = startup != StartupState.Unavailable;
        tips.SetToolTip(launch, startup == StartupState.Unavailable ? "Unzip BeatBorder to a folder of its own to launch it at login."
                                : startup == StartupState.NeedsApproval ? "Needs your approval in Windows Settings." : null);
        loading = false;

        double now = Clock.Now;
        // Step 1 is done once Windows lists a session from Spotify or Apple Music.
        if (playerStep.State != Step.Done && player.SessionApp != null) playerStep.State = Step.Done;
        else if (playerStep.State == Step.Working && now - playerStep.Since > 3)
            Set(playerStep, Step.Problem, $"Play something in {(player.PreferredPlayer ?? player.ActivePlayer).Name()} once, then press Check again.");

        var status = audio.Status;
        if (audioStep.State != Step.Done && status.Kind == BeatStatusKind.Listening) audioStep.State = Step.Done;
        else if (audioStep.State == Step.Working && status.Kind == BeatStatusKind.Failed)
            Set(audioStep, Step.Problem, status.Message.Length > 0 ? status.Message : "BeatBorder couldn't listen to the music.");
        else if (audioStep.State == Step.Working && now - audioStep.Since > 1.5 && status.Kind is BeatStatusKind.Waiting or BeatStatusKind.Silent or BeatStatusKind.Off)
            Set(audioStep, Step.Problem, $"Press play in {player.ActivePlayer.Name()} and the light starts moving.");
        ShowStep(playerStep);
        ShowStep(audioStep);
    }

    void Set(StepRow step, Step state, string problem = "")
    {
        step.State = state;
        step.Problem = problem;
        step.Since = Clock.Now;
        ShowStep(step);
        Relayout();
    }

    void ShowStep(StepRow step)
    {
        bool hasButton = step.State is Step.Idle or Step.Problem;
        step.Button.Visible = hasButton;
        step.Status.Visible = !hasButton;
        step.Status.Text = step.State == Step.Done ? "Ready" : step.State == Step.Working ? "Checking…" : "";
        string name = $"Step {step.Number}: {step.Title.Text}";
        step.Title.AccessibleName = step.State == Step.Done ? name + ", ready" : name;
        if (step.Message.Visible != (step.State == Step.Problem)) Relayout();
        Invalidate(step.Circle);
    }

    /// Step 1: check that Windows lists the music app's session; open the app if none is running.
    void CheckPlayer()
    {
        player.Refresh();
        var installed = new[] { MusicApp.Spotify, MusicApp.AppleMusic }.Where(a => a.IsInstalled()).ToArray();
        if (player.SessionApp != null) { Set(playerStep, Step.Done); return; }
        if (!installed.Any(a => a.IsRunning()))
        {
            if (installed.Length == 0) Set(playerStep, Step.Problem, "Install Spotify or use Apple Music, then come back.");
            else
            {
                player.OpenPlayer();
                Set(playerStep, Step.Problem, $"Opening {player.PreferredPlayer?.Name() ?? "your music app"}… press Check again once it's open.");
            }
            return;
        }
        Set(playerStep, Step.Working);
    }

    /// Step 2: make sure the light listens (Music Sync if the animation doesn't) and wait for sound.
    void CheckAudio()
    {
        if (!Settings.Current.Mode.NeedsBeat()) Settings.Update(s => s.Mode = AnimationMode.MusicSync);
        if (!Settings.Current.Enabled) Settings.Update(s => s.Enabled = true);
        if (audio.Status.Kind == BeatStatusKind.Listening) { Set(audioStep, Step.Done); return; }
        Set(audioStep, Step.Working);
    }

    void SetLaunchAtLogin(bool on)
    {
        try { TrayApp.SetStartWithWindows(on); }
        catch (Exception e) { Log.Write("Launch at login: " + e.Message); }
        if (TrayApp.StartupStatus == StartupState.NeedsApproval) Ui.Open("ms-settings:startupapps");
        Poll();
    }

    protected override void OnPaint(PaintEventArgs e)
    {
        base.OnPaint(e);
        var g = e.Graphics;
        g.SmoothingMode = SmoothingMode.AntiAlias;
        g.InterpolationMode = InterpolationMode.HighQualityBicubic;
        if (appIcon != null) g.DrawImage(appIcon, iconRect);
        foreach (var step in new[] { playerStep, audioStep })
        {
            bool ok = step.State == Step.Done;
            using (var fill = new SolidBrush(ok ? Color.FromArgb(51, Ui.Green) : Color.FromArgb(38, Ui.Secondary)))
                g.FillEllipse(fill, step.Circle);
            if (ok) Glyphs.Draw(g, Glyph.Check, RectangleF.Inflate(step.Circle, -S(7), -S(7)), Ui.Green);
            else if (numberFont != null)
                TextRenderer.DrawText(g, step.Number.ToString(), numberFont, step.Circle, Ui.Text,
                                      TextFormatFlags.HorizontalCenter | TextFormatFlags.VerticalCenter | TextFormatFlags.NoPadding);
        }
        using (var fill = new SolidBrush(Color.FromArgb(30, Ui.Secondary))) g.FillEllipse(fill, powerCircle);
        Glyphs.Draw(g, Glyph.Power, RectangleF.Inflate(powerCircle, -S(7), -S(7)), Ui.Text);
    }
}
