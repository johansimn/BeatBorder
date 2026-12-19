// Settings enums, titles, constants and defaults against the Mac's Settings.swift
// (test/fixtures/settings.json from tools/swiftdump). Strings and numbers must match exactly.

import 'package:beatborder_mobile/core/settings.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fixtures.dart';

void main() {
  final fx = loadFixture('settings.json') as Map<String, dynamic>;
  final enums = fx['enums'] as Map<String, dynamic>;

  test('AnimationMode matches the Mac', () {
    final rows = enums['animationMode'] as List;
    expect(AnimationMode.values.length, rows.length);
    for (var i = 0; i < rows.length; i++) {
      final r = rows[i] as Map<String, dynamic>, m = AnimationMode.values[i];
      expect(m.rawValue, r['raw']);
      expect(m.title, r['title']);
      expect(m.subtitle, r['subtitle']);
      expect(m.needsBeat, r['needsBeat']);
      expect(m.travelSpeed, num2d(r['travelSpeed']));
      expect(m.flowSpeed, num2d(r['flowSpeed']));
      expect(AnimationMode.fromRaw(m.rawValue), m);
    }
  });

  test('ColorStyle, ColorSource, MusicSource, DisplayScope match the Mac', () {
    void check<T>(List<T> values, String key, String Function(T) raw, String Function(T) title,
        [void Function(T, Map<String, dynamic>)? extra]) {
      final rows = enums[key] as List;
      expect(values.length, rows.length, reason: key);
      for (var i = 0; i < rows.length; i++) {
        final r = rows[i] as Map<String, dynamic>;
        expect(raw(values[i]), r['raw'], reason: key);
        expect(title(values[i]), r['title'], reason: key);
        extra?.call(values[i], r);
      }
    }

    check<ColorStyle>(ColorStyle.values, 'colorStyle', (e) => e.rawValue, (e) => e.title,
        (e, r) => expect(e.subtitle, r['subtitle']));
    check<ColorSource>(ColorSource.values, 'colorSource', (e) => e.rawValue, (e) => e.title, (e, r) {
      final preset = r['preset'] as List?;
      expect(e.preset?.map((c) => c.hexString).toList(), preset);
    });
    check<MusicSource>(MusicSource.values, 'musicSource', (e) => e.rawValue, (e) => e.title);
    check<DisplayScope>(DisplayScope.values, 'displayScope', (e) => e.rawValue, (e) => e.title);
  });

  test('Quality, FrameRateLimit and RenderResolution match the Mac', () {
    final q = enums['quality'] as List;
    for (var i = 0; i < q.length; i++) {
      final r = q[i] as Map<String, dynamic>, e = Quality.values[i];
      expect(e.rawValue, r['raw']);
      expect(e.title, r['title']);
      expect(e.musicFrameRate, num2d(r['musicFrameRate']));
      expect(e.analysisHop, r['analysisHop']);
      expect(e.level, num2d(r['level']));
      final scales = nums((enums['qualityRenderScale'] as List)[i]);
      expect([e.renderScale(1), e.renderScale(2), e.renderScale(3)], scales);
    }
    final f = enums['frameRateLimit'] as List;
    expect(FrameRateLimit.values.length, f.length);
    for (var i = 0; i < f.length; i++) {
      final r = f[i] as Map<String, dynamic>, e = FrameRateLimit.values[i];
      expect(e.rawValue, r['raw']);
      expect(e.title, r['title']);
      expect(e.fps, r['fps'] == null ? null : num2d(r['fps']));
    }
    final res = enums['renderResolution'] as List;
    expect(RenderResolution.values.length, res.length);
    for (var i = 0; i < res.length; i++) {
      final r = res[i] as Map<String, dynamic>, e = RenderResolution.values[i];
      expect(e.rawValue, r['raw']);
      expect(e.title, r['title']);
      final size = r['pixelSize'] as List?;
      expect(e.pixelSize == null ? null : [e.pixelSize!.$1, e.pixelSize!.$2], size == null ? null : nums(size));
      expect(e.targetLongEdge, r['targetLongEdge'] == null ? null : num2d(r['targetLongEdge']));
      final expected = nums(r['renderScale']);
      final actual = <double>[];
      for (final (w, h) in [(390.0, 844.0), (1512.0, 982.0), (3840.0, 2160.0)]) {
        for (final backing in [1.0, 2.0, 3.0]) {
          for (final quality in Quality.values) {
            actual.add(e.renderScale(logicalWidth: w, logicalHeight: h, backing: backing, quality: quality));
          }
        }
      }
      expectAllClose(actual, expected, 1e-12, 'renderScale ${e.rawValue}');
    }
  });

  test('defaults match the Mac, and RenderSettings follows the store', () {
    final s = Settings(MemoryKeyValueStore());
    final d = fx['defaults'] as Map<String, dynamic>;
    final actual = <String, Object>{
      'enabled': s.enabled, 'mode': s.mode.rawValue, 'colorSource': s.colorSource.rawValue,
      'colorStyle': s.colorStyle.rawValue, 'whiteCoverAccents': s.whiteCoverAccents, 'intensity': s.intensity,
      'thickness': s.thickness, 'sensitivity': s.sensitivity, 'displays': s.displays.rawValue, 'hdr': s.hdr,
      'customA': s.customA.encodedString, 'customB': s.customB.encodedString, 'miniPlayer': s.miniPlayer,
      'syncOffset': s.syncOffset, 'hideFromCapture': s.hideFromCapture, 'movingLights': s.movingLights,
      'equalizer': s.equalizer, 'showInDock': s.showInDock, 'quality': s.quality.rawValue,
      'frameRateLimit': s.frameRateLimit.rawValue, 'resolution': s.resolution.rawValue,
      'reduceFlashing': s.reduceFlashing, 'musicSource': s.musicSource.rawValue, 'onboardingDone': s.onboardingDone,
    };
    for (final e in d.entries) {
      final v = e.value;
      expect(actual[e.key], v is num ? v.toDouble() : v, reason: e.key);
    }
    final r = fx['renderDefaults'] as Map<String, dynamic>;
    const rs = RenderSettings();
    expect(rs.enabled, r['enabled']);
    expect(rs.mode.rawValue, r['mode']);
    expect(rs.colorStyle.rawValue, r['colorStyle']);
    expect(rs.intensity, num2d(r['intensity']));
    expect(rs.thickness, num2d(r['thickness']));
    expect(rs.sensitivity, num2d(r['sensitivity']));
    expect(rs.quality.rawValue, r['quality']);
    expect(rs.frameRateLimit.rawValue, r['frameRateLimit']);
    expect(rs.resolution.rawValue, r['resolution']);
    expect(rs.equalizer, r['equalizer']);
    expect(rs.movingLights, r['movingLights']);
    expect(rs.reduceFlashing, r['reduceFlashing']);
  });

  test('changes persist, notify and refresh the render snapshot', () async {
    String? saved;
    final store = JsonKeyValueStore(onSave: (j) => saved = j);
    final s = Settings(store);
    var calls = 0, events = 0;
    s.addListener(() => calls++);
    final sub = s.changes.listen((_) => events++);
    s.mode = AnimationMode.lumn;
    s.thickness = 120;
    s.quality = Quality.low;
    expect(calls, 3);
    expect(events, 3);
    expect(s.render.mode, AnimationMode.lumn);
    expect(s.render.thickness, 120);
    expect(s.render.quality, Quality.low);
    expect(saved, '{"mode":"lumn","quality":"low","thickness":120.0}');
    final reloaded = Settings(JsonKeyValueStore(json: saved));
    expect(reloaded.mode, AnimationMode.lumn);
    expect(reloaded.thickness, 120);
    expect(reloaded.hasEarlierPreferences, isTrue);
    expect(Settings(MemoryKeyValueStore()).hasEarlierPreferences, isFalse);
    // Unknown raw values fall back like the Mac's getters.
    final odd = Settings(MemoryKeyValueStore({'mode': 'disco', 'quality': 3, 'customA': 'nope'}));
    expect(odd.mode, AnimationMode.musicSync);
    expect(odd.quality, Quality.extreme);
    expect(odd.customA.hexString, '#FF2D55');
    // A damaged file starts from the defaults.
    expect(Settings(JsonKeyValueStore(json: '{oops')).mode, AnimationMode.musicSync);
    await sub.cancel();
    s.dispose();
  });

  group('phone defaults', () {
    test('phones default to a thinner rim; units, range and stored values stay the Mac\'s', () {
      final mac = Settings(MemoryKeyValueStore());
      expect(mac.thickness, 60.0);
      final phone = Settings(MemoryKeyValueStore(), overrides: Settings.phoneDefaults);
      expect(phone.thickness, Settings.phoneDefaultThickness);
      expect(phone.render.thickness, Settings.phoneDefaultThickness);
      // A saved or imported width wins over the phone default, unchanged.
      final store = MemoryKeyValueStore()..write('thickness', 60.0);
      expect(Settings(store, overrides: Settings.phoneDefaults).thickness, 60.0);
      // Only the width differs from the Mac's registered defaults.
      expect(Settings.phoneDefaults.keys, ['thickness']);
    });

    test('26 pt covers the Mac 60 pt share of the screen on typical phones', () {
      double share(double w, double h, double band) => 1 - (w - 2 * band) * (h - 2 * band) / (w * h);
      final macs = [[1470.0, 956.0], [1512.0, 982.0], [1710.0, 1112.0], [1728.0, 1117.0]];
      final macShare = macs.map((m) => share(m[0], m[1], 60)).reduce((a, b) => a + b) / macs.length;
      for (final p in [[393.0, 852.0], [402.0, 874.0], [412.0, 923.0]]) {
        expect(share(p[0], p[1], Settings.phoneDefaultThickness), closeTo(macShare, 0.012));
      }
    });
  });
}
