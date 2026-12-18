using System;
using System.Collections.Generic;
using System.Drawing;
using System.Drawing.Drawing2D;
using System.Linq;
using System.Numerics;
using System.Windows.Forms;

namespace BeatBorder;

/// The Settings window (SettingsWindow.swift): the Mac's grouped form, section by section, in a
/// 480 × 720 window that scrolls. It isn't modal, follows changes made elsewhere (the tray menu, a
/// theme) as they happen, refreshes its status lines every second while open, remembers where it was,
/// and works with the keyboard and screen readers. Rows come from SettingsModel and their positions
/// from SettingsLayout, both plain code checked by the parity tests.
sealed class SettingsForm : Form
{
    const string FrameName = "BeatBorderSettings";

    sealed class Choice
    {
        public readonly string Label;
        public readonly object Value;
        public Choice(string label, object value) { Label = label; Value = value; }
        public override string ToString() => Label;
    }

    /// One row's controls: how to lay them out and how to show a model row.
    sealed class RowView
    {
        public readonly Control[] Controls;
        public readonly Action<Rectangle> Place;
        public readonly Action<SettingsRow> Apply;
        public RowView(Control[] controls, Action<Rectangle> place, Action<SettingsRow>? apply = null)
        {
            Controls = controls;
            Place = place;
            Apply = apply ?? (_ => { });
        }
    }

    /// The scrolling content: draws the grouped cards and their dividers behind the rows.
    sealed class CardPanel : Panel
    {
        public SettingsLayout.Result? Cards;
        public float Zoom = 1;

        public CardPanel()
        {
            DoubleBuffered = true;
            BackColor = Ui.Background;
        }

        protected override void OnPaint(PaintEventArgs e)
        {
            base.OnPaint(e);
            if (Cards == null) return;
            var g = e.Graphics;
            g.SmoothingMode = SmoothingMode.AntiAlias;
            using var fill = new SolidBrush(Ui.Card);
            using var line = new Pen(Ui.Divider, Math.Max(1, Zoom * 0.75f));
            foreach (var card in Cards.Cards)
            {
                var r = new RectangleF(card.X * Zoom, card.Y * Zoom, card.Width * Zoom, card.Height * Zoom);
                using var path = Ui.Rounded(r, SettingsLayout.CornerRadius * Zoom);
                g.FillPath(fill, path);
                g.SmoothingMode = SmoothingMode.None;
                foreach (int y in card.Dividers)
                {
                    float py = MathF.Round(y * Zoom);
                    g.DrawLine(line, r.Left + SettingsLayout.Inset * Zoom, py, r.Right - SettingsLayout.Inset * Zoom, py);
                }
                g.SmoothingMode = SmoothingMode.AntiAlias;
            }
        }
    }

    readonly NowPlayingMonitor player;
    readonly AudioCapture audio;
    readonly Action quit;
    readonly Panel scrollHost = new() { Dock = DockStyle.Fill, AutoScroll = true, BackColor = Ui.Background };
    readonly CardPanel content = new();
    readonly ToolTip tips = new() { AutoPopDelay = 12000, InitialDelay = 500 };
    readonly Dictionary<string, RowView> views = new();
    readonly Dictionary<string, Label> headers = new();
    readonly Dictionary<string, Label> footers = new();
    readonly List<Label> captionLabels = new();
    readonly Dictionary<ColorSource, Bitmap?> swatches = new();
    readonly System.Windows.Forms.Timer statusTimer = new() { Interval = 1000 };
    readonly int[] segmentWidths = { 84, 70, 146 };

    // Controls the refresh writes values into.
    readonly Dictionary<string, CheckBox> toggles = new();
    readonly Dictionary<string, FormComboBox> pickers = new();
    readonly Dictionary<string, (FormSlider Slider, Label Value)> sliders = new();
    readonly Dictionary<AnimationMode, RadioButton> modeRadios = new();
    readonly Dictionary<ColorStyle, RadioButton> styleRadios = new();
    readonly Dictionary<string, Button> colorButtons = new();
    readonly Button earlierButton = new(), laterButton = new(), resetButton = new();
    readonly Label beatStatusLabel = new();

    float scale = 1;
    Font bodyFont, captionFont, headerFont, choiceTitleFont;
    List<SettingsSection> model = new();
    SettingsLayout.Result? layout;
    bool loading;
    int tabIndex;

