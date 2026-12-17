using System;
using System.Drawing;
using System.Numerics;
using System.Threading.Tasks;
using System.Windows.Forms;

namespace BeatBorder;

/// Full Settings window matching the macOS/Linux options: animation modes, colors, glow, beat
/// timing, quality, frame rate, resolution, displays, startup, updates and theme import/export.
sealed class SettingsForm : Form
{
    sealed class Option
    {
        public readonly string Label;
        public readonly object Value;
        public Option(string label, object value) { Label = label; Value = value; }
        public override string ToString() => Label;
    }

    readonly Func<IWin32Window, Task>? checkUpdates;
    readonly ComboBox modeCombo = new(), styleCombo = new(), sourceCombo = new(), musicCombo = new();
    readonly ComboBox displaysCombo = new(), qualityCombo = new(), fpsCombo = new(), resolutionCombo = new();
    readonly Button customAButton = new(), customBButton = new(), checkButton = new();
    readonly Button exportButton = new(), importButton = new(), closeButton = new();
    readonly TrackBar intensityBar = new(), thicknessBar = new(), sensitivityBar = new();
    readonly Label intensityValue = new(), thicknessValue = new(), sensitivityValue = new();
    readonly CheckBox movingCheck = new(), equalizerCheck = new(), reduceCheck = new();
    readonly CheckBox hideCheck = new(), autoUpdateCheck = new(), startupCheck = new();
    readonly TableLayoutPanel grid = new();
    int row;
    bool loading;

    public SettingsForm(Func<IWin32Window, Task>? checkUpdates = null)
    {
        this.checkUpdates = checkUpdates;
        Text = "BeatBorder Settings";
        StartPosition = FormStartPosition.CenterScreen;
        ClientSize = new Size(600, 760);
        MinimumSize = new Size(620, 520);
        BackColor = Color.FromArgb(22, 22, 28);
        ForeColor = Color.White;
        Font = new Font("Segoe UI", 9.5f);
        ShowInTaskbar = true;

        var root = new TableLayoutPanel { Dock = DockStyle.Fill, ColumnCount = 1, RowCount = 2, Padding = new Padding(14, 12, 14, 12) };
        root.RowStyles.Add(new RowStyle(SizeType.Percent, 100f));
        root.RowStyles.Add(new RowStyle(SizeType.AutoSize));
        var scroll = new Panel { Dock = DockStyle.Fill, AutoScroll = true, BackColor = BackColor };
        grid.Dock = DockStyle.Top;
        grid.AutoSize = true;
        grid.AutoSizeMode = AutoSizeMode.GrowAndShrink;
        grid.ColumnCount = 2;
        grid.ColumnStyles.Add(new ColumnStyle(SizeType.Absolute, 190f));
        grid.ColumnStyles.Add(new ColumnStyle(SizeType.Percent, 100f));
        grid.Padding = new Padding(4);
        scroll.Controls.Add(grid);
        scroll.Resize += (_, _) => grid.Width = Math.Max(460, scroll.ClientSize.Width - 24);

        BuildControls();
        var footer = new FlowLayoutPanel
        {
            Dock = DockStyle.Fill,
            FlowDirection = FlowDirection.RightToLeft,
            AutoSize = true,
            WrapContents = false,
            Padding = new Padding(0, 10, 0, 0),
        };
        StyleButton(closeButton, "Close");
        StyleButton(checkButton, "Check for Updates");
        StyleButton(importButton, "Import Theme…");
        StyleButton(exportButton, "Export Theme…");
        closeButton.Click += (_, _) => Close();
        checkButton.Click += CheckButton_Click;
        exportButton.Click += (_, _) => ExportTheme();
        importButton.Click += (_, _) => ImportTheme();
        footer.Controls.Add(closeButton);
        footer.Controls.Add(checkButton);
        footer.Controls.Add(importButton);
        footer.Controls.Add(exportButton);
        root.Controls.Add(scroll, 0, 0);
        root.Controls.Add(footer, 0, 1);
        Controls.Add(root);

        Load += (_, _) => LoadFromSettings();
        Shown += (_, _) => grid.Width = Math.Max(460, scroll.ClientSize.Width - 24);
    }

