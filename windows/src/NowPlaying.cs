using System;
using System.Collections.Generic;
using System.Drawing;
using System.IO;
using System.Linq;
using System.Threading;
using System.Threading.Tasks;
using Windows.Media.Control;

namespace BeatBorder;

public sealed record TrackInfo(MusicApp App, string Title, string Artist, string Album, bool IsPlaying)
{
    public string Key => $"{App}|{Title}|{Artist}|{Album}";
}

/// Watches Spotify and Apple Music through Windows' media controls (the same source as the volume
/// flyout): what's playing, its cover and the cover's palette, in whichever app is in use (or the one
/// picked in the menu). Events arrive on any thread; `Changed` and `Seeked` are raised on the UI thread.
sealed class NowPlayingMonitor : IDisposable
{
    readonly SynchronizationContext ui;
    GlobalSystemMediaTransportControlsSessionManager? manager;
    readonly List<GlobalSystemMediaTransportControlsSession> subscribed = new();
    GlobalSystemMediaTransportControlsSession? session;
    System.Threading.Timer? poll;
    int refreshing;
    int refreshAgain;

    public TrackInfo? Track { get; private set; }
    public Bitmap? Artwork { get; private set; }
    public List<Palette.Region> AlbumTrueMatch { get; private set; } = new();
    public List<Palette.Region> AlbumVibrant { get; private set; } = new();
    public List<Palette.Region> AlbumTrueNeutrals { get; private set; } = new();

    /// The album palette for the selected color style, with BeatBorder's optional white-cover
    /// accent palette applied for True Match. Matches NowPlayingMonitor.displayPalette on macOS.
    public List<Palette.Region> DisplayPalette(ColorStyle style)
    {
        var raw = style switch
        {
            ColorStyle.Vibrant => AlbumVibrant,
            ColorStyle.TrueNeutrals => AlbumTrueNeutrals,
            _ => AlbumTrueMatch,
        };
        return style == ColorStyle.TrueMatch
            ? Palette.AccentPalette(raw, Settings.Current.WhiteCoverAccents)
            : raw;
    }
    /// A music app has a media session, playing or not.
    public MusicApp? SessionApp { get; private set; }

    string? artworkKey;
    double lastPosition = -1;
    DateTimeOffset lastPositionStamp;

    public event Action? Changed;
    public event Action? Seeked;

    public NowPlayingMonitor(SynchronizationContext ui) { this.ui = ui; }

    public static MusicApp? AppFor(string? aumid)
    {
        var s = (aumid ?? "").ToLowerInvariant();
        if (s.Contains("spotify")) return MusicApp.Spotify;
        if (s.Contains("applemusic") || s.Contains("itunes")) return MusicApp.AppleMusic;
        return null;
    }

    public async Task StartAsync()
    {
        try
        {
            manager = await GlobalSystemMediaTransportControlsSessionManager.RequestAsync();
            manager.SessionsChanged += (_, _) => Refresh();
            manager.CurrentSessionChanged += (_, _) => Refresh();
        }
        catch (Exception e)
        {
            Log.Write("Media controls unavailable: " + e.Message);
        }
        poll = new System.Threading.Timer(_ => Refresh(), null, 0, 2000);
    }

    public void Refresh()
    {
        if (Interlocked.Exchange(ref refreshing, 1) == 1) { Interlocked.Exchange(ref refreshAgain, 1); return; }
        _ = RefreshAsync();
    }

    async Task RefreshAsync()
    {
        try
        {
            do
            {
                Interlocked.Exchange(ref refreshAgain, 0);
                await RefreshOnce();
            } while (Interlocked.Exchange(ref refreshAgain, 0) == 1);
        }
        catch (Exception e) { Log.Write("Now playing refresh failed: " + e.Message); }
        finally { Interlocked.Exchange(ref refreshing, 0); }
    }

    bool Allowed(MusicApp app) => Settings.Current.MusicSource switch
    {
        MusicSource.Spotify => app == MusicApp.Spotify,
        MusicSource.AppleMusic => app == MusicApp.AppleMusic,
        _ => true,
    };