    public SettingsForm(NowPlayingMonitor player, AudioCapture audio, Action quit)
    {
        this.player = player;
        this.audio = audio;
        this.quit = quit;
        AutoScaleMode = AutoScaleMode.None;
        Text = "BeatBorder Settings";
        FormBorderStyle = FormBorderStyle.FixedSingle;
        MaximizeBox = false;
        MinimizeBox = true;
        ShowInTaskbar = true;
        KeyPreview = true;
        BackColor = Ui.Background;
        ForeColor = Ui.Text;
        StartPosition = FormStartPosition.Manual;
        try { if (Environment.ProcessPath is string exe) Icon = Icon.ExtractAssociatedIcon(exe); } catch { }

        bodyFont = Ui.Font(13, 1);
        captionFont = Ui.Font(11, 1);
        headerFont = Ui.Semibold(12, 1);
        choiceTitleFont = Ui.Font(13, 1);

        scrollHost.Controls.Add(content);
        Controls.Add(scrollHost);
        BuildRows();

        // Place it before the handle exists, so it's created on the right display.
        var size = new Size(SettingsLayout.ClientWidth, SettingsLayout.ClientHeight);
        ClientSize = size;
        Location = InitialLocation(Size);

        statusTimer.Tick += (_, _) => RefreshStatus();
        Settings.Changed += OnSettingsChanged;
        player.Changed += OnPlayerChanged;
    }

    public void ShowAndActivate()
    {
        if (!Visible) Show();
        if (WindowState == FormWindowState.Minimized) WindowState = FormWindowState.Normal;
        Activate();
        BringToFront();
    }

    static Point InitialLocation(Size size)
    {
        var screens = Screen.AllScreens.Select(s => (s.WorkingArea.X, s.WorkingArea.Y, s.WorkingArea.Width, s.WorkingArea.Height)).ToList();
        if (WindowFrames.Load(FrameName) is (int x, int y) && WindowFrames.IsOnScreen(x, y, size.Width, size.Height, screens))
            return new Point(x, y);
        var area = Screen.PrimaryScreen?.WorkingArea ?? new Rectangle(0, 0, 1280, 800);
        return new Point(area.Left + Math.Max((area.Width - size.Width) / 2, 0), area.Top + Math.Max((area.Height - size.Height) / 2, 0));
    }

    protected override void OnHandleCreated(EventArgs e)
    {
        base.OnHandleCreated(e);
        Native.UseDarkTitleBar(Handle);
    }

    protected override void OnLoad(EventArgs e)
    {
        base.OnLoad(e);
        bool remembered = WindowFrames.Load(FrameName) != null;
        ApplyScale(DeviceDpi / 96f);
        if (!remembered)
        {
            var area = Screen.FromControl(this).WorkingArea;
            Location = new Point(area.Left + Math.Max((area.Width - Width) / 2, 0), area.Top + Math.Max((area.Height - Height) / 2, 0));
        }
        RefreshAll();
    }

    protected override void OnShown(EventArgs e)
    {
        base.OnShown(e);
        statusTimer.Start();
    }

    protected override void OnDpiChanged(DpiChangedEventArgs e)
    {
        base.OnDpiChanged(e);
        ApplyScale(e.DeviceDpiNew / 96f);
        Location = e.SuggestedRectangle.Location;
        RefreshAll();
    }

    protected override void OnResizeEnd(EventArgs e)
    {
        base.OnResizeEnd(e);
        if (WindowState == FormWindowState.Normal) WindowFrames.Save(FrameName, Left, Top);
    }

    protected override void OnKeyDown(KeyEventArgs e)
    {
        base.OnKeyDown(e);
        if (e.KeyCode == Keys.Escape && !e.Handled && ActiveControl is not ComboBox { DroppedDown: true }) { e.Handled = true; Close(); }
    }

    protected override void OnFormClosing(FormClosingEventArgs e)
    {
        base.OnFormClosing(e);
        if (!e.Cancel && WindowState == FormWindowState.Normal) WindowFrames.Save(FrameName, Left, Top);
    }

    protected override void OnFormClosed(FormClosedEventArgs e)
    {
        statusTimer.Stop();
        Settings.Changed -= OnSettingsChanged;
        player.Changed -= OnPlayerChanged;
        foreach (var b in swatches.Values) b?.Dispose();
        swatches.Clear();
        base.OnFormClosed(e);
    }

    void OnSettingsChanged()
    {
        if (IsDisposed || !IsHandleCreated) return;
        if (InvokeRequired) { BeginInvoke(new Action(OnSettingsChanged)); return; }
        RefreshAll();
    }

    void OnPlayerChanged()
    {
        if (IsDisposed || !IsHandleCreated) return;
        RefreshAll();
    }

    void ApplyScale(float newScale)
    {
        scale = Math.Max(newScale, 0.5f);
        content.Zoom = scale;
        var oldFonts = new[] { bodyFont, captionFont, headerFont, choiceTitleFont };
        bodyFont = Ui.Font(13, scale);
        captionFont = Ui.Font(11, scale);
        headerFont = Ui.Semibold(12, scale);
        choiceTitleFont = Ui.Font(13, scale);
        Font = bodyFont;
        foreach (var l in captionLabels) l.Font = captionFont;
        foreach (var l in headers.Values) l.Font = headerFont;
        foreach (var l in footers.Values) l.Font = captionFont;
        foreach (var r in modeRadios.Values) r.Font = choiceTitleFont;
        foreach (var c in pickers.Values) if (c.DrawMode == DrawMode.OwnerDrawFixed) c.ItemHeight = S(20);
        ClientSize = new Size(S(SettingsLayout.ClientWidth), S(SettingsLayout.ClientHeight));
        foreach (var f in oldFonts) f.Dispose();
    }

