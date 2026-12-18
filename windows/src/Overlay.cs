using System;
using System.Collections.Generic;
using System.Runtime.InteropServices;
using System.Threading;

namespace BeatBorder;

/// Shows the rim light. Each display gets four click-through, always-on-top layered windows, one
/// per edge strip of its `RimRaster`, so only those pixels are drawn and composited. Everything runs
/// on one dedicated render thread that owns the windows and paces itself to the compositor.
sealed class OverlayRenderer : IDisposable
{
    readonly LightEngine engine;
    readonly Thread thread;
    readonly AutoResetEvent wake = new(false);
    volatile bool stopping;
    volatile bool layoutRequested = true;
    readonly List<MonitorRim> monitors = new();
    IntPtr screenDC;
    static Native.WndProc? wndProc;   // kept alive for the window class
    const string ClassName = "BeatBorderRimStrip";
    bool shown;
    bool captureHidden;
    double lastTopmost;
    RenderResolution? laidOutResolution;
    Quality? laidOutQuality;
    volatile bool locked;
    Native.DWM_TIMING_INFO timing;

    public OverlayRenderer(LightEngine engine)
    {
        this.engine = engine;
        thread = new Thread(Run) { IsBackground = true, Name = "BeatBorder render", Priority = ThreadPriority.AboveNormal };
    }

    public void Start() => thread.Start();

    /// Draw a frame soon (settings, palette or sound changed).
    public void Wake() => wake.Set();

    public void RequestLayout() { layoutRequested = true; wake.Set(); }

    /// The session is locked: nothing to see, so stop drawing until it's unlocked (the Mac pauses
    /// its display links on com.apple.screenIsLocked).
    public void SetLocked(bool value) { locked = value; wake.Set(); }

    /// When a frame drawn now reaches the glass: the next vblank, when DWM composes it, plus one
    /// refresh to scan it out (the Mac animates for the display link's target plus one refresh until
    /// it has measured the present delay). Falls back to a 60 Hz guess.
    double DisplayTime(double now)
    {
        try
        {
            timing.cbSize = (uint)Marshal.SizeOf<Native.DWM_TIMING_INFO>();
            if (Native.DwmGetCompositionTimingInfo(IntPtr.Zero, ref timing) == 0 && timing.qpcRefreshPeriod > 0)
            {
                double freq = System.Diagnostics.Stopwatch.Frequency;
                double period = timing.qpcRefreshPeriod / freq;
                double vblank = timing.qpcVBlank / freq;
                if (period >= 1.0 / 1000 && period <= 0.1 && Math.Abs(now - vblank) < 1)
                {
                    double next = vblank + Math.Ceiling((now - vblank) / period) * period;
                    if (next <= now) next += period;
                    return next + period;
                }
            }
        }
        catch { }
        return now + 1.5 / 60;
    }

    public void Dispose()
    {
        stopping = true;
        wake.Set();
        thread.Join(2000);
    }

    void Run()
    {
        try
        {
            RegisterClass();
            screenDC = Native.GetDC(IntPtr.Zero);
            Loop();
        }
        catch (Exception e)
        {
            Log.Write("Render thread stopped: " + e);
        }
        finally
        {
            foreach (var m in monitors) m.Dispose();
            monitors.Clear();
            if (screenDC != IntPtr.Zero) Native.ReleaseDC(IntPtr.Zero, screenDC);
        }
    }

