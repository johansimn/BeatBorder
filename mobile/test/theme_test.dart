// Theme files against the Mac's Theme.swift (test/fixtures/theme.json from tools/swiftdump): the
// exact bytes JSONEncoder writes, what JSONDecoder accepts, and what `apply` makes of it.

import 'package:beatborder_mobile/core/color_science.dart';
import 'package:beatborder_mobile/core/settings.dart';
import 'package:beatborder_mobile/core/theme.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fixtures.dart';

Map<String, Object> applied(Settings s) => {
      'mode': s.mode.rawValue, 'colorSource': s.colorSource.rawValue, 'colorStyle': s.colorStyle.rawValue,
      'quality': s.quality.rawValue, 'frameRateLimit': s.frameRateLimit.rawValue, 'resolution': s.resolution.rawValue,
      'intensity': s.intensity, 'thickness': s.thickness, 'sensitivity': s.sensitivity, 'syncOffset': s.syncOffset,
      'equalizer': s.equalizer, 'movingLights': s.movingLights, 'reduceFlashing': s.reduceFlashing,
      'whiteCoverAccents': s.whiteCoverAccents, 'customA': s.customA.encodedString,
      'customB': s.customB.encodedString, 'hdr': s.hdr,
    };

void main() {
  final fx = loadFixture('theme.json') as Map<String, dynamic>;

  test('encodes byte for byte like the Mac', () {
    expect(BeatBorderTheme().encode(), fx['defaultEncoded']);
    final s = Settings(MemoryKeyValueStore());
    expect(BeatBorderTheme.fromSettings(s, name: 'My BeatBorder').encode(), fx['fromDefaults']);
    s
      ..mode = AnimationMode.lumn
      ..colorSource = ColorSource.custom
      ..colorStyle = ColorStyle.trueNeutrals
      ..intensity = 1.25
      ..thickness = 140
      ..sensitivity = 0.33
      ..quality = Quality.low
      ..frameRateLimit = FrameRateLimit.fps120
      ..resolution = RenderResolution.k4
      ..equalizer = false
      ..movingLights = false
      ..reduceFlashing = true
      ..whiteCoverAccents = true
      ..syncOffset = -42.5
      ..customA = const BBColor.displayP3(0, 1, 0.2)
      ..customB = BBColor.hex(0x123456)
      ..hdr = true;
    expect(BeatBorderTheme.fromSettings(s, name: 'Night/Drive: "neon" ünïcode').encode(), fx['custom']);
  });

  test('decodes as strictly as the Mac and applies with the same clamps', () {
    for (final c in fx['decode'] as List) {
      final row = c as Map<String, dynamic>;
      final text = row['in'] as String;
      if (row['ok'] != true) {
        expect(() => BeatBorderTheme.decode(text), throwsA(isA<ThemeFormatException>()), reason: text);
        expect(() => BeatBorderTheme.importText(text), throwsA(isA<ThemeImportError>()), reason: text);
        continue;
      }
      final t = BeatBorderTheme.decode(text);
      expect(t.version, row['version'], reason: text);
      expect(t.name, row['name'], reason: text);
      expect(t.encode(), row['reencoded'], reason: text);
      final s = Settings(MemoryKeyValueStore());
      t.apply(s);
      final want = (row['applied'] as Map<String, dynamic>).map((k, v) => MapEntry(k, v is num ? v.toDouble() : v));
      expect(applied(s), want, reason: text);
    }
  });

  test('import checks the version with the Mac\'s messages', () {
    final future = (fx['decode'] as List).firstWhere((r) => r['version'] == 2)['in'] as String;
    expect(
        () => BeatBorderTheme.importText(future),
        throwsA(isA<ThemeImportError>()
            .having((e) => e.title, 'title', 'This theme needs a newer BeatBorder')
            .having((e) => e.message, 'message', 'The file uses theme version 2; this build understands version 1.')));
    expect(BeatBorderTheme.importText(fx['custom'] as String).name, 'Night/Drive: "neon" ünïcode');
  });

  test('file names', () {
    expect(BeatBorderTheme.fileName('Night/Drive: x'), 'Night-Drive- x.beatborder.json');
    expect(BeatBorderTheme.fileName('   '), 'BeatBorder Theme.beatborder.json');
  });
}