    static void StyleButton(Button b, string text)
    {
        b.Text = text;
        b.AutoSize = true;
        b.MinimumSize = new Size(96, 32);
        b.FlatStyle = FlatStyle.Flat;
        b.BackColor = Color.FromArgb(46, 46, 60);
        b.ForeColor = Color.White;
        b.FlatAppearance.BorderSize = 0;
        b.Cursor = Cursors.Hand;
        b.Margin = new Padding(6, 0, 0, 0);
    }

    static void StyleCombo(ComboBox c)
    {
        c.DropDownStyle = ComboBoxStyle.DropDownList;
        c.FlatStyle = FlatStyle.Flat;
        c.BackColor = Color.FromArgb(40, 40, 52);
        c.ForeColor = Color.White;
        c.Dock = DockStyle.Fill;
        c.Margin = new Padding(0, 3, 0, 3);
    }

    static void StyleCheck(CheckBox c, string text)
    {
        c.Text = text;
        c.AutoSize = true;
        c.ForeColor = Color.FromArgb(225, 225, 235);
        c.Margin = new Padding(0, 5, 0, 5);
    }

    void AddRow(string label, Control control)
    {
        var l = new Label { Text = label, AutoSize = true, ForeColor = Color.FromArgb(195, 195, 210), Anchor = AnchorStyles.Left, Margin = new Padding(0, 5, 8, 5) };
        grid.Controls.Add(l, 0, row);
        grid.Controls.Add(control, 1, row);
        row++;
    }

    void AddCheck(CheckBox check)
    {
        grid.Controls.Add(check, 0, row);
        grid.SetColumnSpan(check, 2);
        row++;
    }

    void AddSection(string title)
    {
        var l = new Label
        {
            Text = title,
            AutoSize = true,
            Font = new Font("Segoe UI", 10.5f, FontStyle.Bold),
            ForeColor = Color.FromArgb(148, 132, 255),
            Margin = new Padding(0, row == 0 ? 2 : 14, 0, 4),
        };
        grid.Controls.Add(l, 0, row);
        grid.SetColumnSpan(l, 2);
        row++;
    }

    Panel SliderRow(TrackBar bar, int min, int max, Label valueLabel, Action<int> onValue, string suffix = "")
    {
        bar.Minimum = min;
        bar.Maximum = max;
        bar.TickStyle = TickStyle.None;
        bar.Dock = DockStyle.Fill;
        bar.BackColor = BackColor;
        bar.Margin = new Padding(0, 2, 6, 2);
        valueLabel.AutoSize = false;
        valueLabel.Width = 66;
        valueLabel.TextAlign = ContentAlignment.MiddleRight;
        valueLabel.ForeColor = Color.FromArgb(205, 205, 220);
        valueLabel.Dock = DockStyle.Right;
        bar.Scroll += (_, _) =>
        {
            valueLabel.Text = bar.Value + suffix;
            if (!loading) onValue(bar.Value);
        };
        var panel = new Panel { Dock = DockStyle.Fill, Height = 30, Margin = new Padding(0, 3, 0, 3) };
        panel.Controls.Add(bar);
        panel.Controls.Add(valueLabel);
        return panel;
    }