    void Loop()
    {
        while (!stopping)
        {
            double frameStart = Clock.Now;
            Pump();
            var s = Settings.Current;
            if (layoutRequested)
            {
                layoutRequested = false;
                Layout(s);
            }
            if (locked)
            {
                wake.WaitOne(250);
                continue;
            }

            var f = engine.Frame(DisplayTime(frameStart));
            bool visible = engine.Master > 0 || s.Enabled;

            if (s.HideFromCapture != captureHidden)
            {
                captureHidden = s.HideFromCapture;
                foreach (var m in monitors) m.SetCaptureHidden(captureHidden);
            }

            // Width, mode, resolution or quality changed: new strips in the same windows (the Mac
            // resizes its layers; recreating the windows would flicker on every slider step).
            if (s.Resolution != laidOutResolution || s.Quality != laidOutQuality
                || monitors.Exists(m => MathF.Abs(m.Raster.LaidOutThickness - f.Thickness) > 0.01f || m.Raster.Mode != s.Mode))
                Relayout(s);

            if (visible)
            {
                foreach (var m in monitors) m.Draw(f, screenDC);
                if (!shown) { foreach (var m in monitors) m.Show(true); shown = true; }
                if (frameStart - lastTopmost > 1)
                {
                    // Other always-on-top windows (the taskbar) can rise above ours: stay on top.
                    lastTopmost = frameStart;
                    foreach (var m in monitors) m.KeepOnTop();
                }
            }
            else if (shown)
            {
                foreach (var m in monitors) m.Show(false);
                shown = false;
            }

            float rate = engine.WantedFrameRate;
            if (!visible || rate <= 0)
            {
                wake.WaitOne(250);
                continue;
            }
            if (rate >= 55)
            {
                // Pace to the compositor: DwmFlush returns after the next desktop composition.
                // Infinite (1000) draws every refresh; a fixed cap skips extra refreshes until
                // roughly half a target frame has passed, so 60 on 120 Hz stays 60.
                if (Native.DwmFlush() < 0) Thread.Sleep(8);
                if (rate < 900)
                {
                    double target = 1.0 / rate;
                    int extra = 0;
                    while (!stopping && extra < 3 && Clock.Now - frameStart < target * 0.55 && Native.DwmFlush() >= 0) extra++;
                }
            }
            else
            {
                double wait = 1.0 / rate - (Clock.Now - frameStart);
                if (wait > 0.001) wake.WaitOne(TimeSpan.FromSeconds(wait));
            }
        }
    }

    static void Pump()
    {
        while (Native.PeekMessage(out var msg, IntPtr.Zero, 0, 0, Native.PM_REMOVE))
        {
            Native.TranslateMessage(ref msg);
            Native.DispatchMessage(ref msg);
        }
    }

    void RegisterClass()
    {
        wndProc = (h, msg, w, l) =>
        {
            if (msg == Native.WM_DISPLAYCHANGE || msg == Native.WM_DPICHANGED) layoutRequested = true;
            return Native.DefWindowProc(h, msg, w, l);
        };
        var wc = new Native.WNDCLASSEX
        {
            cbSize = (uint)Marshal.SizeOf<Native.WNDCLASSEX>(),
            lpfnWndProc = Marshal.GetFunctionPointerForDelegate(wndProc),
            hInstance = Native.GetModuleHandle(null),
            lpszClassName = ClassName,
        };
        Native.RegisterClassEx(ref wc);
    }

    void Layout(SettingsData s)
    {
        foreach (var m in monitors) m.Dispose();
        monitors.Clear();
        shown = false;
        laidOutResolution = s.Resolution;
        laidOutQuality = s.Quality;
        var found = new List<(Native.RECT rect, bool primary, float scale)>();
        Native.EnumDisplayMonitors(IntPtr.Zero, IntPtr.Zero, (hMon, _, _, _) =>
        {
            var mi = new Native.MONITORINFO { cbSize = (uint)Marshal.SizeOf<Native.MONITORINFO>() };
            if (Native.GetMonitorInfo(hMon, ref mi))
            {
                float scale = 1;
                if (Native.GetDpiForMonitor(hMon, 0, out uint dx, out _) == 0 && dx > 0) scale = dx / 96f;
                found.Add((mi.rcMonitor, (mi.dwFlags & 1) != 0, scale));
            }
            return true;
        }, IntPtr.Zero);
        foreach (var (rect, primary, scale) in found)
        {
            if (s.Displays == DisplayScope.Main && !primary) continue;
            try
            {
                int physW = Math.Max(4, rect.Right - rect.Left), physH = Math.Max(4, rect.Bottom - rect.Top);
                var m = new MonitorRim(rect.Left, rect.Top, MakeRaster(s, physW, physH, scale), physW, physH, scale);
                m.SetCaptureHidden(captureHidden);
                monitors.Add(m);
            }
            catch (Exception e) { Log.Write("Couldn't set up a display: " + e.Message); }
        }
        Log.Write($"Laid out {monitors.Count} display(s)");
    }

