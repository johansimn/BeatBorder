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

    public OverlayRenderer(LightEngine engine)
    {
        this.engine = engine;
        thread = new Thread(Run) { IsBackground = true, Name = "BeatBorder render", Priority = ThreadPriority.AboveNormal };
    }

    public void Start() => thread.Start();

    /// Draw a frame soon (settings, palette or sound changed).
    public void Wake() => wake.Set();

    public void RequestLayout() { layoutRequested = true; wake.Set(); }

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
            if (layoutRequested) { layoutRequested = false; Layout(s); }

            // Frames reach the glass about a refresh after now.
            var f = engine.Frame(frameStart + 1.0 / 60);
            bool visible = engine.Master > 0 || s.Enabled;

            if (s.HideFromCapture != captureHidden)
            {
                captureHidden = s.HideFromCapture;
                foreach (var m in monitors) m.SetCaptureHidden(captureHidden);
            }

            foreach (var m in monitors)
                if (MathF.Abs(m.Raster.LaidOutThickness - f.Thickness) > 0.01f || m.Raster.Mode != s.Mode) { Layout(s); break; }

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
                // Pace to the compositor: returns after the next desktop composition.
                if (Native.DwmFlush() < 0) Thread.Sleep(8);
                // Balanced on a high-refresh display: every other refresh.
                if (rate < 100 && Clock.Now - frameStart < 1.0 / 90) Native.DwmFlush();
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
                var raster = new RimRaster(rect.Right - rect.Left, rect.Bottom - rect.Top, scale, (float)s.Thickness, s.Mode);
                var m = new MonitorRim(rect.Left, rect.Top, raster);
                m.SetCaptureHidden(captureHidden);
                monitors.Add(m);
            }
            catch (Exception e) { Log.Write("Couldn't set up a display: " + e.Message); }
        }
        Log.Write($"Laid out {monitors.Count} display(s)");
    }

    /// One display: a layered window and bitmap per strip of its raster.
    sealed class MonitorRim : IDisposable
    {
        public readonly RimRaster Raster;
        readonly int left, top;
        readonly IntPtr[] hwnd = new IntPtr[4], memDC = new IntPtr[4], dib = new IntPtr[4], oldBitmap = new IntPtr[4], bits = new IntPtr[4];

        public MonitorRim(int left, int top, RimRaster raster)
        {
            this.left = left; this.top = top; Raster = raster;
            for (int s = 0; s < 4; s++)
            {
                var (x, y, w, h) = raster.Strips[s];
                hwnd[s] = Native.CreateWindowEx(
                    Native.WS_EX_LAYERED | Native.WS_EX_TRANSPARENT | Native.WS_EX_TOPMOST | Native.WS_EX_TOOLWINDOW | Native.WS_EX_NOACTIVATE,
                    ClassName, "BeatBorder", Native.WS_POPUP, left + x, top + y, w, h,
                    IntPtr.Zero, IntPtr.Zero, Native.GetModuleHandle(null), IntPtr.Zero);
                if (hwnd[s] == IntPtr.Zero) throw new InvalidOperationException("CreateWindowEx failed: " + Marshal.GetLastWin32Error());
                var bmi = new Native.BITMAPINFOHEADER
                {
                    biSize = (uint)Marshal.SizeOf<Native.BITMAPINFOHEADER>(),
                    biWidth = w, biHeight = -h, biPlanes = 1, biBitCount = 32,
                };
                memDC[s] = Native.CreateCompatibleDC(IntPtr.Zero);
                dib[s] = Native.CreateDIBSection(memDC[s], ref bmi, 0, out bits[s], IntPtr.Zero, 0);
                if (dib[s] == IntPtr.Zero) throw new InvalidOperationException("CreateDIBSection failed");
                oldBitmap[s] = Native.SelectObject(memDC[s], dib[s]);
            }
        }

        public void Draw(LightFrame f, IntPtr screenDC)
        {
            Raster.Prepare(f);
            for (int s = 0; s < 4; s++) Raster.Render(s, bits[s]);
            for (int s = 0; s < 4; s++)
            {
                var (x, y, w, h) = Raster.Strips[s];
                var dst = new Native.POINT { X = left + x, Y = top + y };
                var size = new Native.SIZE { cx = w, cy = h };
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

        public void Dispose()
        {
            for (int s = 0; s < 4; s++)
            {
                if (hwnd[s] != IntPtr.Zero) Native.DestroyWindow(hwnd[s]);
                if (memDC[s] != IntPtr.Zero)
                {
                    Native.SelectObject(memDC[s], oldBitmap[s]);
                    if (dib[s] != IntPtr.Zero) Native.DeleteObject(dib[s]);
                    Native.DeleteDC(memDC[s]);
                }
            }
        }
    }
}