    int S(int v) => Ui.S(v, scale);

    Rectangle Px(SettingsLayout.Placement p) => new(S(p.X), S(p.Y), S(p.Width), S(p.Height));

    // MARK: Building

    T Add<T>(T c, Control? parent = null) where T : Control
    {
        c.TabIndex = tabIndex++;
        (parent ?? content).Controls.Add(c);
        return c;
    }

    Label NewLabel(string text, bool caption = false, Control? parent = null)
    {
        var l = new Label
        {
            Text = text, AutoSize = false, UseMnemonic = false, BackColor = Ui.Card,
            ForeColor = caption ? Ui.Secondary : Ui.Text, TextAlign = caption ? ContentAlignment.TopLeft : ContentAlignment.MiddleLeft,
        };
        if (caption) { l.Font = captionFont; captionLabels.Add(l); }
        (parent ?? content).Controls.Add(l);
        return l;
    }

    Button NewButton(string text, Action click)
    {
        var b = Add(new Button
        {
            Text = text, FlatStyle = FlatStyle.Flat, BackColor = Ui.Control, ForeColor = Ui.Text, UseMnemonic = false,
            Cursor = Cursors.Hand, AccessibleName = text,
        });
        b.FlatAppearance.BorderSize = 0;
        b.Click += (_, _) => click();
        return b;
    }

    void Toggle(string id, string label, Action<bool> set)
    {
        var c = Add(new CheckBox
        {
            Text = label, AutoSize = false, BackColor = Ui.Card, ForeColor = Ui.Text, UseMnemonic = false,
            CheckAlign = ContentAlignment.MiddleRight, TextAlign = ContentAlignment.MiddleLeft,
        });
        c.CheckedChanged += (_, _) => { if (!loading) set(c.Checked); };
        toggles[id] = c;
        views[id] = new RowView(new Control[] { c }, r => c.Bounds = r, row =>
        {
            c.Text = row.Label;
            c.Enabled = row.Enabled;
            c.AccessibleDescription = row.Help.Length > 0 ? row.Help : null;
            tips.SetToolTip(c, row.Help.Length > 0 ? row.Help : null);
        });
    }

    void Picker(string id, string label, IEnumerable<Choice> choices, Action<object> set, bool swatchItems = false)
    {
        var l = NewLabel(label);
        var c = Add(new FormComboBox
        {
            DropDownStyle = ComboBoxStyle.DropDownList, FlatStyle = FlatStyle.Flat, BackColor = Ui.Control, ForeColor = Ui.Text,
            AccessibleName = label, ScrollHost = scrollHost, IntegralHeight = false, MaxDropDownItems = 14,
        });
        foreach (var choice in choices) c.Items.Add(choice);
        if (swatchItems)
        {
            c.DrawMode = DrawMode.OwnerDrawFixed;
            c.ItemHeight = 20;
            c.DrawItem += DrawSwatchItem;
        }
        c.SelectedIndexChanged += (_, _) => { if (!loading && c.SelectedItem is Choice ch) set(ch.Value); };
        pickers[id] = c;
        views[id] = new RowView(new Control[] { l, c }, r =>
        {
            int w = S(SettingsLayout.PickerWidth);
            c.Width = w;
            c.Location = new Point(r.Right - w, r.Top + (r.Height - c.Height) / 2);
            l.Bounds = new Rectangle(r.Left, r.Top, r.Width - w - S(8), r.Height);
        }, row => { l.Text = row.Label; c.AccessibleName = row.Label; c.Enabled = row.Enabled; });
    }

    void Slider(string id, string label, int min, int max, Action<int> set)
    {
        var l = NewLabel(label);
        var value = NewLabel("");
        value.TextAlign = ContentAlignment.MiddleRight;
        value.ForeColor = Ui.Secondary;
        var bar = Add(new FormSlider
        {
            Minimum = min, Maximum = max, SmallChange = 1, LargeChange = Math.Max(1, (max - min) / 20),
            TickStyle = TickStyle.None, AutoSize = false, BackColor = Ui.Card, AccessibleName = label, ScrollHost = scrollHost,
        });
        bar.Scroll += (_, _) => { if (!loading) set(bar.Value); };
        sliders[id] = (bar, value);
        views[id] = new RowView(new Control[] { l, bar, value }, r =>
        {
            int labelW = S(104), valueW = S(SettingsLayout.SliderValueWidth), barH = S(26);
            l.Bounds = new Rectangle(r.Left, r.Top, labelW, r.Height);
            value.Bounds = new Rectangle(r.Right - valueW, r.Top, valueW, r.Height);
            bar.Bounds = new Rectangle(r.Left + labelW, r.Top + (r.Height - barH) / 2, r.Width - labelW - valueW - S(4), barH);
        }, row =>
        {
            l.Text = row.Label;
            bar.AccessibleName = row.Label;
            value.Text = row.Text;
            bar.AccessibleDescription = row.Text;
        });
    }

