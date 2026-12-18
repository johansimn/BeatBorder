using System;
using System.Diagnostics;
using System.IO;
using System.Linq;
using System.Runtime.InteropServices;
using System.Threading;
using Microsoft.Win32;
using NAudio.CoreAudioApi;
using NAudio.CoreAudioApi.Interfaces;
using NAudio.Wave;

namespace BeatBorder;

public enum MusicApp { Spotify, AppleMusic }

static class MusicAppInfo
{
    public static string Name(this MusicApp app) => app == MusicApp.Spotify ? "Spotify" : "Apple Music";

    /// Executable names whose sound is the app's music.
    public static string[] Executables(this MusicApp app) =>
        app == MusicApp.Spotify ? new[] { "spotify.exe" } : new[] { "applemusic.exe", "itunes.exe" };

    /// The app's root process (its helpers, which actually play the sound, are its children).
    public static int RootProcess(this MusicApp app)
    {
        var exes = app.Executables();
        var all = Native.Processes();
        var mine = all.Where(p => exes.Contains(p.Exe.ToLowerInvariant())).ToList();
        if (mine.Count == 0) return 0;
        var pids = mine.Select(p => p.Pid).ToHashSet();
        var root = mine.FirstOrDefault(p => !pids.Contains(p.ParentPid));
        return root.Pid != 0 ? root.Pid : mine[0].Pid;
    }

    const string SpotifyPackage = "SpotifyAB.SpotifyMusic_zpdnekdrzrea0";
    const string AppleMusicPackage = "AppleInc.AppleMusicWin_nzyj5cx40ttqa";
    const string ITunesPackage = "AppleInc.iTunes_nzyj5cx40ttqa";
    static readonly object cacheGate = new();
    static double runningAt = -100, installedAt = -100;
    static bool spotifyRunning, appleRunning, spotifyInstalled, appleInstalled;
    static string? appleAumid;

    /// The app has a process (checked at most every 2 s).
    public static bool IsRunning(this MusicApp app)
    {
        lock (cacheGate)
        {
            if (Clock.Now - runningAt > 2)
            {
                runningAt = Clock.Now;
                var exes = Native.Processes().Select(p => p.Exe.ToLowerInvariant()).ToHashSet();
                spotifyRunning = MusicApp.Spotify.Executables().Any(exes.Contains);
                appleRunning = MusicApp.AppleMusic.Executables().Any(exes.Contains);
            }
            return app == MusicApp.Spotify ? spotifyRunning : appleRunning;
        }
    }

    /// The app is installed for this user: desktop or Microsoft Store Spotify, Apple Music or iTunes.
    public static bool IsInstalled(this MusicApp app)
    {
        lock (cacheGate)
        {
            if (Clock.Now - installedAt > 30)
            {
                installedAt = Clock.Now;
                try { spotifyInstalled = SpotifyInstalled(); } catch { spotifyInstalled = false; }
                try { appleInstalled = AppleInstalled(); } catch { appleInstalled = false; }
            }
            return app == MusicApp.Spotify ? spotifyInstalled : appleInstalled;
        }
    }