    static RimRaster MakeRaster(SettingsData s, int physW, int physH, float scale)
    {
        float logicalW = physW / scale, logicalH = physH / scale;
        float renderScale = s.Resolution.RenderScale(logicalW, logicalH, scale, s.Quality);
        int renderW = Math.Max(4, (int)MathF.Round(logicalW * renderScale));
        int renderH = Math.Max(4, (int)MathF.Round(logicalH * renderScale));
        return new RimRaster(renderW, renderH, renderScale, (float)s.Thickness, s.Mode);
    }

    /// New rasters for the same displays, keeping their windows.
    void Relayout(SettingsData s)
    {
        laidOutResolution = s.Resolution;
        laidOutQuality = s.Quality;
        foreach (var m in monitors)
        {
            try { m.Replace(MakeRaster(s, m.PhysicalWidth, m.PhysicalHeight, m.Scale)); }
            catch (Exception e)
            {
                Log.Write("Couldn't resize a display's strips: " + e.Message);
                layoutRequested = true;
            }
        }
    }

    /// One display: a layered window and bitmap per strip of its raster.
    sealed class MonitorRim : IDisposable
    {
        public RimRaster Raster { get; private set; }
        public readonly int PhysicalWidth, PhysicalHeight;
        public readonly float Scale;
        readonly int left, top;
        readonly int[] winLeft = new int[4], winTop = new int[4], winW = new int[4], winH = new int[4];
        readonly IntPtr[] hwnd = new IntPtr[4], memDC = new IntPtr[4], dib = new IntPtr[4], oldBitmap = new IntPtr[4], bits = new IntPtr[4], scratch = new IntPtr[4];

        public MonitorRim(int left, int top, RimRaster raster, int physW, int physH, float scale)
        {
            this.left = left; this.top = top; Raster = raster;
            PhysicalWidth = physW; PhysicalHeight = physH; Scale = scale;
            Place();
            for (int s = 0; s < 4; s++)
            {
                hwnd[s] = Native.CreateWindowEx(
                    Native.WS_EX_LAYERED | Native.WS_EX_TRANSPARENT | Native.WS_EX_TOPMOST | Native.WS_EX_TOOLWINDOW | Native.WS_EX_NOACTIVATE,
                    ClassName, "BeatBorder", Native.WS_POPUP, winLeft[s], winTop[s], winW[s], winH[s],
                    IntPtr.Zero, IntPtr.Zero, Native.GetModuleHandle(null), IntPtr.Zero);
                if (hwnd[s] == IntPtr.Zero) throw new InvalidOperationException("CreateWindowEx failed: " + Marshal.GetLastWin32Error());
            }
            Allocate();
        }

        /// Swaps in a raster for a new width, mode or resolution. The windows stay; the next
        /// UpdateLayeredWindow moves and resizes them to the new strips.
        public void Replace(RimRaster raster)
        {
            FreeBuffers();
            Raster = raster;
            Place();
            Allocate();
        }

        void Place()
        {
            var raster = Raster;
            float fx = PhysicalWidth / (float)raster.W, fy = PhysicalHeight / (float)raster.H;
            for (int s = 0; s < 4; s++)
            {
                var (x, y, w, h) = raster.Strips[s];
                winLeft[s] = left + (int)MathF.Round(x * fx);
                winTop[s] = top + (int)MathF.Round(y * fy);
                int right = left + (int)MathF.Round((x + w) * fx);
                int bottom = top + (int)MathF.Round((y + h) * fy);
                winW[s] = Math.Max(1, right - winLeft[s]);
                winH[s] = Math.Max(1, bottom - winTop[s]);
            }
        }