    void Caption(string id)
    {
        var l = NewLabel("", caption: true);
        views[id] = new RowView(new Control[] { l }, r => l.Bounds = new Rectangle(r.Left, r.Top + S(7), r.Width, r.Height - S(10)),
                                row => l.Text = row.Text);
    }

    /// A row with a caption on the left and one button on the right.
    void CaptionButton(string id, Action click)
    {
        var l = NewLabel("", caption: true);
        l.TextAlign = ContentAlignment.MiddleLeft;
        var b = NewButton("", click);
        int buttonWidth = 96;
        views[id] = new RowView(new Control[] { l, b }, r =>
        {
            int bw = S(buttonWidth), bh = S(SettingsLayout.ButtonHeight);
            b.Bounds = new Rectangle(r.Right - bw, r.Top + (r.Height - bh) / 2, bw, bh);
            l.Bounds = new Rectangle(r.Left, r.Top, r.Width - bw - S(12), r.Height);
        }, row =>
        {
            l.Text = row.Text;
            b.Text = row.Label;
            b.AccessibleName = row.Label;
            buttonWidth = SettingsLayout.ButtonsWidth(row);
        });
    }

    void ButtonRow(string id, params (Button Button, int Width)[] buttons)
    {
        views[id] = new RowView(buttons.Select(b => (Control)b.Button).ToArray(), r =>
        {
            int x = r.Left, bh = S(SettingsLayout.ButtonHeight);
            foreach (var (b, w) in buttons)
            {
                b.Bounds = new Rectangle(x, r.Top + (r.Height - bh) / 2, S(w), bh);
                x += S(w) + S(8);
            }
        });
    }

    void ColorRow(string id, string label, int slot)
    {
        var l = NewLabel(label);
        var b = NewButton("", () => TrayApp.PickGradientColor(this, slot));
        b.TextImageRelation = TextImageRelation.ImageBeforeText;
        b.ImageAlign = ContentAlignment.MiddleLeft;
        b.TextAlign = ContentAlignment.MiddleRight;
        colorButtons[id] = b;
        views[id] = new RowView(new Control[] { l, b }, r =>
        {
            int bw = S(132), bh = S(SettingsLayout.ButtonHeight);
            b.Bounds = new Rectangle(r.Right - bw, r.Top + (r.Height - bh) / 2, bw, bh);
            l.Bounds = new Rectangle(r.Left, r.Top, r.Width - bw - S(8), r.Height);
        }, row => l.Text = row.Label);
    }