    async Task RefreshOnce()
    {
        if (manager == null) return;
        var sessions = manager.GetSessions()
            .Where(s => AppFor(s.SourceAppUserModelId) is MusicApp a && Allowed(a)).ToList();
        Resubscribe(sessions);

        GlobalSystemMediaTransportControlsSession? pick = null;
        var current = manager.GetCurrentSession();
        bool IsPlaying(GlobalSystemMediaTransportControlsSession s)
        {
            try { return s.GetPlaybackInfo()?.PlaybackStatus == GlobalSystemMediaTransportControlsSessionPlaybackStatus.Playing; }
            catch { return false; }
        }
        var playing = sessions.Where(IsPlaying).ToList();
        if (playing.Count > 0)
            pick = playing.FirstOrDefault(s => current != null && s.SourceAppUserModelId == current.SourceAppUserModelId) ?? playing[0];
        else if (session != null && sessions.Any(s => s.SourceAppUserModelId == session.SourceAppUserModelId))
            pick = sessions.First(s => s.SourceAppUserModelId == session.SourceAppUserModelId);
        else if (current != null && sessions.Any(s => s.SourceAppUserModelId == current.SourceAppUserModelId))
            pick = sessions.First(s => s.SourceAppUserModelId == current.SourceAppUserModelId);
        else pick = sessions.FirstOrDefault();

        session = pick;
        TrackInfo? track = null;
        GlobalSystemMediaTransportControlsSessionMediaProperties? props = null;
        if (pick != null && AppFor(pick.SourceAppUserModelId) is MusicApp app)
        {
            try { props = await pick.TryGetMediaPropertiesAsync(); } catch { }
            bool isPlaying = IsPlaying(pick);
            if (props != null && !string.IsNullOrEmpty(props.Title))
                track = new TrackInfo(app, props.Title ?? "", props.Artist ?? "", props.AlbumTitle ?? "", isPlaying);
        }
        var sessionApp = pick != null ? AppFor(pick.SourceAppUserModelId) : null;

        Bitmap? loadedArt = null;
        List<Palette.Region>? loadedTrueMatch = null, loadedVibrant = null, loadedTrueNeutrals = null;
        bool clearArtwork = false;
        if (artworkKey != track?.Key)
        {
            if (track != null && props?.Thumbnail != null)
            {
                var art = await LoadArtwork(props);
                if (art != null)
                {
                    var (tm, vib, tn) = await Task.Run(() => Palette.ExtractBoth(art));
                    artworkKey = track.Key;
                    loadedArt = art;
                    loadedTrueMatch = tm;
                    loadedVibrant = vib;
                    loadedTrueNeutrals = tn;
                }
                else clearArtwork = true;   // keep the old key so a transient failure retries
            }
            else
            {
                artworkKey = track?.Key;
                clearArtwork = true;
            }
        }

        Post(() =>
        {
            bool changed = false;
            if (loadedArt != null)
            {
                Artwork?.Dispose();
                Artwork = loadedArt;
                AlbumTrueMatch = loadedTrueMatch!;
                AlbumVibrant = loadedVibrant!;
                AlbumTrueNeutrals = loadedTrueNeutrals!;
                changed = true;
            }
            else if (clearArtwork)
            {
                // A new track without a cover must not inherit the previous track's palette.
                Artwork?.Dispose();
                Artwork = null;
                AlbumTrueMatch = new();
                AlbumVibrant = new();
                AlbumTrueNeutrals = new();
                changed = true;
            }
            if (track != Track || sessionApp != SessionApp) changed = true;
            Track = track;
            SessionApp = sessionApp;
            if (changed) Changed?.Invoke();
        });
    }

    void Resubscribe(List<GlobalSystemMediaTransportControlsSession> sessions)
    {
        var ids = sessions.Select(s => s.SourceAppUserModelId).ToHashSet();
        var have = subscribed.Select(s => s.SourceAppUserModelId).ToHashSet();
        if (ids.SetEquals(have)) return;
        foreach (var s in subscribed)
        {
            s.MediaPropertiesChanged -= OnMedia;
            s.PlaybackInfoChanged -= OnPlayback;
            s.TimelinePropertiesChanged -= OnTimeline;
        }
        subscribed.Clear();
        foreach (var s in sessions)
        {
            s.MediaPropertiesChanged += OnMedia;
            s.PlaybackInfoChanged += OnPlayback;
            s.TimelinePropertiesChanged += OnTimeline;
            subscribed.Add(s);
        }
    }

    void OnMedia(GlobalSystemMediaTransportControlsSession s, MediaPropertiesChangedEventArgs e) => Refresh();
    void OnPlayback(GlobalSystemMediaTransportControlsSession s, PlaybackInfoChangedEventArgs e)
    {
        lastPosition = -1;   // resuming: the beat may land anywhere
        Post(() => Seeked?.Invoke());
        Refresh();
    }

    void OnTimeline(GlobalSystemMediaTransportControlsSession s, TimelinePropertiesChangedEventArgs e)
    {
        try
        {
            if (session == null || s.SourceAppUserModelId != session.SourceAppUserModelId) return;
            var t = s.GetTimelineProperties();
            double pos = t.Position.TotalSeconds;
            var stamp = t.LastUpdatedTime;
            bool playing = s.GetPlaybackInfo()?.PlaybackStatus == GlobalSystemMediaTransportControlsSessionPlaybackStatus.Playing;
            if (lastPosition >= 0)
            {
                double expected = lastPosition + (playing ? (stamp - lastPositionStamp).TotalSeconds : 0);
                if (Math.Abs(pos - expected) > 1.5) Post(() => Seeked?.Invoke());
            }
            lastPosition = pos;
            lastPositionStamp = stamp;
        }
        catch { }
    }

    static async Task<Bitmap?> LoadArtwork(GlobalSystemMediaTransportControlsSessionMediaProperties props)
    {
        try
        {
            using var ras = await props.Thumbnail.OpenReadAsync();
            using var stream = ras.AsStreamForRead();
            using var copy = new MemoryStream();
            await stream.CopyToAsync(copy);
            copy.Position = 0;
            using var decoded = new Bitmap(copy);
            return new Bitmap(decoded);
        }
        catch (Exception e)
        {
            Log.Write("Couldn't read the cover: " + e.Message);
            return null;
        }
    }

    void Post(Action a) => ui.Post(_ => a(), null);

    public void PlayPause() => _ = session?.TryTogglePlayPauseAsync();
    public void Next() => _ = session?.TrySkipNextAsync();
    public void Previous() => _ = session?.TrySkipPreviousAsync();

    public void Dispose()
    {
        poll?.Dispose();
        Artwork?.Dispose();
    }
}