        void Allocate()
        {
            for (int s = 0; s < 4; s++)
            {
                var (_, _, w, h) = Raster.Strips[s];
                // The layered window always covers the display's physical strip; when the chosen
                // Resolution renders at another size, the raster draws into a scratch bitmap and
                // ScaleInto resamples it into this physical DIB before UpdateLayeredWindow.
                var bmi = new Native.BITMAPINFOHEADER
                {
                    biSize = (uint)Marshal.SizeOf<Native.BITMAPINFOHEADER>(),
                    biWidth = winW[s], biHeight = -winH[s], biPlanes = 1, biBitCount = 32,
                };
                memDC[s] = Native.CreateCompatibleDC(IntPtr.Zero);
                dib[s] = Native.CreateDIBSection(memDC[s], ref bmi, 0, out bits[s], IntPtr.Zero, 0);
                if (dib[s] == IntPtr.Zero) throw new InvalidOperationException("CreateDIBSection failed");
                oldBitmap[s] = Native.SelectObject(memDC[s], dib[s]);
                if (w != winW[s] || h != winH[s]) scratch[s] = Marshal.AllocHGlobal(checked(w * h * 4));
            }
        }

        public void Draw(LightFrame f, IntPtr screenDC)
        {
            Raster.Prepare(f);
            for (int s = 0; s < 4; s++)
            {
                var (_, _, w, h) = Raster.Strips[s];
                if (scratch[s] != IntPtr.Zero)
                {
                    Raster.Render(s, scratch[s]);
                    RimRaster.ScaleInto(scratch[s], w, h, bits[s], winW[s], winH[s]);
                }
                else Raster.Render(s, bits[s]);
            }
            for (int s = 0; s < 4; s++)
            {
                var dst = new Native.POINT { X = winLeft[s], Y = winTop[s] };
                var size = new Native.SIZE { cx = winW[s], cy = winH[s] };
                var src = new Native.POINT();
                var blend = new Native.BLENDFUNCTION { BlendOp = 0, SourceConstantAlpha = 255, AlphaFormat = 1 };
                Native.UpdateLayeredWindow(hwnd[s], screenDC, ref dst, ref size, memDC[s], ref src, 0, ref blend, Native.ULW_ALPHA);
            }
        }

        public void Show(bool on)
        {
            foreach (var h in hwnd) Native.ShowWindow(h, on ? Native.SW_SHOWNOACTIVATE : Native.SW_HIDE);
        }

        public void KeepOnTop()
        {
            foreach (var h in hwnd)
                Native.SetWindowPos(h, Native.HWND_TOPMOST, 0, 0, 0, 0, Native.SWP_NOMOVE | Native.SWP_NOSIZE | Native.SWP_NOACTIVATE);
        }

        public void SetCaptureHidden(bool hidden)
        {
            foreach (var h in hwnd) Native.SetWindowDisplayAffinity(h, hidden ? Native.WDA_EXCLUDEFROMCAPTURE : Native.WDA_NONE);
        }

        void FreeBuffers()
        {
            for (int s = 0; s < 4; s++)
            {
                if (memDC[s] != IntPtr.Zero)
                {
                    Native.SelectObject(memDC[s], oldBitmap[s]);
                    if (dib[s] != IntPtr.Zero) Native.DeleteObject(dib[s]);
                    Native.DeleteDC(memDC[s]);
                }
                if (scratch[s] != IntPtr.Zero) Marshal.FreeHGlobal(scratch[s]);
                memDC[s] = dib[s] = oldBitmap[s] = bits[s] = scratch[s] = IntPtr.Zero;
            }
        }

        public void Dispose()
        {
            for (int s = 0; s < 4; s++)
                if (hwnd[s] != IntPtr.Zero) Native.DestroyWindow(hwnd[s]);
            FreeBuffers();
        }
    }
}