    static string Local => Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData);
    static string SpotifyExe => Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.ApplicationData), "Spotify", "Spotify.exe");

    static string? ITunesExe()
    {
        foreach (var root in new[] { Environment.SpecialFolder.ProgramFiles, Environment.SpecialFolder.ProgramFilesX86 })
        {
            var path = Path.Combine(Environment.GetFolderPath(root), "iTunes", "iTunes.exe");
            if (File.Exists(path)) return path;
        }
        return null;
    }

    static bool SpotifyInstalled()
    {
        if (File.Exists(SpotifyExe) || Directory.Exists(Path.Combine(Local, "Packages", SpotifyPackage))) return true;
        using var key = Registry.CurrentUser.OpenSubKey(@"Software\Classes\spotify");
        return key != null;
    }

    static bool AppleInstalled() =>
        Directory.Exists(Path.Combine(Local, "Packages", AppleMusicPackage))
        || Directory.Exists(Path.Combine(Local, "Packages", ITunesPackage))
        || ITunesExe() != null;

    /// Remembers the app id Windows' media controls report for Apple Music, to launch exactly it.
    public static void NoteAppId(this MusicApp app, string? aumid)
    {
        if (app == MusicApp.AppleMusic && aumid != null && aumid.Contains('!')) lock (cacheGate) appleAumid = aumid;
    }

    /// Opens the app (the Mac's openPlayer): Spotify through its spotify: link, Apple Music or iTunes
    /// through its Store app id or its program file.
    public static bool Open(this MusicApp app)
    {
        try
        {
            if (app == MusicApp.Spotify)
            {
                try { Process.Start(new ProcessStartInfo("spotify:") { UseShellExecute = true }); return true; }
                catch when (File.Exists(SpotifyExe)) { Process.Start(new ProcessStartInfo(SpotifyExe) { UseShellExecute = true }); return true; }
            }
            string? aumid;
            lock (cacheGate) aumid = appleAumid;
            if (aumid == null && Directory.Exists(Path.Combine(Local, "Packages", AppleMusicPackage))) aumid = AppleMusicPackage + "!App";
            if (aumid == null && Directory.Exists(Path.Combine(Local, "Packages", ITunesPackage))) aumid = ITunesPackage + "!iTunes";
            if (aumid != null)
            {
                Process.Start(new ProcessStartInfo("explorer.exe", "shell:AppsFolder\\" + aumid) { UseShellExecute = true });
                return true;
            }
            if (ITunesExe() is string exe) { Process.Start(new ProcessStartInfo(exe) { UseShellExecute = true }); return true; }
        }
        catch (Exception e) { Log.Write($"Couldn't open {app.Name()}: {e.Message}"); }
        return false;
    }
}

/// Watches the default output device and measures its latency (WASAPI's shared-mode stream latency
/// and device period, plus a Bluetooth allowance). The Mac reads the device's latency from Core Audio
/// and follows it the same way. Create and use it on an MTA thread.
[ComVisible(true)]
sealed class OutputDevices : IMMNotificationClient, IDisposable
{
    readonly MMDeviceEnumerator enumerator = new();
    readonly Action changed;

    public OutputDevices(Action changed)
    {
        this.changed = changed;
        enumerator.RegisterEndpointNotificationCallback(this);
    }

    public (double Seconds, bool Bluetooth, string Name) Measure()
    {
        using var device = enumerator.GetDefaultAudioEndpoint(DataFlow.Render, Role.Multimedia);
        bool bluetooth = IsBluetooth(device);
        long period = 0, stream = 0;
        var client = device.AudioClient;
        try
        {
            period = client.DefaultDevicePeriod;
            try
            {
                client.Initialize(AudioClientShareMode.Shared, AudioClientStreamFlags.None, period > 0 ? period : 100000, 0, client.MixFormat, Guid.Empty);
                stream = client.StreamLatency;
            }
            catch { }
        }
        finally { client.Dispose(); }
        string name = "";
        try { name = device.FriendlyName; } catch { }
        return (OutputLatencyModel.Seconds(stream, period, bluetooth), bluetooth, name);
    }

    static bool IsBluetooth(MMDevice device)
    {
        string? enumeratorName = null, connected = null, name = null;
        try
        {
            var key = new PropertyKey(new Guid("a45c254e-df1c-4efd-8020-67d146a850e0"), 24);   // PKEY_Device_EnumeratorName
            if (device.Properties.Contains(key)) enumeratorName = device.Properties[key].Value as string;
        }
        catch { }
        try
        {
            var topology = device.DeviceTopology;
            for (uint i = 0; i < topology.ConnectorCount && connected == null; i++)
            {
                try { connected = topology.GetConnector(i).ConnectedToDeviceId; } catch { }
            }
        }
        catch { }
        try { name = device.FriendlyName; } catch { }
        return OutputLatencyModel.LooksBluetooth(enumeratorName, connected, name);
    }

    public void OnDefaultDeviceChanged(DataFlow flow, Role role, string defaultDeviceId) { if (flow == DataFlow.Render) changed(); }
    public void OnDeviceStateChanged(string deviceId, DeviceState newState) => changed();
    public void OnDeviceAdded(string pwstrDeviceId) { }
    public void OnDeviceRemoved(string deviceId) => changed();
    public void OnPropertyValueChanged(string pwstrDeviceId, PropertyKey key) { }

    public void Dispose()
    {
        try { enumerator.UnregisterEndpointNotificationCallback(this); } catch { }
        enumerator.Dispose();
    }
}

