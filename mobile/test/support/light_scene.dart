// Replays tools/swiftdump/LightDump.swift's scripted scene (stored in test/fixtures/light.json)
// into a Dart LightEngine: the same settings changes, palettes, published kicks/accents, tempo
// grids, music windows and NaN inputs, frame for frame. The closed-form detector outputs mirror
// the Swift `scene*` functions.

import 'dart:math' as math;

import 'package:beatborder_mobile/core/beat_state.dart';
import 'package:beatborder_mobile/core/color_science.dart';
import 'package:beatborder_mobile/core/light_engine.dart';
import 'package:beatborder_mobile/core/numerics.dart';
import 'package:beatborder_mobile/core/palette.dart';
import 'package:beatborder_mobile/core/settings.dart';

double sceneLevel(double rel) => f32(0.45 + 0.35 * math.sin(rel * 1.7));
double sceneBreath(double rel) => f32(0.5 + 0.45 * math.sin(rel * 2.3 + 0.4));
double scenePower(double rel, double base) => f32(base * (1 + 0.15 * math.sin(rel * 0.9)));
double sceneBand(double rel, int i) => f32(0.5 + 0.45 * math.sin(rel * (1.1 + 0.23 * i) + i * 0.7));

double _d(Object? v) => (v as num).toDouble();

/// One frame's engine output and the engine state the fixture records.
typedef SceneFrame = ({int index, LightFrame frame, LightEngine engine});

/// Runs the script, calling [onFrame] after every frame.
void replayScene(Map<String, dynamic> script, void Function(SceneFrame) onFrame) {
  final t0 = _d(script['t0']);
  final settings = Settings(MemoryKeyValueStore());
  final beat = BeatState();
  final engine = LightEngine(settings: settings, beatState: beat, conditions: PlatformConditions());

  final kicks = [for (final k in script['kicks'] as List) (_d(k[0]), f32(_d(k[1])), _d(k[2]))];
  final accents = [for (final k in script['accents'] as List) (_d(k[0]), f32(_d(k[1])), _d(k[2]))];
  final tempo = [for (final k in script['tempo'] as List) (_d(k[0]), _d(k[1]), _d(k[2]), _d(k[3]), f32(_d(k[4])))];
  final music = [for (final k in script['music'] as List) (_d(k[0]), _d(k[1]))];
  final power = [for (final k in script['power'] as List) (_d(k[0]), _d(k[1]), _d(k[2]))];
  final nan = [for (final k in script['nan'] as List) (_d(k[0]), _d(k[1]))];
  final changes = [for (final k in script['settings'] as List) (_d(k[0]), k[1] as String, k[2] as String)];
  final palettes = [for (final k in script['palettes'] as List) (_d(k[0]), k[1] as String, k[2] as List)];

  void apply(String key, String value) {
    switch (key) {
      case 'mode':
        settings.mode = AnimationMode.fromRaw(value)!;
      case 'quality':
        settings.quality = Quality.fromRaw(value)!;
      case 'sensitivity':
        settings.sensitivity = double.parse(value);
      case 'intensity':
        settings.intensity = double.parse(value);
      case 'thickness':
        settings.thickness = double.parse(value);
      case 'reduceFlashing':
        settings.reduceFlashing = value == 'true';
      case 'equalizer':
        settings.equalizer = value == 'true';
      case 'movingLights':
        settings.movingLights = value == 'true';
      case 'enabled':
        settings.enabled = value == 'true';
      case 'frameRateLimit':
        settings.frameRateLimit = FrameRateLimit.fromRaw(value)!;
      default:
        throw ArgumentError('unknown setting $key');
    }
  }

  var kickIdx = 0, accentIdx = 0, settingIdx = 0, paletteIdx = 0, index = 0;
  for (final seg in script['frames'] as List) {
    final start = _d(seg[0]), dt = _d(seg[1]), count = seg[2] as int;
    for (var k = 0; k < count; k++) {
      final rel = start + k * dt;
      final t = t0 + rel;
      while (settingIdx < changes.length && changes[settingIdx].$1 <= rel) {
        apply(changes[settingIdx].$2, changes[settingIdx].$3);
        settingIdx++;
      }
      while (paletteIdx < palettes.length && palettes[paletteIdx].$1 <= rel) {
        final p = palettes[paletteIdx];
        final rows = [for (final r in p.$3) [for (final v in r as List) f32(_d(v))]];
        if (p.$2 == 'album') {
          engine.setAlbumPalette(
              [for (final r in rows) PaletteRegion(OKLab(r[0], r[1], r[2]), r[3], isWhite: r[4] > 0.5)]);
        } else {
          engine.setPalette([for (final r in rows) BBColor.displayP3(r[0], r[1], r[2])]);
        }
        paletteIdx++;
      }
      beat.update((b) {
        while (kickIdx < kicks.length && kicks[kickIdx].$3 <= rel) {
          b.kicks.add(t0 + kicks[kickIdx].$1, kicks[kickIdx].$2);
          kickIdx++;
        }
        while (accentIdx < accents.length && accents[accentIdx].$3 <= rel) {
          b.accents.add(t0 + accents[accentIdx].$1, accents[accentIdx].$2);
          accentIdx++;
        }
        final seg = tempo.where((s) => s.$1 <= rel && rel < s.$2).firstOrNull;
        if (seg != null) {
          b.period = seg.$3;
          b.gridTime = t0 + seg.$4;
          b.tempoConfidence = seg.$5;
        } else {
          b.period = 0;
          b.gridTime = 0;
          b.tempoConfidence = 0;
        }
        if (music.any((m) => m.$1 <= rel && rel < m.$2)) {
          final base = power.where((p) => p.$1 <= rel && rel < p.$2).firstOrNull?.$3 ?? 0;
          b.lastSoundTime = t - 0.004;
          b.level = sceneLevel(rel);
          b.breath = sceneBreath(rel);
          b.power = scenePower(rel, base);
          for (var i = 0; i < 24; i++) {
            b.bands[i] = sceneBand(rel, i);
          }
        } else {
          b.level = 0;
          b.breath = 0;
          b.power = 0;
          for (var i = 0; i < 24; i++) {
            b.bands[i] = 0;
          }
        }
        if (nan.any((n) => n.$1 <= rel && rel < n.$2)) {
          b.level = double.nan;
          b.breath = double.infinity;
          b.power = double.nan;
          b.bands[5] = double.nan;
        }
      });
      final f = engine.frame(t);
      onFrame((index: index, frame: f, engine: engine));
      index++;
    }
  }
}