    void BuildControls()
    {
        AddSection("Animation");
        foreach (var c in new[] { modeCombo, styleCombo, sourceCombo, musicCombo, displaysCombo, qualityCombo, fpsCombo, resolutionCombo }) StyleCombo(c);
        foreach (var m in Enum.GetValues<AnimationMode>()) modeCombo.Items.Add(new Option(m.Title(), m));
        foreach (var s in Enum.GetValues<ColorStyle>()) styleCombo.Items.Add(new Option(s.Title(), s));
        foreach (var s in Enum.GetValues<ColorSource>()) sourceCombo.Items.Add(new Option(s.Title(), s));
        foreach (var s in Enum.GetValues<MusicSource>()) musicCombo.Items.Add(new Option(s.Title(), s));
        displaysCombo.Items.Add(new Option("All Displays", DisplayScope.All));
        displaysCombo.Items.Add(new Option("Main Display Only", DisplayScope.Main));
        foreach (var q in Enum.GetValues<Quality>()) qualityCombo.Items.Add(new Option(q.Title(), q));
        foreach (var f in Enum.GetValues<FrameRateLimit>()) fpsCombo.Items.Add(new Option(f.Title(), f));
        foreach (var r in Enum.GetValues<RenderResolution>()) resolutionCombo.Items.Add(new Option(r.Title(), r));

        AddRow("Animation Mode", modeCombo);
        AddRow("Color Style", styleCombo);
        AddRow("Color Source", sourceCombo);

        StyleButton(customAButton, "Start  #FF3CAC");
        StyleButton(customBButton, "End  #2B86C5");
        customAButton.AutoSize = true;
        customBButton.AutoSize = true;
        customAButton.Click += (_, _) => PickColor(0);
        customBButton.Click += (_, _) => PickColor(1);
        var colorRow = new FlowLayoutPanel { Dock = DockStyle.Fill, AutoSize = true, WrapContents = true, Margin = new Padding(0) };
        customAButton.Margin = new Padding(0, 0, 8, 0);
        colorRow.Controls.Add(customAButton);
        colorRow.Controls.Add(customBButton);
        AddRow("Custom Gradient", colorRow);

        AddRow("Music Source", musicCombo);
        AddRow("Displays", displaysCombo);

        AddSection("Glow");
        intensityBar.Minimum = 20; intensityBar.Maximum = 150;
        thicknessBar.Minimum = 20; thicknessBar.Maximum = 500;
        sensitivityBar.Minimum = 0; sensitivityBar.Maximum = 100;
        AddRow("Brightness", SliderRow(intensityBar, 20, 150, intensityValue, v => Settings.Update(s => s.Intensity = v / 100.0)));
        AddRow("Width", SliderRow(thicknessBar, 20, 500, thicknessValue, v => Settings.Update(s => s.Thickness = v), " pt"));
        AddRow("Beat Punch", SliderRow(sensitivityBar, 0, 100, sensitivityValue, v => Settings.Update(s => s.Sensitivity = v / 100.0)));

        StyleCheck(movingCheck, "Moving Lights");
        StyleCheck(equalizerCheck, "Equalizer Edges");
        StyleCheck(reduceCheck, "Reduce Flashing");
        StyleCheck(hideCheck, "Hide from Screenshots");
        AddCheck(movingCheck);
        AddCheck(equalizerCheck);
        AddCheck(reduceCheck);
        AddCheck(hideCheck);

        AddSection("Performance");
        AddRow("Quality", qualityCombo);
        AddRow("Frame Rate", fpsCombo);
        AddRow("Resolution", resolutionCombo);

        AddSection("System & Updates");
        StyleCheck(autoUpdateCheck, "Check GitHub for updates automatically");
        StyleCheck(startupCheck, "Start with Windows");
        AddCheck(autoUpdateCheck);
        AddCheck(startupCheck);

        modeCombo.SelectedIndexChanged += (_, _) => { if (!loading && CurrentChoice<AnimationMode>(modeCombo) is { } v) { Settings.Update(s => s.Mode = v); UpdateModeOptions(); } };
        styleCombo.SelectedIndexChanged += (_, _) => { if (!loading && CurrentChoice<ColorStyle>(styleCombo) is { } v) Settings.Update(s => s.ColorStyle = v); };
        sourceCombo.SelectedIndexChanged += (_, _) => { if (!loading && CurrentChoice<ColorSource>(sourceCombo) is { } v) Settings.Update(s => s.ColorSource = v); };
        musicCombo.SelectedIndexChanged += (_, _) => { if (!loading && CurrentChoice<MusicSource>(musicCombo) is { } v) Settings.Update(s => s.MusicSource = v); };
        displaysCombo.SelectedIndexChanged += (_, _) => { if (!loading && CurrentChoice<DisplayScope>(displaysCombo) is { } v) Settings.Update(s => s.Displays = v); };
        qualityCombo.SelectedIndexChanged += (_, _) => { if (!loading && CurrentChoice<Quality>(qualityCombo) is { } v) Settings.Update(s => s.Quality = v); };
        fpsCombo.SelectedIndexChanged += (_, _) => { if (!loading && CurrentChoice<FrameRateLimit>(fpsCombo) is { } v) Settings.Update(s => s.FrameRateLimit = v); };
        resolutionCombo.SelectedIndexChanged += (_, _) => { if (!loading && CurrentChoice<RenderResolution>(resolutionCombo) is { } v) Settings.Update(s => s.Resolution = v); };
        movingCheck.CheckedChanged += (_, _) => { if (!loading) Settings.Update(s => s.MovingLights = movingCheck.Checked); };
        equalizerCheck.CheckedChanged += (_, _) => { if (!loading) Settings.Update(s => s.Equalizer = equalizerCheck.Checked); };
        reduceCheck.CheckedChanged += (_, _) => { if (!loading) Settings.Update(s => s.ReduceFlashing = reduceCheck.Checked); };
        hideCheck.CheckedChanged += (_, _) => { if (!loading) Settings.Update(s => s.HideFromCapture = hideCheck.Checked); };
        autoUpdateCheck.CheckedChanged += (_, _) => { if (!loading) Settings.Update(s => s.AutoCheckUpdates = autoUpdateCheck.Checked); };
        startupCheck.CheckedChanged += (_, _) =>
        {
            if (loading) return;
            try { TrayApp.SetStartWithWindows(startupCheck.Checked); }
            catch (Exception e)
            {
                Log.Write("Couldn't update Start with Windows: " + e.Message);
                MessageBox.Show(this, "Couldn't change the Windows startup setting.\n\n" + e.Message, "BeatBorder", MessageBoxButtons.OK, MessageBoxIcon.Warning);
            }
        };
    }