/// Listens to the music app only, through a WASAPI process-loopback capture of its process tree
/// (Windows 10 2004 and later), and feeds the beat detector. Capture runs only while the music app
/// is playing. Where process loopback isn't available, or hears nothing while the app says it's
/// playing, it falls back to the whole system's output. Nothing is recorded or saved: samples are
/// analysed in memory and dropped.
sealed class AudioCapture : IDisposable
{
    public readonly BeatDetector Detector = new();
    readonly Thread thread;
    readonly AutoResetEvent changed = new(false);
    volatile bool disposed;

    readonly object gate = new();
    MusicApp? targetApp;
    bool targetPlaying;
    double stoppedPlayingAt = -100;
    volatile int wantedHop = 256;
    volatile bool restartRequested;

    volatile BeatStatusKind statusKind = BeatStatusKind.Waiting;
    volatile string failure = "";
    volatile bool systemWide;
    OutputDevices? devices;
    volatile bool latencyDirty = true;
    double deviceLatency = OutputLatencyModel.Floor;
    double userOffset;

    /// Beat Sync status for the menu and Settings (MusicAudioTap.status on the Mac).
    public BeatStatus Status
    {
        get
        {
            lock (gate) if (targetApp == null) return new BeatStatus(BeatStatusKind.Off);
            var kind = statusKind;
            return new BeatStatus(kind, kind == BeatStatusKind.Failed ? failure : "", kind == BeatStatusKind.Listening && systemWide);
        }
    }

    /// The output device's latency, without the user's offset (for Settings → Beat).
    public double DetectedLatency => Volatile.Read(ref deviceLatency);

    public AudioCapture()
    {
        thread = new Thread(Run) { IsBackground = true, Name = "BeatBorder audio" };
        thread.SetApartmentState(ApartmentState.MTA);
        thread.Start();
    }

    /// What to listen to. `active` is false when the light is off or not in Music Sync.
    public void SetTarget(MusicApp? app, bool playing, bool active)
    {
        lock (gate)
        {
            var newApp = active ? app : null;
            if (newApp != targetApp) restartRequested = true;
            if (targetPlaying && !playing) stoppedPlayingAt = Clock.Now;
            targetApp = newApp;
            targetPlaying = playing && active;
        }
        changed.Set();
    }

    public void SetHop(int hop)
    {
        if (hop == wantedHop) return;
        wantedHop = hop;
        restartRequested = true;
        changed.Set();
    }

    /// The output device's latency plus the user's offset: process loopback taps the stream before
    /// the device buffer, so it's heard a little later.
    public void SetSyncOffset(double milliseconds)
    {
        Volatile.Write(ref userOffset, milliseconds / 1000);
        Detector.SetLatency(DetectedLatency + Volatile.Read(ref userOffset));
    }

    /// Re-measures the output latency after the default device changed. Audio thread only.
    void RefreshLatency()
    {
        if (!latencyDirty) return;
        latencyDirty = false;
        try
        {
            devices ??= new OutputDevices(() => { latencyDirty = true; changed.Set(); });
            var (seconds, bluetooth, name) = devices.Measure();
            if (Math.Abs(seconds - DetectedLatency) > 0.0005 || name.Length > 0)
                Log.Write($"Output latency {Math.Round(seconds * 1000)} ms on {name}{(bluetooth ? " (Bluetooth)" : "")}");
            Volatile.Write(ref deviceLatency, seconds);
            Detector.SetLatency(seconds + Volatile.Read(ref userOffset));
        }
        catch (Exception e) { Log.Write("Couldn't read the output latency: " + e.Message); }
    }

    /// Sound reached the listener recently (MusicAudioTap's "heard").
    bool Heard() => Clock.Now - BeatState.LastSoundTime < 1.5 + DetectedLatency + Volatile.Read(ref userOffset);

    public void Dispose()
    {
        disposed = true;
        changed.Set();
        thread.Join(2000);
    }

    bool ShouldListen(out MusicApp app)
    {
        lock (gate)
        {
            app = targetApp ?? MusicApp.Spotify;
            if (targetApp == null) return false;
            // Keep listening a few seconds after a pause, so a quick resume doesn't miss the first beat.
            return targetPlaying || Clock.Now - stoppedPlayingAt < 5;
        }
    }

    bool TargetIsPlaying { get { lock (gate) return targetPlaying; } }

    void Run()
    {
        try { RunLoop(); }
        finally { try { devices?.Dispose(); } catch { } }
    }

