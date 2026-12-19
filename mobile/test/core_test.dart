// BeatBorderCore wiring, as the Mac's AppDelegate does it: palette choice per colour source and
// mode, tempo reset on a new track, latency from the output device plus Sync Offset, the analysis
// hop following Quality, and PCM in -> beats -> frames out.

import 'dart:math' as math;
import 'dart:typed_data';

import 'package:beatborder_mobile/core/core.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/synth.dart';

/// Runs an engine with [settings]' look, fed a palette by [setPalette], to rest; returns its ring.
List<Vec3> settledRing(Settings settings, void Function(LightEngine e) setPalette) {
  final s = Settings(MemoryKeyValueStore())
    ..mode = settings.mode
    ..colorStyle = settings.colorStyle;
  final e = LightEngine(settings: s, beatState: BeatState());
  setPalette(e);
  LightFrame f = e.frame(100);
  for (var i = 1; i < 600; i++) {
    f = e.frame(100 + i / 60);
  }
  return f.lut;
}

List<Vec3> coreRing(BeatBorderCore core) {
  LightFrame f = core.frame(100);
  for (var i = 1; i < 600; i++) {
    f = core.frame(100 + i / 60);
  }
  return f.lut;
}

void expectSameRing(List<Vec3> a, List<Vec3> b) {
  expect(a.length, b.length);
  for (var i = 0; i < a.length; i++) {
    expect((a[i] - b[i]).toList().map((v) => v.abs()).reduce(math.max), lessThan(1e-9), reason: 'stop $i');
  }
}

void main() {
  test('palette follows the colour source, style and mode like the Mac', () {
    for (final mode in [AnimationMode.musicSync, AnimationMode.lumn]) {
      for (final style in ColorStyle.values) {
        // Preset.
        var core = BeatBorderCore(settings: Settings(MemoryKeyValueStore())
          ..mode = mode
          ..colorStyle = style
          ..colorSource = ColorSource.ocean);
        final preset = ColorSource.ocean.preset!;
        expectSameRing(coreRing(core), settledRing(core.settings, (e) {
          e.setPalette(mode == AnimationMode.lumn ? preset : Palette.blendable(preset, style: style));
        }));
        // Custom colours.
        core = BeatBorderCore(settings: Settings(MemoryKeyValueStore())
          ..mode = mode
          ..colorStyle = style
          ..colorSource = ColorSource.custom);
        final s = core.settings;
        expectSameRing(coreRing(core), settledRing(core.settings, (e) {
          e.setPalette(mode == AnimationMode.lumn
              ? [s.customA, s.customB]
              : Palette.blendable([for (final c in [s.customA, s.customB]) Palette.glowing(c, style: style)], style: style));
        }));
        // Album without artwork: the fallback palette.
        core = BeatBorderCore(settings: Settings(MemoryKeyValueStore())
          ..mode = mode
          ..colorStyle = style);
        expectSameRing(coreRing(core), settledRing(core.settings, (e) {
          e.setPalette(mode == AnimationMode.lumn
              ? LightEngine.fallbackPalette
              : Palette.blendable(LightEngine.fallbackPalette, style: style));
        }));
      }
    }
  });

  test('album artwork lights the rim, with white-cover accents in True Match', () {
    // A white cover with thin red and blue accents (under 4% colour, so the white keeps its share).
    const w = 64, h = 64;
    final rgba = Uint8List(w * h * 4);
    for (var y = 0; y < h; y++) {
      for (var x = 0; x < w; x++) {
        final o = (y * w + x) * 4;
        final (r, g, b) = x < 1 ? (220, 30, 40) : (y < 1 ? (20, 60, 220) : (250, 250, 250));
        rgba
          ..[o] = r
          ..[o + 1] = g
          ..[o + 2] = b
          ..[o + 3] = 255;
      }
    }
    final settings = Settings(MemoryKeyValueStore())
      ..colorStyle = ColorStyle.trueMatch
      ..whiteCoverAccents = true;
    final core = BeatBorderCore(settings: settings);
    core.setTrack(const NowPlayingTrack(player: 'test', id: '1', isPlaying: true));
    core.setArtwork(rgba, w, h);
    expect(core.albumPalette, isNotEmpty);
    expect(core.displayPalette.every((r) => !r.isWhite), isTrue);
    expectSameRing(coreRing(core), settledRing(settings, (e) => e.setAlbumPalette(core.displayPalette)));
    settings.whiteCoverAccents = false;
    expect(core.displayPalette.any((r) => r.isWhite), isTrue);
    core.setTrack(null);
    expect(core.albumPalettes.isEmpty, isTrue);
  });

  test('PCM in, beats and frames out; latency, hop and track changes', () {
    final settings = Settings(MemoryKeyValueStore())..syncOffset = 40;
    final core = BeatBorderCore(settings: settings);
    var soundStarts = 0;
    core.soundStarted.listen((_) => soundStarts++);
    core.configureAudio(sampleRate: sr);
    core.setOutputLatency(0.1);
    expect(core.detector.latency, closeTo(0.14, 1e-12));
    expect(core.detector.hop, Quality.extreme.analysisHop);
    settings.quality = Quality.low;
    expect(core.detector.hop, Quality.low.analysisHop);
    settings.quality = Quality.extreme;

    final pcm = buildSong('edm128');
    // Stereo interleaved, like most capture APIs.
    final stereo = Float32List(pcm.length * 2);
    for (var i = 0; i < pcm.length; i++) {
      stereo[2 * i] = pcm[i];
      stereo[2 * i + 1] = pcm[i];
    }
    const t0 = 100.0;
    var frames = 0;
    LightFrame? last;
    for (var b = 0; b * 480 < pcm.length; b++) {
      final start = b * 480 * 2;
      final end = math.min(start + 960, stereo.length);
      core.processPcm(Float32List.sublistView(stereo, start, end), channels: 2, bufferStart: t0 + b * 0.01);
      if (b % 2 == 1) {
        last = core.frame(t0 + b * 0.01);
        frames++;
      }
    }
    expect(frames, greaterThan(1000));
    expect(soundStarts, 1);
    final s = core.beatState.snapshot;
    expect(s.kicks.written, inInclusiveRange(48, 56)); // the Mac finds 52 in this song
    expect(s.period, closeTo(60 / 128, 0.01));
    expect(core.engine.hearingMusic, isTrue);
    expect(last!.lut.length, LightEngine.lutSize);
    expect(core.wantedFrameRate, greaterThan(0));

    // A new track forgets the tempo (applied on the next analysis hop).
    core.setTrack(const NowPlayingTrack(player: 'spotify', id: 'next', isPlaying: true));
    core.processPcm(Float32List(1024), channels: 2, bufferStart: 200);
    expect(core.beatState.snapshot.period, 0);
    core.dispose();
  });
}