    static T? CurrentChoice<T>(ComboBox combo) where T : struct
    {
        if (combo.SelectedItem is Option o && o.Value is T v) return v;
        return null;
    }

    static void SelectOption(ComboBox combo, object value)
    {
        for (int i = 0; i < combo.Items.Count; i++)
        {
            if (combo.Items[i] is Option o && Equals(o.Value, value))
            {
                combo.SelectedIndex = i;
                return;
            }
        }
        combo.SelectedIndex = -1;
    }

    void LoadFromSettings()
    {
        loading = true;
        try
        {
            var s = Settings.Current;
            SelectOption(modeCombo, s.Mode);
            SelectOption(styleCombo, s.ColorStyle);
            SelectOption(sourceCombo, s.ColorSource);
            SelectOption(musicCombo, s.MusicSource);
            SelectOption(displaysCombo, s.Displays);
            SelectOption(qualityCombo, s.Quality);
            SelectOption(fpsCombo, s.FrameRateLimit);
            SelectOption(resolutionCombo, s.Resolution);

            intensityBar.Value = Math.Clamp((int)Math.Round(s.Intensity * 100), intensityBar.Minimum, intensityBar.Maximum);
            thicknessBar.Value = Math.Clamp((int)Math.Round(s.Thickness), thicknessBar.Minimum, thicknessBar.Maximum);
            sensitivityBar.Value = Math.Clamp((int)Math.Round(s.Sensitivity * 100), sensitivityBar.Minimum, sensitivityBar.Maximum);
            intensityValue.Text = s.Intensity.ToString("0.00");
            thicknessValue.Text = $"{s.Thickness:0} pt";
            sensitivityValue.Text = s.Sensitivity.ToString("0.00");

            movingCheck.Checked = s.MovingLights;
            equalizerCheck.Checked = s.Equalizer;
            reduceCheck.Checked = s.ReduceFlashing;
            hideCheck.Checked = s.HideFromCapture;
            autoUpdateCheck.Checked = s.AutoCheckUpdates;
            try { startupCheck.Checked = TrayApp.StartsWithWindows; } catch { startupCheck.Checked = false; }
            customAButton.Text = "Start  " + (ColorMath.ParseHex(s.CustomA) is { } a ? ColorMath.ToHex(a) : s.CustomA);
            customBButton.Text = "End  " + (ColorMath.ParseHex(s.CustomB) is { } b ? ColorMath.ToHex(b) : s.CustomB);
            UpdateModeOptions();
        }
        finally { loading = false; }
    }