    void RunLoop()
    {
        bool processLoopbackWorks = Environment.OSVersion.Version.Build >= 19041;
        double systemFallbackUntil = 0;
        while (!disposed)
        {
            RefreshLatency();
            if (!ShouldListen(out var app))
            {
                statusKind = BeatStatusKind.Waiting;
                changed.WaitOne(1000);
                continue;
            }
            restartRequested = false;
            try
            {
                int pid = app.RootProcess();
                if (processLoopbackWorks && pid != 0 && Clock.Now >= systemFallbackUntil)
                {
                    bool heardNothing = CaptureProcess(pid, app);
                    if (heardNothing)
                    {
                        Log.Write("Process loopback heard only silence while playing; using system output for a while");
                        systemFallbackUntil = Clock.Now + 300;
                    }
                }
                else
                {
                    CaptureSystem(app);
                }
            }
            catch (Exception e)
            {
                Log.Write("Audio capture failed: " + e.Message);
                if (processLoopbackWorks && e is COMException or InvalidOperationException or EntryPointNotFoundException)
                {
                    processLoopbackWorks = false;
                    Log.Write("Process loopback unavailable; listening to the system output instead");
                }
                failure = e.Message;
                statusKind = BeatStatusKind.Failed;
                changed.WaitOne(2000);
            }
        }
    }

    bool KeepGoing(MusicApp app) => !disposed && !restartRequested && ShouldListen(out var now) && now == app;

    // MARK: Process loopback

