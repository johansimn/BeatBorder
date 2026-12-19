// The app's light pipeline in one object, wired like the Mac's AppDelegate: settings decide the
// palette (album, custom, preset; Lumn's two exact colours), the analysis hop and the beat latency;
// now-playing changes reset the tempo (new song) or the phase (seek); PCM feeds the beat detector;
// every display frame asks for a LightFrame.
//
// Everything here runs on one isolate. Costs measured AOT on an Apple M-series core: the beat
// detector ~4% of a core at Extreme's 128-sample hop (24 s of 48 kHz audio in 0.9 s), a light
// frame a few microseconds. Palette analysis of artwork (~0.1 s for a 640 px cover) is the heavier
// step: run [BeatBorderCore.analyseArtwork] with `Isolate.run` and pass the result to
// [BeatBorderCore.setAlbumPalettes].

import 'dart:async';
import 'dart:typed_data';

import 'beat_detector.dart';
import 'beat_state.dart';
import 'light_engine.dart';
import 'palette.dart';
import 'settings.dart';

export 'beat_detector.dart';
export 'beat_state.dart';
export 'color_science.dart';
export 'light_engine.dart';
export 'palette.dart';
export 'settings.dart';
export 'theme.dart';
export 'updater.dart';

/// What's playing, as the platform's media session reports it (the Mac's TrackInfo).
class NowPlayingTrack {
  const NowPlayingTrack({
    required this.player,
    required this.id,
    this.name = '',
    this.artist = '',
    this.album = '',
    this.artworkKey,
    required this.isPlaying,
    this.duration = 0,
    this.position = 0,
    this.fetchedAt = 0,
  });

  /// The app playing it (for example a package name or "spotify").
  final String player;

  /// A stable id for the track within that app (title + artist when there is none).
  final String id;
  final String name;
  final String artist;
  final String album;

  /// Identifies the artwork (URL or hash), so unchanged art isn't analysed again.
  final String? artworkKey;
  final bool isPlaying;

  /// Seconds.
  final double duration;

  /// Seconds, at [fetchedAt].
  final double position;

  /// Clock time (seconds, the same clock as frame times) when [position] was read.
  final double fetchedAt;

  /// Playback position extrapolated to [now].
  double positionAt(double now) {
    if (!isPlaying) return position;
    final p = position + (now - fetchedAt);
    return p < duration ? p : duration;
  }

  /// The tempo tracker forgets the tempo when this changes.
  String get key => '$player:$id';

  @override
  bool operator ==(Object other) =>
      other is NowPlayingTrack &&
      other.player == player &&
      other.id == id &&
      other.isPlaying == isPlaying &&
      other.name == name &&
      other.artworkKey == artworkKey;

  @override
  int get hashCode => Object.hash(player, id, isPlaying, name, artworkKey);
}

class BeatBorderCore {
  BeatBorderCore({required this.settings, PlatformConditions? conditions})
      : conditions = conditions ?? PlatformConditions(),
        beatState = BeatState() {
    detector = BeatDetector(beatState);
    engine = LightEngine(settings: settings, beatState: beatState, conditions: this.conditions);
    detector.onSoundStart = _soundStarted;
    _hop = settings.quality.analysisHop;
    settings.addListener(_settingsChanged);
    _settingsChanged();
  }

  final Settings settings;
  final PlatformConditions conditions;
  final BeatState beatState;
  late final BeatDetector detector;
  late final LightEngine engine;

  double? _sampleRate;
  late int _hop;
  double _deviceLatency = 0;
  double _bufferClock = 0;
  String? _lastTrackKey;
  NowPlayingTrack? _track;
  AlbumPalettes _albumPalettes = AlbumPalettes.empty;
  final StreamController<void> _soundStart = StreamController<void>.broadcast(sync: true);

  /// Fires when sound returns after at least a second of silence: wake the frame ticker (the
  /// engine already keeps frames coming for the next 3.5 s while the sound travels to the ear).
  Stream<void> get soundStarted => _soundStart.stream;

  /// The track currently reported by the platform.
  NowPlayingTrack? get track => _track;

  /// The album's palettes for the current artwork (empty when there's none).
  AlbumPalettes get albumPalettes => _albumPalettes;

  /// The album palette for the current Color Style.
  List<PaletteRegion> get albumPalette => _albumPalettes.forStyle(settings.colorStyle);

  /// What the rim shows for the album: True Match uses the white-cover accents when asked.
  List<PaletteRegion> get displayPalette {
    if (settings.colorStyle == ColorStyle.trueMatch) {
      return Palette.accentPalette(albumPalette, enabled: settings.whiteCoverAccents);
    }
    return albumPalette;
  }

  /// Whether audio should be captured now (the light is on and the mode listens to the beat).
  bool get wantsAudio => settings.enabled && settings.mode.needsBeat;

  // MARK: Audio

  /// Call when capture starts or its format changes. Resets the detector.
  void configureAudio({required double sampleRate}) {
    _sampleRate = sampleRate;
    _hop = settings.quality.analysisHop;
    detector.configure(sampleRate: sampleRate, hop: _hop);
    _applyLatency();
  }

