using System;
using System.Collections.Generic;
using System.Drawing;
using System.IO;
using System.Linq;
using System.Threading;
using System.Threading.Tasks;
using Windows.Media.Control;

namespace BeatBorder;

/// A track as Windows' media controls describe it. `Position` is at `Stamp`; equality ignores the
/// timeline so a progressing song isn't a change (the Mac compares id, name, art and play state).
public sealed record TrackInfo(MusicApp App, string Title, string Artist, string Album, bool IsPlaying,
                               double Position = 0, double Duration = 0, DateTimeOffset Stamp = default, bool HasTimeline = false)
{
    public string Key => $"{App}|{Title}|{Artist}|{Album}";

    /// Playback position extrapolated to `now` (TrackInfo.position(at:) on the Mac).
    public double PositionAt(DateTimeOffset now)
    {
        if (!IsPlaying) return Position;
        double p = Position + Math.Max((now - Stamp).TotalSeconds, 0);
        return Duration > 0 ? Math.Min(p, Duration) : p;
    }

    public bool Equals(TrackInfo? other) =>
        other is not null && App == other.App && Title == other.Title && Artist == other.Artist
        && Album == other.Album && IsPlaying == other.IsPlaying;

    public override int GetHashCode() => HashCode.Combine(App, Title, Artist, Album, IsPlaying);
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

    /// The app whose music drives the light (NowPlayingMonitor.activePlayer on the Mac).
    public MusicApp ActivePlayer { get; private set; } = MusicApp.Spotify;
    MusicApp? lastPlayed;

    /// The active app is running.
    public bool IsRunning => SessionApp == ActivePlayer || ActivePlayer.IsRunning();

    /// The app to open when nothing is running: the chosen one, else whichever is installed.
    public MusicApp? PreferredPlayer => Settings.Current.MusicSource switch
    {
        MusicSource.Spotify => MusicApp.Spotify.IsInstalled() ? MusicApp.Spotify : null,
        MusicSource.AppleMusic => MusicApp.AppleMusic.IsInstalled() ? MusicApp.AppleMusic : null,
        _ => lastPlayed == ActivePlayer && ActivePlayer.IsInstalled() ? ActivePlayer
            : MusicApp.Spotify.IsInstalled() ? MusicApp.Spotify
            : MusicApp.AppleMusic.IsInstalled() ? MusicApp.AppleMusic : null,
    };

    public void OpenPlayer() => PreferredPlayer?.Open();

    /// Installed players, for the welcome window's wording.
    public static string[] InstalledNames() =>
        new[] { MusicApp.Spotify, MusicApp.AppleMusic }.Where(a => a.IsInstalled()).Select(a => a.Name()).ToArray();

    string? artworkKey;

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
            app.NoteAppId(pick.SourceAppUserModelId);
            try { props = await pick.TryGetMediaPropertiesAsync(); } catch { }
            bool isPlaying = IsPlaying(pick);
            double position = 0, duration = 0;
            var stamp = DateTimeOffset.Now;
            bool timeline = false;
            try
            {
                var t = pick.GetTimelineProperties();
                position = Math.Max((t.Position - t.StartTime).TotalSeconds, 0);
                duration = Math.Max((t.EndTime - t.StartTime).TotalSeconds, 0);
                // Only a properly stamped timeline can tell a seek from the clock running on.
                if (t.LastUpdatedTime.Year > 2000 && t.LastUpdatedTime <= stamp.AddSeconds(1) && duration > 0)
                {
                    stamp = t.LastUpdatedTime;
                    timeline = true;
                }
            }
            catch { }
            if (props != null && !string.IsNullOrEmpty(props.Title))
                track = new TrackInfo(app, props.Title ?? "", props.Artist ?? "", props.AlbumTitle ?? "", isPlaying,
                                      position, duration, stamp, timeline);
        }
        var sessionApp = pick != null ? AppFor(pick.SourceAppUserModelId) : null;

        // Like the Mac: a new cover replaces the palette once it's analysed; until then (or if the
        // track has no cover) the previous palette stays. Only "nothing playing" clears it.
        Bitmap? loadedArt = null;
        List<Palette.Region>? loadedTrueMatch = null, loadedVibrant = null, loadedTrueNeutrals = null;
        bool clearArtwork = false;
        if (artworkKey != track?.Key)
        {
            if (track == null)
            {
                artworkKey = null;
                clearArtwork = true;
            }
            else if (props?.Thumbnail != null)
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
                // else: keep the old key and palette; the next refresh retries.
            }
            else artworkKey = track.Key;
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
            else if (clearArtwork && (Artwork != null || AlbumTrueMatch.Count > 0))
            {
                Artwork?.Dispose();
                Artwork = null;
                AlbumTrueMatch = new();
                AlbumVibrant = new();
                AlbumTrueNeutrals = new();
                changed = true;
            }
            var old = Track;
            // A jump in position the clock can't explain is a seek; resuming is a jump too.
            if (old != null && track != null && old.Key == track.Key && track.IsPlaying)
            {
                var now = DateTimeOffset.Now;
                bool jumped = old.HasTimeline && track.HasTimeline && Math.Abs(track.PositionAt(now) - old.PositionAt(now)) > 1.0;
                if (!old.IsPlaying || jumped) Seeked?.Invoke();
            }
            if (track != old || sessionApp != SessionApp) changed = true;
            Track = track;
            SessionApp = sessionApp;
            if (track?.IsPlaying == true) lastPlayed = track.App;
            var active = ChooseActive();
            if (active != ActivePlayer) { ActivePlayer = active; changed = true; }
            if (changed) Changed?.Invoke();
        });
    }

    /// The chosen app, or in Automatic the one playing, else the one played last, else whichever runs.
    MusicApp ChooseActive()
    {
        switch (Settings.Current.MusicSource)
        {
            case MusicSource.Spotify: return MusicApp.Spotify;
            case MusicSource.AppleMusic: return MusicApp.AppleMusic;
        }
        if (Track?.IsPlaying == true) return Track.App;
        if (lastPlayed is MusicApp played) return played;
        if (Track != null) return Track.App;
        if (SessionApp is MusicApp sessionApp) return sessionApp;
        if (MusicApp.Spotify.IsRunning()) return MusicApp.Spotify;
        if (MusicApp.AppleMusic.IsRunning()) return MusicApp.AppleMusic;
        if (!MusicApp.Spotify.IsInstalled() && MusicApp.AppleMusic.IsInstalled()) return MusicApp.AppleMusic;
        return ActivePlayer;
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

    // Every change refreshes; RefreshOnce compares old and new and raises Seeked for a resume or a
    // position jump of more than a second, like the Mac.
    void OnMedia(GlobalSystemMediaTransportControlsSession s, MediaPropertiesChangedEventArgs e) => Refresh();
    void OnPlayback(GlobalSystemMediaTransportControlsSession s, PlaybackInfoChangedEventArgs e) => Refresh();
    void OnTimeline(GlobalSystemMediaTransportControlsSession s, TimelinePropertiesChangedEventArgs e) => Refresh();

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

    // With the player closed, a transport button opens it instead (the Mac's command()).
    public void PlayPause() { if (session != null) _ = session.TryTogglePlayPauseAsync(); else OpenPlayer(); }
    public void Next() { if (session != null) _ = session.TrySkipNextAsync(); else OpenPlayer(); }
    public void Previous() { if (session != null) _ = session.TrySkipPreviousAsync(); else OpenPlayer(); }

    public void Dispose()
    {
        poll?.Dispose();
        Artwork?.Dispose();
    }
}