    void UpdateModeOptions()
    {
        var mode = Settings.Current.Mode;
        bool neon = mode != AnimationMode.Lumn && mode != AnimationMode.Constellation;
        movingCheck.Enabled = neon;
        equalizerCheck.Enabled = neon;
    }

    void PickColor(int slot)
    {
        var s = Settings.Current;
        var current = slot == 0 ? Settings.CustomAColor : Settings.CustomBColor;
        using var dialog = new ColorDialog
        {
            FullOpen = true,
            Color = Color.FromArgb((int)(Math.Clamp(current.X, 0, 1) * 255), (int)(Math.Clamp(current.Y, 0, 1) * 255), (int)(Math.Clamp(current.Z, 0, 1) * 255)),
        };
        if (dialog.ShowDialog(this) != DialogResult.OK) return;
        var c = dialog.Color;
        string hex = ColorMath.ToHex(new Vector3(c.R / 255f, c.G / 255f, c.B / 255f));
        Settings.Update(x =>
        {
            x.ColorSource = ColorSource.Custom;
            if (slot == 0) x.CustomA = hex; else x.CustomB = hex;
        });
        LoadFromSettings();
    }

    void ExportTheme()
    {
        using var dialog = new SaveFileDialog
        {
            Title = "Export BeatBorder Theme",
            Filter = "BeatBorder Theme (*.beatborder.json)|*.beatborder.json|JSON (*.json)|*.json",
            FileName = "My BeatBorder.beatborder.json",
            AddExtension = true,
            OverwritePrompt = true,
        };
        if (dialog.ShowDialog(this) != DialogResult.OK) return;
        try
        {
            ThemeIO.ExportFile(dialog.FileName, Settings.Current, "My BeatBorder");
            MessageBox.Show(this, "Theme saved to:\n" + dialog.FileName, "BeatBorder Themes", MessageBoxButtons.OK, MessageBoxIcon.Information);
        }
        catch (Exception e)
        {
            MessageBox.Show(this, "Couldn't export the theme.\n\n" + e.Message, "BeatBorder Themes", MessageBoxButtons.OK, MessageBoxIcon.Warning);
        }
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
        MessageBox.Show(this, result.Message, "BeatBorder Themes", MessageBoxButtons.OK, result.Ok ? MessageBoxIcon.Information : MessageBoxIcon.Warning);
        if (result.Ok) LoadFromSettings();
    }

    async void CheckButton_Click(object? sender, EventArgs e)
    {
        if (checkUpdates == null) return;
        checkButton.Enabled = false;
        string old = checkButton.Text;
        checkButton.Text = "Checking…";
        try { await checkUpdates(this); }
        finally
        {
            if (!IsDisposed)
            {
                checkButton.Enabled = true;
                checkButton.Text = old;
            }
        }
    }
}