  /// The output device's latency in seconds (speaker, Bluetooth, cast): beats are stamped this much
  /// later than they're captured, plus the user's Sync Offset.
  void setOutputLatency(double seconds) {
    _deviceLatency = seconds;
    _applyLatency();
  }

  double get outputLatency => _deviceLatency;

  void _applyLatency() => detector.setLatency(_deviceLatency + settings.syncOffset / 1000);

  /// Interleaved float PCM. [bufferStart] is the capture time of the first frame, in seconds on the
  /// clock [frame] is called with (for example SystemClock.elapsedRealtimeNanos / 1e9 on Android,
  /// CACurrentMediaTime on iOS).
  void processPcm(Float32List samples, {int channels = 1, required double bufferStart}) {
    if (_sampleRate == null) return;
    _bufferClock = bufferStart;
    detector.processInterleaved(samples, channels: channels, bufferStart: bufferStart);
  }

  /// Interleaved 16-bit PCM.
  void processPcm16(Int16List samples, {int channels = 1, required double bufferStart}) {
    if (_sampleRate == null) return;
    _bufferClock = bufferStart;
    detector.processInt16Interleaved(samples, channels: channels, bufferStart: bufferStart);
  }

  void _soundStarted() {
    // Captured now, heard up to 3 s later: keep drawing until it arrives.
    engine.stayAwake(_bufferClock + 3.5);
    _soundStart.add(null);
  }

  // MARK: Now playing

  /// The platform's now-playing info changed (null: nothing playing anywhere).
  void setTrack(NowPlayingTrack? track) {
    _track = track;
    final key = track?.key;
    if (key != _lastTrackKey) {
      _lastTrackKey = key;
      detector.resetTempo();
    }
    if (track == null) _albumPalettes = AlbumPalettes.empty;
    updatePalette();
  }

  /// Playback jumped (a seek) or resumed: keep the tempo, re-learn where the beat falls.
  void notifySeek() => detector.resetPhase();

  /// Artwork analysis (pure; safe to run in another isolate with `Isolate.run`). [rgba] is 8-bit
  /// RGBA, straight alpha, rows top to bottom.
  static AlbumPalettes analyseArtwork(Uint8List rgba, int width, int height,
          {ArtworkColorSpace space = ArtworkColorSpace.srgb}) =>
      Palette.extractAll(rgba, width, height, space: space);

  /// Analyses artwork on this isolate and lights it.
  void setArtwork(Uint8List rgba, int width, int height, {ArtworkColorSpace space = ArtworkColorSpace.srgb}) =>
      setAlbumPalettes(analyseArtwork(rgba, width, height, space: space));

  /// The current track's analysed artwork (from [analyseArtwork]).
  void setAlbumPalettes(AlbumPalettes palettes) {
    _albumPalettes = palettes;
    updatePalette();
  }

  /// The track has no artwork (or it changed and the new one isn't loaded yet).
  void clearArtwork() => setAlbumPalettes(AlbumPalettes.empty);

  /// Picks the light's colours from the colour source, exactly like the Mac.
  void updatePalette() {
    final s = settings;
    // Lumn takes the selected two colours exactly as chosen: 60% primary, 40% secondary.
    if (s.mode == AnimationMode.lumn) {
      switch (s.colorSource) {
        case ColorSource.album:
          if (albumPalette.isEmpty) {
            engine.setPalette(LightEngine.fallbackPalette);
          } else {
            engine.setAlbumPalette(displayPalette);
          }
        case ColorSource.custom:
          engine.setPalette([s.customA, s.customB]);
        default:
          engine.setPalette(s.colorSource.preset ?? LightEngine.fallbackPalette);
      }
      return;
    }
    switch (s.colorSource) {
      case ColorSource.album:
        if (albumPalette.isEmpty) {
          engine.setPalette(Palette.blendable(LightEngine.fallbackPalette, style: s.colorStyle));
        } else {
          engine.setAlbumPalette(displayPalette);
        }
      case ColorSource.custom:
        // Your own colours, lifted just enough to glow without washing deep colours to pastel.
        final cols = [for (final c in [s.customA, s.customB]) Palette.glowing(c, style: s.colorStyle)];
        engine.setPalette(Palette.blendable(cols, style: s.colorStyle));
      default:
        final preset = s.colorSource.preset ?? LightEngine.fallbackPalette;
        engine.setPalette(Palette.blendable(preset, style: s.colorStyle));
    }
  }

  void _settingsChanged() {
    updatePalette();
    final hop = settings.quality.analysisHop;
    if (hop != _hop) {
      _hop = hop;
      // The Mac rebuilds its tap for a new hop, which reconfigures the detector.
      final rate = _sampleRate;
      if (rate != null) detector.configure(sampleRate: rate, hop: hop);
    }
    _applyLatency();
  }

  // MARK: Frames

  /// The light for a frame shown at [displayTime] (seconds, same clock as the PCM timestamps).
  LightFrame frame(double displayTime) => engine.frame(displayTime);

  /// How often frames should be drawn right now (0: nothing moves, stop the ticker).
  double get wantedFrameRate => engine.wantedFrameRate;

  void dispose() {
    settings.removeListener(_settingsChanged);
    _soundStart.close();
  }
}