    void BuildRows()
    {
        // General
        Toggle("enabled", "Light on", v => Settings.Update(s => s.Enabled = v));
        Picker("musicSource", "Music from", Enum.GetValues<MusicSource>().Select(m => new Choice(m.Title(), m)),
               v => Settings.Update(s => s.MusicSource = (MusicSource)v));
        Toggle("launchAtLogin", "Launch at login", SetLaunchAtLogin);
        Caption("launchNote");
        CaptionButton("launchApproval", () => Ui.Open("ms-settings:startupapps"));
        Toggle("miniPlayer", "Mini player", v => Settings.Update(s => s.MiniPlayer = v));

        // Light: the animation list (title and caption per mode, like the Mac's inline picker).
        var modeGroup = Add(new Panel { BackColor = Ui.Card, AccessibleName = "Animation", AccessibleRole = AccessibleRole.Grouping });
        var modeTitle = NewLabel("Animation", parent: modeGroup);
        var subtitles = new List<Label>();
        foreach (var m in Enum.GetValues<AnimationMode>())
        {
            var mode = m;
            var radio = Add(new RadioButton
            {
                Text = m.Title(), AutoSize = false, BackColor = Ui.Card, ForeColor = Ui.Text, UseMnemonic = false,
                AccessibleName = m.Title(), AccessibleDescription = m.Subtitle(), Font = choiceTitleFont,
            }, modeGroup);
            radio.CheckedChanged += (_, _) => { if (!loading && radio.Checked) Settings.Update(s => s.Mode = mode); };
            var sub = NewLabel(m.Subtitle(), caption: true, parent: modeGroup);
            sub.Click += (_, _) => { radio.Checked = true; radio.Focus(); };
            modeRadios[m] = radio;
            subtitles.Add(sub);
        }
        views["mode"] = new RowView(new Control[] { modeGroup }, r =>
        {
            modeGroup.Bounds = r;
            modeTitle.Bounds = new Rectangle(0, 0, r.Width, S(SettingsLayout.ChoicesHeaderHeight));
            int i = 0, indent = S(18);
            foreach (var m in Enum.GetValues<AnimationMode>())
            {
                int top = S(SettingsLayout.ChoicesHeaderHeight + i * SettingsLayout.ChoiceHeight);
                modeRadios[m].Bounds = new Rectangle(0, top + S(2), r.Width, S(19));
                subtitles[i].Bounds = new Rectangle(indent, top + S(21), r.Width - indent, S(15));
                i++;
            }
        });

        Picker("colorSource", "Colors", Enum.GetValues<ColorSource>().Select(c => new Choice(c.Title(), c)),
               v => Settings.Update(s => s.ColorSource = (ColorSource)v), swatchItems: true);

        // Color match: a segmented control.
        var styleLabel = NewLabel("Color match");
        var styleGroup = Add(new Panel { BackColor = Ui.Card, AccessibleName = "Color match", AccessibleRole = AccessibleRole.Grouping });
        foreach (var st in Enum.GetValues<ColorStyle>())
        {
            var style = st;
            var radio = Add(new RadioButton
            {
                Text = st.Title(), Appearance = Appearance.Button, FlatStyle = FlatStyle.Flat, TextAlign = ContentAlignment.MiddleCenter,
                BackColor = Ui.Control, ForeColor = Ui.Text, UseMnemonic = false, AccessibleName = st.Title(),
                AccessibleDescription = st.Subtitle(), Cursor = Cursors.Hand,
            }, styleGroup);
            radio.FlatAppearance.BorderColor = Ui.Card;
            radio.FlatAppearance.BorderSize = 1;
            radio.FlatAppearance.CheckedBackColor = Ui.Accent;
            radio.CheckedChanged += (_, _) => { if (!loading && radio.Checked) Settings.Update(s => s.ColorStyle = style); };
            styleRadios[st] = radio;
        }
        views["colorStyle"] = new RowView(new Control[] { styleLabel, styleGroup }, r =>
        {
            int w = S(SettingsLayout.SegmentedWidth), h = S(SettingsLayout.ButtonHeight);
            styleGroup.Bounds = new Rectangle(r.Right - w, r.Top + (r.Height - h) / 2, w, h);
            styleLabel.Bounds = new Rectangle(r.Left, r.Top, r.Width - w - S(8), r.Height);
            int x = 0, i = 0;
            foreach (var st in Enum.GetValues<ColorStyle>())
            {
                int sw = i == segmentWidths.Length - 1 ? w - x : S(segmentWidths[i]);
                styleRadios[st].Bounds = new Rectangle(x, 0, sw, h);
                x += sw;
                i++;
            }
        });
        Caption("colorStyleNote");
        Toggle("whiteCoverAccents", "Use accent colors on white covers", v => Settings.Update(s => s.WhiteCoverAccents = v));
        ColorRow("customA", "Gradient start", 0);
        ColorRow("customB", "Gradient end", 1);
        Slider("intensity", "Glow", 20, 150, t => Settings.Update(s => s.Intensity = t / 100.0));
        Slider("thickness", "Width", 20, 500, t => Settings.Update(s => s.Thickness = t));
        Toggle("movingLights", "Moving lights", v => Settings.Update(s => s.MovingLights = v));
        Toggle("equalizer", "Equalizer edges", v => Settings.Update(s => s.Equalizer = v));

        // Performance
        Picker("quality", "Quality", Enum.GetValues<Quality>().Select(q => new Choice(q.Title(), q)), v => Settings.Update(s => s.Quality = (Quality)v));
        Caption("qualityNote");
        Picker("frameRateLimit", "Frame rate", Enum.GetValues<FrameRateLimit>().Select(f => new Choice(f.Title(), f)),
               v => Settings.Update(s => s.FrameRateLimit = (FrameRateLimit)v));
        Caption("frameRateNote");
        Picker("resolution", "Resolution", Enum.GetValues<RenderResolution>().Select(r => new Choice(r.Title(), r)),
               v => Settings.Update(s => s.Resolution = (RenderResolution)v));
        Caption("resolutionNote");

        // Theme
        Caption("themeNote");
        ButtonRow("themeButtons", (NewButton("Export Theme…", ExportTheme), 116), (NewButton("Import Theme…", ImportTheme), 116));

        // Beat
        Slider("sensitivity", "Beat punch", 0, 100, t => Settings.Update(s => s.Sensitivity = t / 100.0));
        Slider("syncOffset", "Beat timing", -100, 300, t => Settings.Update(s => s.SyncOffset = t));
        StyleButton(earlierButton, "5 ms Earlier", () => Settings.Update(s => s.SyncOffset = UiText.EarlierOffset(s.SyncOffset)));
        StyleButton(laterButton, "5 ms Later", () => Settings.Update(s => s.SyncOffset = UiText.LaterOffset(s.SyncOffset)));
        StyleButton(resetButton, "Reset", () => Settings.Update(s => s.SyncOffset = 0));
        ButtonRow("timingButtons", (earlierButton, 100), (laterButton, 92), (resetButton, 70));
        Caption("latencyNote");
        beatStatusLabel.AutoSize = false;
        beatStatusLabel.UseMnemonic = false;
        beatStatusLabel.BackColor = Ui.Card;
        beatStatusLabel.ForeColor = Ui.Secondary;
        beatStatusLabel.TextAlign = ContentAlignment.MiddleLeft;
        content.Controls.Add(beatStatusLabel);
        views["beatStatus"] = new RowView(new Control[] { beatStatusLabel }, r => beatStatusLabel.Bounds = r, row => beatStatusLabel.Text = row.Text);

        // Displays
        Picker("displays", "Show on", new[] { new Choice("All Displays", DisplayScope.All), new Choice("Main Display Only", DisplayScope.Main) },
               v => Settings.Update(s => s.Displays = (DisplayScope)v));
        Toggle("hdr", "HDR glow", _ => { });
        Caption("hdrNote");
        Toggle("hideFromCapture", "Hide glow in screen recordings", v => Settings.Update(s => s.HideFromCapture = v));

        // Updates
        Toggle("autoCheckUpdates", "Check for updates automatically", v => Settings.Update(s => s.AutoCheckUpdates = v));
        CaptionButton("updatesRow", () => _ = UpdaterUI.CheckAsync(this, manual: true, quit));
        CaptionButton("logsRow", () => Ui.Open(Settings.Folder));

        // Accessibility
        Toggle("reduceFlashing", "Reduce flashing", v => Settings.Update(s => s.ReduceFlashing = v));

        // Star
        var star = new PictureBox { BackColor = Ui.Card, SizeMode = PictureBoxSizeMode.CenterImage, AccessibleRole = AccessibleRole.Graphic, AccessibleName = "" };
        content.Controls.Add(star);
        var link = Add(new LinkLabel
        {
            Text = UiText.StarLink, AutoSize = false, BackColor = Ui.Card, TextAlign = ContentAlignment.MiddleLeft, UseMnemonic = false,
            LinkColor = Color.FromArgb(160, 140, 255), ActiveLinkColor = Color.FromArgb(200, 186, 255), LinkBehavior = LinkBehavior.HoverUnderline,
        });
        link.LinkClicked += (_, _) => Ui.Open(UiText.StarUrl);
        var dismiss = Add(new LinkLabel
        {
            Text = "Dismiss", AutoSize = false, BackColor = Ui.Card, TextAlign = ContentAlignment.MiddleRight, UseMnemonic = false,
            LinkColor = Ui.Secondary, ActiveLinkColor = Ui.Text, LinkBehavior = LinkBehavior.HoverUnderline,
        });
        dismiss.LinkClicked += (_, _) => Settings.Update(s => s.HideStarPrompt = true);
        views["star"] = new RowView(new Control[] { star, link, dismiss }, r =>
        {
            int g = S(16);
            star.Bounds = new Rectangle(r.Left, r.Top + (r.Height - g) / 2, g, g);
            if (star.Image == null || star.Image.Width != g)
            {
                star.Image?.Dispose();
                star.Image = Glyphs.Render(Glyph.Star, g, Ui.Secondary);
            }
            link.Font = captionFont;
            dismiss.Font = captionFont;
            dismiss.Bounds = new Rectangle(r.Right - S(70), r.Top, S(70), r.Height);
            link.Bounds = new Rectangle(r.Left + g + S(8), r.Top, r.Width - g - S(8) - S(74), r.Height);
        });

        foreach (var title in SettingsModel.SectionTitles.Where(t => t.Length > 0))
        {
            var h = new Label { Text = title, AutoSize = false, UseMnemonic = false, BackColor = Ui.Background, ForeColor = Ui.Secondary, Font = headerFont };
            content.Controls.Add(h);
            headers[title] = h;
        }
        var footer = new Label { AutoSize = false, UseMnemonic = false, BackColor = Ui.Background, ForeColor = Ui.Secondary, Font = captionFont };
        content.Controls.Add(footer);
        footers["Accessibility"] = footer;
    }