    [ComImport, Guid("1CB9AD4C-DBFA-4c32-B178-C2F568A703B2"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    interface IAudioClient
    {
        [PreserveSig] int Initialize(int shareMode, uint streamFlags, long bufferDuration, long periodicity, IntPtr format, IntPtr sessionGuid);
        [PreserveSig] int GetBufferSize(out uint frames);
        [PreserveSig] int GetStreamLatency(out long latency);
        [PreserveSig] int GetCurrentPadding(out uint padding);
        [PreserveSig] int IsFormatSupported(int shareMode, IntPtr format, out IntPtr closest);
        [PreserveSig] int GetMixFormat(out IntPtr format);
        [PreserveSig] int GetDevicePeriod(out long defaultPeriod, out long minimumPeriod);
        [PreserveSig] int Start();
        [PreserveSig] int Stop();
        [PreserveSig] int Reset();
        [PreserveSig] int SetEventHandle(IntPtr handle);
        [PreserveSig] int GetService(ref Guid riid, [MarshalAs(UnmanagedType.IUnknown)] out object service);
    }

    [ComImport, Guid("C8ADBD64-E71E-48a0-A4DE-185C395CD317"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    interface IAudioCaptureClient
    {
        [PreserveSig] int GetBuffer(out IntPtr data, out uint frames, out uint flags, out ulong devicePosition, out ulong qpcPosition);
        [PreserveSig] int ReleaseBuffer(uint frames);
        [PreserveSig] int GetNextPacketSize(out uint frames);
    }

    [ComImport, Guid("72A22D78-CDE4-431D-B8CC-843A71199B6D"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    interface IActivateAudioInterfaceAsyncOperation
    {
        [PreserveSig] int GetActivateResult(out int activateResult, [MarshalAs(UnmanagedType.IUnknown)] out object activatedInterface);
    }

    [ComImport, Guid("41D949AB-9862-444A-80F6-C261334DA5EB"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    interface IActivateAudioInterfaceCompletionHandler
    {
        void ActivateCompleted(IActivateAudioInterfaceAsyncOperation operation);
    }

    [ComImport, Guid("94ea2b94-e9cc-49e0-c0ff-ee64ca8f5b90"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    interface IAgileObject { }

    [ComVisible(true), ClassInterface(ClassInterfaceType.None)]
    sealed class ActivationHandler : IActivateAudioInterfaceCompletionHandler, IAgileObject
    {
        public readonly ManualResetEventSlim Done = new(false);
        public int Result;
        public object? Client;

        public void ActivateCompleted(IActivateAudioInterfaceAsyncOperation operation)
        {
            try
            {
                int hr = operation.GetActivateResult(out int result, out object client);
                Result = hr < 0 ? hr : result;
                if (Result >= 0) Client = client;
            }
            catch (Exception e) { Result = e.HResult; }
            finally { Done.Set(); }
        }
    }

    [DllImport("Mmdevapi.dll", ExactSpelling = true)]
    static extern int ActivateAudioInterfaceAsync([MarshalAs(UnmanagedType.LPWStr)] string deviceInterfacePath, ref Guid riid,
        IntPtr activationParams, IActivateAudioInterfaceCompletionHandler handler, out IActivateAudioInterfaceAsyncOperation operation);

    const uint AUDCLNT_STREAMFLAGS_LOOPBACK = 0x00020000, AUDCLNT_STREAMFLAGS_EVENTCALLBACK = 0x00040000,
               AUDCLNT_STREAMFLAGS_AUTOCONVERTPCM = 0x80000000, AUDCLNT_STREAMFLAGS_SRC_DEFAULT_QUALITY = 0x08000000;
    const uint AUDCLNT_BUFFERFLAGS_SILENT = 0x2, AUDCLNT_BUFFERFLAGS_TIMESTAMP_ERROR = 0x4;
    const int SampleRate = 48000;

    /// Returns true when it gave up because the app's process tree stayed silent while playing.
    bool CaptureProcess(int pid, MusicApp app)
    {
        IntPtr activation = Marshal.AllocHGlobal(12);
        IntPtr propVariant = Marshal.AllocHGlobal(24);
        IntPtr format = Marshal.AllocHGlobal(18);
        IAudioClient? client = null;
        IAudioCaptureClient? capture = null;
        try
        {
            // AUDIOCLIENT_ACTIVATION_PARAMS { PROCESS_LOOPBACK, { pid, INCLUDE_TARGET_PROCESS_TREE } }
            Marshal.WriteInt32(activation, 0, 1);
            Marshal.WriteInt32(activation, 4, pid);
            Marshal.WriteInt32(activation, 8, 0);
            // PROPVARIANT { VT_BLOB, blob { cbSize, pBlobData } }
            for (int i = 0; i < 24; i += 4) Marshal.WriteInt32(propVariant, i, 0);
            Marshal.WriteInt16(propVariant, 0, 65);
            Marshal.WriteInt32(propVariant, 8, 12);
            Marshal.WriteIntPtr(propVariant, IntPtr.Size == 8 ? 16 : 12, activation);

            var iid = typeof(IAudioClient).GUID;
            var handler = new ActivationHandler();
            int hr = ActivateAudioInterfaceAsync("VAD\\Process_Loopback", ref iid, propVariant, handler, out var operation);
            if (hr < 0) throw new COMException("ActivateAudioInterfaceAsync", hr);
            if (!handler.Done.Wait(5000)) throw new InvalidOperationException("Process loopback activation timed out");
            GC.KeepAlive(operation);
            if (handler.Result < 0 || handler.Client == null) throw new COMException("Process loopback activation", handler.Result);
            client = (IAudioClient)handler.Client;

            // WAVEFORMATEX: 16-bit PCM, stereo, 48 kHz (the engine converts whatever the app plays).
            Marshal.WriteInt16(format, 0, 1);
            Marshal.WriteInt16(format, 2, 2);
            Marshal.WriteInt32(format, 4, SampleRate);
            Marshal.WriteInt32(format, 8, SampleRate * 4);
            Marshal.WriteInt16(format, 12, 4);
            Marshal.WriteInt16(format, 14, 16);
            Marshal.WriteInt16(format, 16, 0);
            hr = client.Initialize(0, AUDCLNT_STREAMFLAGS_LOOPBACK | AUDCLNT_STREAMFLAGS_EVENTCALLBACK
                                      | AUDCLNT_STREAMFLAGS_AUTOCONVERTPCM | AUDCLNT_STREAMFLAGS_SRC_DEFAULT_QUALITY,
                                   200000, 0, format, IntPtr.Zero);
            if (hr < 0) throw new COMException("IAudioClient.Initialize", hr);
            using var ready = new AutoResetEvent(false);
            hr = client.SetEventHandle(ready.SafeWaitHandle.DangerousGetHandle());
            if (hr < 0) throw new COMException("IAudioClient.SetEventHandle", hr);
            var captureIid = typeof(IAudioCaptureClient).GUID;
            hr = client.GetService(ref captureIid, out object service);
            if (hr < 0) throw new COMException("IAudioClient.GetService", hr);
            capture = (IAudioCaptureClient)service;

            int hop = wantedHop;
            Detector.Configure(SampleRate, hop);
            hr = client.Start();
            if (hr < 0) throw new COMException("IAudioClient.Start", hr);
            Log.Write($"Listening to {app.Name()} (process {pid})");
            systemWide = false;
            statusKind = BeatStatusKind.Silent;

            var mono = new float[SampleRate / 10];
            double started = Clock.Now, lastSound = Clock.Now, lastCheck = Clock.Now;
            while (KeepGoing(app))
            {
                ready.WaitOne(100);
                while (capture.GetNextPacketSize(out uint packet) >= 0 && packet > 0)
                {
                    if (capture.GetBuffer(out IntPtr data, out uint frames, out uint flags, out _, out ulong qpc) < 0) break;
                    int count = (int)Math.Min(frames, (uint)mono.Length);
                    bool silent = (flags & AUDCLNT_BUFFERFLAGS_SILENT) != 0;
                    float peak = 0;
                    unsafe
                    {
                        short* s = (short*)data;
                        for (int i = 0; i < count; i++)
                        {
                            float v = silent ? 0 : (s[2 * i] + s[2 * i + 1]) * (0.5f / 32768f);
                            mono[i] = v;
                            peak = Math.Max(peak, MathF.Abs(v));
                        }
                    }
                    double now = Clock.Now;
                    double start = now - frames / (double)SampleRate;
                    if ((flags & AUDCLNT_BUFFERFLAGS_TIMESTAMP_ERROR) == 0 && qpc != 0)
                    {
                        double stamped = qpc / 1e7;
                        if (Math.Abs(stamped - start) < 0.5) start = stamped;
                    }
                    capture.ReleaseBuffer(frames);
                    if (peak > 1e-4f) lastSound = now;
                    Detector.Process(mono.AsSpan(0, count), start);
                }
                RefreshLatency();
                statusKind = Heard() ? BeatStatusKind.Listening : BeatStatusKind.Silent;
                double t = Clock.Now;
                if (t - lastCheck > 2)
                {
                    lastCheck = t;
                    // The app quit or restarted: find its new process.
                    if (app.RootProcess() != pid) { restartRequested = true; }
                    // Playing but the process tree is silent: the sound comes from somewhere else.
                    if (TargetIsPlaying && t - lastSound > 8 && t - started > 8) return true;
                }
            }
            return false;
        }
        finally
        {
            try { client?.Stop(); } catch { }
            if (capture != null) Marshal.ReleaseComObject(capture);
            if (client != null) Marshal.ReleaseComObject(client);
            Marshal.FreeHGlobal(activation);
            Marshal.FreeHGlobal(propVariant);
            Marshal.FreeHGlobal(format);
        }
    }

    // MARK: Whole-system fallback

    void CaptureSystem(MusicApp app)
    {
        using var capture = new WasapiLoopbackCapture();
        var wf = capture.WaveFormat;
        int channels = Math.Max(wf.Channels, 1);
        bool isFloat = wf.Encoding == WaveFormatEncoding.IeeeFloat
            || (wf.Encoding == WaveFormatEncoding.Extensible && wf.BitsPerSample == 32);
        int bytesPerSample = wf.BitsPerSample / 8;
        Detector.Configure(wf.SampleRate, wantedHop);
        var mono = new float[wf.SampleRate];
        capture.DataAvailable += (_, e) =>
        {
            int frames = e.BytesRecorded / (bytesPerSample * channels);
            frames = Math.Min(frames, mono.Length);
            for (int i = 0; i < frames; i++)
            {
                float sum = 0;
                for (int c = 0; c < channels; c++)
                {
                    int off = (i * channels + c) * bytesPerSample;
                    sum += isFloat ? BitConverter.ToSingle(e.Buffer, off)
                         : bytesPerSample == 2 ? BitConverter.ToInt16(e.Buffer, off) / 32768f
                         : bytesPerSample == 4 ? BitConverter.ToInt32(e.Buffer, off) / 2147483648f : 0;
                }
                mono[i] = sum / channels;
            }
            Detector.Process(mono.AsSpan(0, frames), Clock.Now - frames / (double)wf.SampleRate);
        };
        capture.StartRecording();
        Log.Write("Listening to the system output");
        systemWide = true;
        statusKind = BeatStatusKind.Silent;
        while (KeepGoing(app))
        {
            changed.WaitOne(250);
            RefreshLatency();
            statusKind = Heard() ? BeatStatusKind.Listening : BeatStatusKind.Silent;
        }
        capture.StopRecording();
    }
}
