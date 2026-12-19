// The light engine against the Mac's LightEngine.swift: a scripted scene (tools/swiftdump,
// test/fixtures/light.json) with music starting and stopping, palette changes, kicks and accents,
// tempo grids of every confidence, a drop, a pause, NaN inputs, every animation mode, quality,
// Reduce Flashing, the equalizer and moving-lights toggles, a frame-rate cap, the light switched
// off and on, and a long silence until it rests: 3,706 frames, every 4th compared in full, every
// 20th with the spectrum and the palette ring.

import 'package:beatborder_mobile/core/light_engine.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fixtures.dart';
import 'support/light_scene.dart';

void main() {
  final fx = loadFixture('light.json') as Map<String, dynamic>;
  final columns = [for (final c in fx['columns'] as List) c as String];
  final rows = {for (final r in fx['rows'] as List) (r as List)[0] as int: r};
  final detail = {for (final r in fx['detail'] as List) (r as List)[0] as int: r};
  final probes = [for (final p in fx['lutProbe'] as List) p as int];
  final maxDiff = <String, double>{};

  void check(double got, double want, double tol, String key, String what) {
    final d = (got.isNaN && want.isNaN) ? 0.0 : (got - want).abs();
    if (d > (maxDiff[key] ?? 0)) maxDiff[key] = d;
    expectClose(got, want, tol, what);
  }

  test('scripted scene matches the Mac frame for frame', () {
    var compared = 0;
    replayScene(fx['script'] as Map<String, dynamic>, (s) {
      final f = s.frame, e = s.engine;
      final row = rows[s.index];
      if (row != null) {
        compared++;
        final got = <String, Object>{
          'intensity': f.intensity, 'thickness': f.thickness, 'phase': f.phase, 'clock': f.clock, 'pulse': f.pulse,
          'level': f.level, 'travel': f.travel, 'accent': f.accent, 'streaks': f.streaks, 'drop': f.drop,
          'eqAmount': f.eqAmount, 'lumn': f.lumn, 'constellation': f.constellation, 'lutVersion': f.lutVersion,
          'wantedFrameRate': e.wantedFrameRate, 'hearingMusic': e.hearingMusic,
          'balancesAlbumColors': e.balancesAlbumColors,
        };
        for (var c = 1; c < columns.length; c++) {
          final name = columns[c], want = row[c], value = got[name];
          final what = 'frame ${s.index} $name';
          if (want is bool || name == 'lutVersion') {
            expect(value, want, reason: what);
          } else {
            check((value as num).toDouble(), num2d(want), tolerances[name] ?? 1e-4, name, what);
          }
        }
      }
      final d = detail[s.index];
      if (d != null) {
        final eq = nums(d[1]);
        for (var i = 0; i < 24; i++) {
          check(f.eq[i], eq[i], 1e-4, 'eq', 'frame ${s.index} eq[$i]');
        }
        final lut = nums(d[2]);
        for (var p = 0; p < probes.length; p++) {
          final c = f.lut[probes[p]];
          check(c.x, lut[p * 3], lutTol, 'lut', 'frame ${s.index} lut[${probes[p]}].r');
          check(c.y, lut[p * 3 + 1], lutTol, 'lut', 'frame ${s.index} lut[${probes[p]}].g');
          check(c.z, lut[p * 3 + 2], lutTol, 'lut', 'frame ${s.index} lut[${probes[p]}].b');
        }
      }
    });
    expect(compared, rows.length);
    // ignore: avoid_print
    print('light engine max differences: $maxDiff');
  });

  test('frames are independent copies and defaults are sane', () {
    final f = LightFrame();
    final c = f.copy()..eq[0] = 1;
    expect(f.eq[0], 0);
    expect(c.eq[0], 1);
    expect(f.shaderMode, 0);
  });
}

const tolerances = <String, double>{
  'wantedFrameRate': 0,
};
const lutTol = 1e-4;