    void StyleButton(Button b, string text, Action click)
    {
        b.Text = text;
        b.FlatStyle = FlatStyle.Flat;
        b.BackColor = Ui.Control;
        b.ForeColor = Ui.Text;
        b.UseMnemonic = false;
        b.Cursor = Cursors.Hand;
        b.AccessibleName = text;
        b.FlatAppearance.BorderSize = 0;
        b.Click += (_, _) => click();
        b.TabIndex = tabIndex++;
        content.Controls.Add(b);
    }

    // MARK: Refreshing

    SettingsContext Context() => new(player.ActivePlayer.Name(), UiText.Round(audio.DetectedLatency * 1000), audio.Status, TrayApp.StartupStatus);

    void RefreshAll()
    {
        if (IsDisposed) return;
        loading = true;
        try
        {
            var s = Settings.Current;
            model = SettingsModel.Build(s, Context());

            toggles["enabled"].Checked = s.Enabled;
            var startup = TrayApp.StartupStatus;
            toggles["launchAtLogin"].Checked = startup is StartupState.On or StartupState.NeedsApproval;
            toggles["miniPlayer"].Checked = s.MiniPlayer;
            toggles["whiteCoverAccents"].Checked = s.WhiteCoverAccents;
            toggles["movingLights"].Checked = s.MovingLights;
            toggles["equalizer"].Checked = s.Equalizer;
            toggles["hdr"].Checked = s.Hdr;
            toggles["hideFromCapture"].Checked = s.HideFromCapture;
            toggles["autoCheckUpdates"].Checked = s.AutoCheckUpdates;
            toggles["reduceFlashing"].Checked = s.ReduceFlashing;

            Select(pickers["musicSource"], s.MusicSource);
            Select(pickers["colorSource"], s.ColorSource);
            Select(pickers["quality"], s.Quality);
            Select(pickers["frameRateLimit"], s.FrameRateLimit);
            Select(pickers["resolution"], s.Resolution);
            Select(pickers["displays"], s.Displays);

            SetSlider("intensity", UiText.Round(s.Intensity * 100));
            SetSlider("thickness", UiText.Round(s.Thickness));
            SetSlider("sensitivity", UiText.Round(s.Sensitivity * 100));
            SetSlider("syncOffset", UiText.Round(s.SyncOffset));

            foreach (var (m, r) in modeRadios) if (r.Checked != (s.Mode == m)) r.Checked = s.Mode == m;
            foreach (var (st, r) in styleRadios) if (r.Checked != (s.ColorStyle == st)) r.Checked = s.ColorStyle == st;

            earlierButton.Enabled = s.SyncOffset > -100;
            laterButton.Enabled = s.SyncOffset < 300;
            resetButton.Enabled = s.SyncOffset != 0;

            UpdateColorButton("customA", "Gradient start", Settings.CustomAColor);
            UpdateColorButton("customB", "Gradient end", Settings.CustomBColor);
            RebuildSwatches();
            pickers["colorSource"].Invalidate();

            ApplyModel();
        }
        finally { loading = false; }
    }

