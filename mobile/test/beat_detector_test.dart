// The beat detector against the Mac's BeatDetector.swift on synthetic songs
// (test/fixtures/beat.json from tools/swiftdump): the same PCM (rebuilt here by a bit-exact port of
// tools/beatbench/Synth.swift and checked by hash), fed in the same 480-frame buffers with the same
// timestamps, latencies, hops and tempo/phase resets.

import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:beatborder_mobile/core/beat_detector.dart';
import 'package:beatborder_mobile/core/beat_state.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fixtures.dart';
import 'support/synth.dart';

class BeatRun {
  final kicks = <List<double>>[];
  final accents = <List<double>>[];
  final snapshots = <List<double>>[];
  final bands = <List<double>>[];
  final soundStarts = <double>[];
}

BeatRun runDetector(Float32List pcm, {required int hop, required double latency, required List resets,
    required double t0, required int bufferFrames}) {
  final state = BeatState();
  final det = BeatDetector(state);
  final out = BeatRun();
  var now = 0.0;
  det.onSoundStart = () => out.soundStarts.add(now);
  det.configure(sampleRate: sr, hop: hop);
  det.setLatency(latency);
  var seenK = 0, seenA = 0;
  final pending = [for (final r in resets) (num2d((r as List)[0]), r[1] as String)];
  var buffer = 0;
  for (var start = 0; start < pcm.length; start += bufferFrames) {
    final count = math.min(bufferFrames, pcm.length - start);
    final rel = buffer * 0.01;
    while (pending.isNotEmpty && rel >= pending.first.$1) {
      final r = pending.removeAt(0);
      if (r.$2 == 'tempo') {
        det.resetTempo();
      } else {
        det.resetPhase();
      }
    }
    now = rel;
    // The tap's host time of the buffer's first frame, converted to seconds like the Mac.
    final bufferStart = (100000000000 + buffer * 10000000) / 1e9;
    det.processInterleaved(Float32List.sublistView(pcm, start, start + count), channels: 1, bufferStart: bufferStart);
    final s = state.snapshot;
    void drain(EventRing ring, int seen, List<List<double>> into) {
      final fresh = ring.written - seen;
      expect(fresh, lessThanOrEqualTo(ring.count));
      for (var k = fresh; k > 0; k--) {
        final i = (ring.written - k) % ring.count;
        into.add([ring.times[i] - t0, ring.strengths[i]]);
      }
    }

    drain(s.kicks, seenK, out.kicks);
    drain(s.accents, seenA, out.accents);
    seenK = s.kicks.written;
    seenA = s.accents.written;
    buffer += 1;
    if (buffer % 50 == 0) {
      out.snapshots.add([buffer * 0.01, s.period, s.gridTime > 0 ? s.gridTime - t0 : 0, s.tempoConfidence, s.level, s.power,
        s.breath, s.lastSoundTime - t0]);
    }
    if (buffer % 200 == 0) out.bands.add([buffer * 0.01, ...s.bands]);
  }
  return out;
}

void main() {
  final fx = loadFixture('beat.json') as Map<String, dynamic>;
  final t0 = num2d(fx['t0']);
  final bufferFrames = fx['bufferFrames'] as int;
  final pcm = <String, Float32List>{};

  group('synthetic songs', () {
    for (final song in fx['songs'] as List) {
      final name = song['name'] as String;
      test('$name PCM is bit-identical to the Mac synth', () {
        final buf = buildSong(name);
        pcm[name] = buf;
        expect(buf.length, song['samples']);
        if (Platform.isMacOS) {
          expect(fnv1a(buf), song['fnv'], reason: 'FNV-1a of the samples');
        }
      });
    }
  });

  tearDownAll(() {
    // ignore: avoid_print
    print('beat detector max differences: $maxDiff');
  });

  group('detector', () {
    for (final r in fx['runs'] as List) {
      final run = r as Map<String, dynamic>;
      final song = run['song'] as String;
      final hop = run['hop'] as int;
      final latency = num2d(run['latency']);
      test('$song hop $hop latency $latency', () {
        final buf = pcm[song] ??= buildSong(song);
        final got = runDetector(buf, hop: hop, latency: latency, resets: run['resets'] as List, t0: t0,
            bufferFrames: bufferFrames);
        final kicks = [for (final k in run['kicks'] as List) nums(k)];
        final accents = [for (final k in run['accents'] as List) nums(k)];
        // ignore: avoid_print
        print('$song/$hop: kicks ${got.kicks.length} vs ${kicks.length}, accents ${got.accents.length} vs ${accents.length}');
        compareEvents(got.kicks, kicks, '$song/$hop kicks');
        compareEvents(got.accents, accents, '$song/$hop accents');
        expectAllClose(got.soundStarts, nums(run['soundStarts']), 1e-9, 'sound starts');
        final snaps = [for (final s in run['snapshots'] as List) nums(s)];
        expect(got.snapshots.length, snaps.length);
        for (var i = 0; i < snaps.length; i++) {
          compareSnapshot(got.snapshots[i], snaps[i], '$song/$hop snapshot ${snaps[i][0]}');
        }
        final bands = [for (final s in run['bands'] as List) nums(s)];
        for (var i = 0; i < bands.length; i++) {
          for (var b = 1; b < bands[i].length; b++) {
            check(got.bands[i][b], bands[i][b], bandTol, 'band', '$song/$hop band ${b - 1} at ${bands[i][0]}');
          }
        }
      });
    }
  });
}

/// Largest difference seen per quantity (printed at the end).
final maxDiff = <String, double>{};

void check(double got, double want, double tol, String key, String what) {
  final d = (got.isNaN && want.isNaN) ? 0.0 : (got - want).abs();
  if (!(d <= (maxDiff[key] ?? 0))) maxDiff[key] = d;
  expectClose(got, want, tol, what);
}

// Kick and accent times are identical up to double rounding: the kick-band filter and block
// energies they are interpolated from run in Float exactly like the Mac. Strengths, levels and
// bands come from vDSP's FFT and vector sums (whose summation order differs from a plain loop) and
// agree to 1e-4. The tempo period comes from vDSP_dotpr autocorrelations: 1e-7 s; the beat grid
// built on it: 1e-6 s.
const timeTol = 1e-9;
const strengthTol = 1e-4;
const bandTol = 1e-4;

void compareEvents(List<List<double>> got, List<List<double>> want, String what) {
  expect(got.length, want.length, reason: '$what count');
  for (var i = 0; i < want.length; i++) {
    check(got[i][0], want[i][0], timeTol, 'event time', '$what[$i] time');
    check(got[i][1], want[i][1], strengthTol, 'event strength', '$what[$i] strength');
  }
}

void compareSnapshot(List<double> got, List<double> want, String what) {
  check(got[1], want[1], 1e-7, 'period', '$what period');
  check(got[2], want[2], 1e-6, 'grid', '$what grid');
  check(got[3], want[3], 1e-4, 'confidence', '$what confidence');
  check(got[4], want[4], 1e-4, 'level', '$what level');
  check(got[5], want[5], want[5].abs() * 1e-4 + 1e-12, 'power', '$what power');
  check(got[6], want[6], 1e-4, 'breath', '$what breath');
  check(got[7], want[7], timeTol, 'last sound', '$what last sound');
}
