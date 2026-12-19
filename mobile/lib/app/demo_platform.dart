// Development aids. DemoBeatPlatform: the real platform (display, settings, overlay, permissions), but the music is
// a synthetic drum loop. Build with --dart-define=BEATBORDER_DEMO_BPM=120 to see the light move
// with a beat on an emulator or simulator, where there is no music app or sound to capture.
// Never on in a normal build.

import 'dart:async';
import 'dart:io' show Platform;

import '../platform/platform.dart';

/// Beats per minute of the demo loop; 0 (the default) means a normal build.
const demoBpm = int.fromEnvironment('BEATBORDER_DEMO_BPM');

/// For screenshots without touching the screen: `settings` opens on Settings, `light` on the
/// light with the controls slid away (iOS). Empty in a normal build.
const demoScreen = String.fromEnvironment('BEATBORDER_DEMO_SCREEN');

class DemoBeatPlatform extends MethodChannelBeatBorderPlatform {
  DemoBeatPlatform({this.bpm = 120});

  final int bpm;
  final _synth = FakeBeatBorderPlatform();
  final _pcm = StreamController<PcmChunk>.broadcast();
  final _nowPlaying = StreamController<NowPlayingState>.broadcast();
  final _audio = StreamController<AudioStatus>.broadcast();
  NowPlayingState _np = const NowPlayingState(access: PermissionStatus.granted);
  AudioStatus _status = const AudioStatus();
  int? _offsetNs;
  Future<void>? _started;

  /// The loop runs on the fake's stopwatch; its stamps move onto the real clock by the difference.
  Future<void> _start() => _started ??= () async {
        final real = (await super.clock()).monotonicNs;
        final fake = (await _synth.clock()).monotonicNs;
        _offsetNs = real - fake;
        _synth.pcm.listen((c) => _pcm.add(PcmChunk(
            sampleRate: c.sampleRate, timeNs: c.timeNs + _offsetNs!, frames: c.frames, seq: c.seq, restart: c.restart)));
        // iOS hears music through the microphone; Android captures the player's playback.
        final input = Platform.isIOS ? AudioInput.microphone : AudioInput.playback;
        _synth.audioStatusChanges.listen((s) => _audio.add(_status = AudioStatus(
            status: s.status, input: input, sampleRate: s.sampleRate, chunkFrames: s.chunkFrames, capturing: s.capturing)));
        _synth.nowPlayingChanges.listen((s) {
          final t = s.track;
          _nowPlaying.add(_np = NowPlayingState(
            access: s.access,
            monitoring: s.monitoring,
            running: s.running,
            anythingPlaying: s.anythingPlaying,
            installed: s.installed,
            activePlayer: Platform.isIOS ? PlayerId.music : s.activePlayer,
            preferredPlayer: s.preferredPlayer,
            trackChanged: s.trackChanged,
            track: t == null
                ? null
                : TrackInfo(
                    player: Platform.isIOS ? PlayerId.music : t.player,
                    id: t.id,
                    title: 'Demo Beat',
                    artist: '$bpm BPM',
                    isPlaying: true,
                    duration: t.duration,
                    positionTimeNs: t.positionTimeNs + _offsetNs!,
                  ),
          ));
        });
        _synth.startSyntheticBeat(bpm: bpm.toDouble());
      }();

  @override
  Stream<PcmChunk> get pcm {
    unawaited(_start());
    return _pcm.stream;
  }

  @override
  Future<AudioStatus> configureAudio({int? chunkFrames}) async {
    await _start();
    return _status;
  }

  @override
  Future<AudioStatus> requestAudioAccess() async {
    await _start();
    return _status;
  }

  @override
  Future<AudioStatus> audioStatus() async => _status;

  @override
  Stream<AudioStatus> get audioStatusChanges => _replaying(_audio.stream, () => _status);

  @override
  Future<NowPlayingState> nowPlaying() async {
    unawaited(_start());
    return _np;
  }

  @override
  Stream<NowPlayingState> get nowPlayingChanges => _replaying(_nowPlaying.stream, () => _np);

  /// The loop may start before anyone listens: a new listener first gets the latest value.
  static Stream<T> _replaying<T>(Stream<T> source, T Function() latest) => Stream.multi((c) {
        c.add(latest());
        final sub = source.listen(c.add, onError: c.addError, onDone: c.close);
        c.onCancel = sub.cancel;
      });

  @override
  Future<String> playerCommand(PlayerCommand command, {Duration? position}) async => 'unavailable';
}