    /// The status lines only (every second while the window is open).
    void RefreshStatus()
    {
        if (IsDisposed || !Visible) return;
        var updated = SettingsModel.Build(Settings.Current, Context());
        static string RowText(List<SettingsSection> m, string id) => m.SelectMany(x => x.Rows).FirstOrDefault(r => r.Id == id)?.Text ?? "";
        bool sameRows = updated.SelectMany(x => x.Rows).Select(r => r.Id).SequenceEqual(model.SelectMany(x => x.Rows).Select(r => r.Id));
        if (!sameRows || RowText(updated, "latencyNote") != RowText(model, "latencyNote"))
        {
            RefreshAll();
            return;
        }
        model = updated;
        beatStatusLabel.Text = RowText(model, "beatStatus");
    }

    void ApplyModel()
    {
        var rows = model.SelectMany(sec => sec.Rows).ToDictionary(r => r.Id);
        content.SuspendLayout();
        foreach (var (id, view) in views)
        {
            bool shown = rows.TryGetValue(id, out var row);
            foreach (var c in view.Controls) if (c.Visible != shown) c.Visible = shown;
            if (shown) view.Apply(row!);
        }
        Relayout();
        content.ResumeLayout();
    }

    int Measure(string text, int width)
    {
        var size = TextRenderer.MeasureText(text, captionFont, new Size(Math.Max(S(width), 1), int.MaxValue),
                                            TextFormatFlags.WordBreak | TextFormatFlags.TextBoxControl);
        return (int)Math.Ceiling(size.Height / scale);
    }

    void Relayout()
    {
        int contentW = Math.Max(scrollHost.Width - SystemInformation.GetVerticalScrollBarWidthForDpi(DeviceDpi), S(300));
        layout = SettingsLayout.Compute(model, (int)(contentW / scale), Measure, Enum.GetValues<AnimationMode>().Length);
        content.Cards = layout;
        content.Size = new Size(contentW, S(layout.Height));
        foreach (var h in headers.Values) h.Visible = false;
        foreach (var p in layout.Headers)
            if (headers.TryGetValue(p.Id, out var label)) { label.Bounds = Px(p); label.Visible = true; }
        foreach (var f in footers.Values) f.Visible = false;
        foreach (var p in layout.Footers)
        {
            if (!footers.TryGetValue(p.Id, out var label)) continue;
            label.Text = model.First(sec => sec.Title == p.Id).Footer;
            label.Bounds = Px(p);
            label.Visible = true;
        }
        foreach (var p in layout.Rows)
            if (views.TryGetValue(p.Id, out var view)) view.Place(Px(p));
        content.Invalidate();
    }

    static void Select(ComboBox combo, object value)
    {
        for (int i = 0; i < combo.Items.Count; i++)
        {
            if (combo.Items[i] is Choice c && Equals(c.Value, value))
            {
                if (combo.SelectedIndex != i) combo.SelectedIndex = i;
                return;
            }
        }
    }

    void SetSlider(string id, int tick)
    {
        var bar = sliders[id].Slider;
        tick = Math.Clamp(tick, bar.Minimum, bar.Maximum);
        if (bar.Value != tick) bar.Value = tick;
    }

    void UpdateColorButton(string id, string label, Vector3 color)
    {
        var b = colorButtons[id];
        string hex = ColorMath.ToHex(color);
        b.Text = hex;
        b.AccessibleName = $"{label}, {hex}";
        var old = b.Image;
        int w = S(28), h = S(14);
        var chip = new Bitmap(w, h);
        using (var g = Graphics.FromImage(chip))
        {
            g.SmoothingMode = SmoothingMode.AntiAlias;
            using var path = Ui.Rounded(new RectangleF(0.5f, 0.5f, w - 1, h - 1), h / 2f);
            using var fill = new SolidBrush(Ui.FromVector(color));
            using var pen = new Pen(Color.FromArgb(60, 255, 255, 255));
            g.FillPath(fill, path);
            g.DrawPath(pen, path);
        }
        b.Image = chip;
        old?.Dispose();
    }

    void RebuildSwatches()
    {
        foreach (var b in swatches.Values) b?.Dispose();
        swatches.Clear();
        var s = Settings.Current;
        foreach (var c in Enum.GetValues<ColorSource>())
        {
            var colors = c switch
            {
                ColorSource.Album => player.DisplayPalette(s.ColorStyle) is { Count: > 0 } d ? d.Select(r => r.Lab.Srgb).ToArray() : LightEngine.FallbackPalette,
                ColorSource.Custom => new[] { Settings.CustomAColor, Settings.CustomBColor },
                _ => c.Preset() ?? Array.Empty<Vector3>(),
            };
            swatches[c] = Ui.Swatch(colors, scale);
        }
    }

    void DrawSwatchItem(object? sender, DrawItemEventArgs e)
    {
        if (sender is not ComboBox combo || e.Index < 0 || combo.Items[e.Index] is not Choice choice) return;
        bool selected = (e.State & DrawItemState.Selected) != 0 && (e.State & DrawItemState.ComboBoxEdit) == 0;
        using (var back = new SolidBrush(selected ? Ui.Accent : Ui.Control)) e.Graphics.FillRectangle(back, e.Bounds);
        int x = e.Bounds.Left + S(6);
        if (choice.Value is ColorSource source && swatches.TryGetValue(source, out var swatch) && swatch != null)
        {
            e.Graphics.DrawImage(swatch, x, e.Bounds.Top + (e.Bounds.Height - swatch.Height) / 2);
            x += swatch.Width + S(8);
        }
        TextRenderer.DrawText(e.Graphics, choice.Label, combo.Font, new Rectangle(x, e.Bounds.Top, e.Bounds.Right - x, e.Bounds.Height),
                              Ui.Text, TextFormatFlags.VerticalCenter | TextFormatFlags.Left | TextFormatFlags.NoPrefix | TextFormatFlags.EndEllipsis);
    }

    // MARK: Actions

    void SetLaunchAtLogin(bool on)
    {
        try { TrayApp.SetStartWithWindows(on); }
        catch (Exception e)
        {
            Log.Write("Launch at login: " + e.Message);
            int choice = Alerts.Ask(this, on ? "BeatBorder couldn't be added to your login items" : "BeatBorder couldn't be removed from your login items",
                                    e.Message, "OK", "Open Startup Apps Settings");
            if (choice == 1) Ui.Open("ms-settings:startupapps");
        }
        RefreshAll();
    }

    void ExportTheme()
    {
        using var dialog = new SaveFileDialog
        {
            Title = "Export BeatBorder Theme",
            Filter = "BeatBorder Theme (*.beatborder.json)|*.beatborder.json|JSON (*.json)|*.json",
            FileName = ThemeIO.FileName("My BeatBorder"),
            AddExtension = true,
            OverwritePrompt = true,
        };
        if (dialog.ShowDialog(this) != DialogResult.OK) return;
        try { ThemeIO.ExportFile(dialog.FileName, Settings.Current, "My BeatBorder"); }
        catch (Exception e) { Alerts.Show(this, "Couldn't export the theme", e.Message); }
    }

    void ImportTheme()
    {
        using var dialog = new OpenFileDialog
        {
            Title = "Import BeatBorder Theme",
            Filter = "BeatBorder Theme (*.beatborder.json)|*.beatborder.json|JSON (*.json)|*.json",
            Multiselect = false,
            CheckFileExists = true,
        };
        if (dialog.ShowDialog(this) != DialogResult.OK) return;
        var result = ThemeIO.ImportFile(dialog.FileName);
        if (!result.Ok) Alerts.Show(this, result.Title, result.Message);
    }
}
