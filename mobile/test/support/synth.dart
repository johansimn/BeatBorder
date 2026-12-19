// Port of tools/beatbench/Synth.swift (the beat benchmark's synthetic songs), reproducing Swift's
// Float and Double arithmetic operation by operation so the PCM is bit-identical to what the Mac's
// BeatDetector heard in tools/swiftdump (the beat test checks an FNV-1a hash of the samples first).
// Double sin/exp come from the platform's libm, so bit-identity holds on macOS (same libm).

import 'dart:math' as math;
import 'dart:typed_data';

import 'package:beatborder_mobile/core/numerics.dart';

const double sr = 48000.0;

/// Deterministic noise (Swift's RNG: 64-bit LCG, 20 bits of output).
class Rng {
  Rng(this.s);

  int s;

  double next() {
    s = s * 6364136223846793005 + 1442695040888963407; // wraps mod 2^64 like &* and &+
    return ((s >>> 11) & 0xFFFFF) / 524288 - 1;
  }
}

/// Swift `UInt64(x)` for the non-negative seeds used here.
int _u64(double x) => x.truncate();

class Mixer {
  Mixer(double seconds) : buf = Float32List((seconds * sr).truncate());

  final Float32List buf;
  final Rng rng = Rng(12345);

  void add(double t, double Function(double) gen, double length) {
    final i0 = (t * sr).truncate();
    final n = (length * sr).truncate();
    for (var i = 0; i < n; i++) {
      final j = i0 + i;
      if (j < 0) continue;
      if (j >= buf.length) break;
      buf[j] = buf[j] + gen(i / sr); // Float32List stores round to Float like `buf[j] += x`
    }
  }

  void kick(double t, {double amp = 0.9, double decay = 0.28, double f0 = 50, double sweep = 110, double click = 0.25}) {
    final ampF = f32(amp), clickF = f32(click);
    var phase = 0.0;
    final r = Rng(_u64(t * 1000) + 7);
    var last = 0.0;
    add(t, (x) {
      final f = f0 + sweep * math.exp(-x / 0.03);
      phase += 2 * math.pi * f / sr;
      final env = f32(math.min(x / 0.001, 1) * math.exp(-x / decay));
      final n = r.next();
      final hp = f32(n - last);
      last = n;
      return f32(ampF * f32(f32(env * f32(math.sin(phase))) + f32(f32(clickF * hp) * f32(math.exp(-x / 0.003)))));
    }, decay * 5);
  }

  void k808(double t, {double amp = 0.9}) => kick(t, amp: amp, decay: 0.7, f0: 48, sweep: 70, click: 0.1);

  void snare(double t, {double amp = 0.5}) {
    final ampF = f32(amp), k08 = f32(0.8);
    final r = Rng(_u64(t * 1000) + 99);
    add(t, (x) {
      final noise = f32(f32(k08 * r.next()) * f32(math.exp(-x / 0.12)));
      final tone = f32(0.5 * f32(math.sin(2 * math.pi * 185 * x) * math.exp(-x / 0.07)));
      return f32(ampF * f32(noise + tone));
    }, 0.6);
  }

  void hat(double t, {double amp = 0.12}) {
    final ampF = f32(amp);
    final r = Rng(_u64(t * 10000) + 3);
    var last = 0.0;
    add(t, (x) {
      final n = r.next();
      final hp = f32(n - last);
      last = n;
      return f32(f32(ampF * hp) * f32(math.exp(-x / 0.03)));
    }, 0.15);
  }

  /// Low-passed saw bass note.
  void bass(double t, {required double freq, required double length, double amp = 0.35}) {
    final ampF = f32(amp);
    var y = 0.0;
    final a = f32(1 - math.exp(-2 * math.pi * 500 / sr));
    add(t, (x) {
      final saw = f32(2 * (x * freq - (x * freq + 0.5).floorToDouble()));
      y = f32(y + f32(f32(saw - y) * a));
      final env = f32(math.min(x / 0.008, 1) * (x > length - 0.02 ? math.max((length - x) / 0.02, 0) : 1));
      return f32(f32(ampF * y) * env);
    }, length);
  }

  void pad(double from, double to, {List<double> freqs = const [220, 277.2, 329.6], double amp = 0.05}) {
    final ampF = f32(amp);
    var y = 0.0;
    final a = f32(1 - math.exp(-2 * math.pi * 1200 / sr));
    add(from, (x) {
      var s = 0.0;
      for (final f in freqs) {
        s += 2 * (x * f - (x * f + 0.5).floorToDouble()) + 2 * (x * f * 1.004 - (x * f * 1.004 + 0.5).floorToDouble());
      }
      y = f32(y + f32(f32(f32(s) - y) * a));
      final env = f32(math.min(x / 0.5, 1) * math.min((to - from - x) / 0.5, 1));
      return f32(f32(ampF * y) * math.max(env, 0));
    }, to - from);
  }

  /// Karplus-Strong pluck.
  void pluck(double t, {required double freq, double amp = 0.3, double decay = 0.996}) {
    final ampF = f32(amp), decayHalf = f32(f32(decay) * 0.5);
    final n = math.max(2, (sr / freq).truncate());
    final line = Float64List(n);
    for (var i = 0; i < n; i++) {
      line[i] = rng.next();
    }
    var idx = 0;
    add(t, (_) {
      final a = line[idx], b = line[(idx + 1) % n];
      line[idx] = f32(decayHalf * f32(a + b));
      idx = (idx + 1) % n;
      return f32(ampF * a);
    }, 1.5);
  }

  void strum(double t, List<double> chord, {double amp = 0.25}) {
    for (var i = 0; i < chord.length; i++) {
      pluck(t + i * 0.008, freq: chord[i], amp: amp);
    }
  }
}

/// Generic drum-pattern song (`makeSong`); pattern positions are in beats within a 4-beat bar.
/// Returns the kick times.
List<double> makeSong(Mixer m,
    {required double bpm,
    required double seconds,
    double start = 0,
    required List<double> kicks,
    required List<double> snares,
    required List<double> hats,
    List<(double, double, double)> bassNotes = const [],
    double swing = 0,
    double jitter = 0,
    double beatOffset = 0}) {
  final out = <double>[];
  final p = 60 / bpm;
  final r = Rng(_u64(bpm * 10));
  final bars = (seconds / (4 * p)).truncate() + 1;
  for (var bar = 0; bar < bars; bar++) {
    final b0 = start + ((bar * 4) - beatOffset) * p;
    double at(double beat) {
      var x = beat;
      if (swing > 0 && (beat * 2).remainder(2) == 1) x += swing;
      return b0 + x * p + jitter * r.next();
    }

    bool inside(double t) => t >= start && t < start + seconds;
    for (final k in kicks) {
      final t = at(k);
      if (inside(t)) {
        m.kick(t);
        out.add(t);
      }
    }
    for (final s in snares) {
      final t = at(s);
      if (inside(t)) m.snare(t);
    }
    for (final h in hats) {
      final t = at(h);
      if (inside(t)) m.hat(t);
    }
    for (final (pos, f, len) in bassNotes) {
      final t = at(pos);
      if (inside(t)) m.bass(t, freq: f, length: len * p);
    }
  }
  return out;
}

const _edmBass = [(0.5, 55.0, 0.4), (1.5, 55.0, 0.4), (2.5, 65.4, 0.4), (3.5, 49.0, 0.4)];

/// The songs of tools/swiftdump/BeatDump.swift.
Float32List buildSong(String name) {
  switch (name) {
    case 'edm128':
      final m = Mixer(24);
      makeSong(m, bpm: 128, seconds: 24, kicks: [0, 1, 2, 3], snares: [1, 3], hats: [0.5, 1.5, 2.5, 3.5], bassNotes: _edmBass);
      m.pad(0, 24);
      return m.buf;
    case 'hiphop90':
      final m = Mixer(24);
      makeSong(m,
          bpm: 90,
          seconds: 24,
          kicks: [0, 1.75, 2.5],
          snares: [1, 3],
          hats: [0, 0.5, 1, 1.5, 2, 2.5, 3, 3.5],
          bassNotes: [(0, 55, 1.5), (2.5, 49, 1.2)],
          swing: 0.08);
      m.pad(0, 24, freqs: [174.6, 220, 261.6]);
      return m.buf;
    case 'pauseResume124':
      final m = Mixer(26);
      makeSong(m, bpm: 124, seconds: 15, kicks: [0, 1, 2, 3], snares: [1, 3], hats: [0.5, 1.5, 2.5, 3.5], bassNotes: _edmBass);
      makeSong(m,
          bpm: 124,
          seconds: 26 - 16.21,
          start: 16.21,
          kicks: [0, 1, 2, 3],
          snares: [1, 3],
          hats: [0.5, 1.5, 2.5, 3.5],
          bassNotes: _edmBass,
          beatOffset: (15 / (60 / 124)).remainder(4));
      return m.buf;
    case 'breakdown126':
      final m = Mixer(32);
      makeSong(m, bpm: 126, seconds: 16, kicks: [0, 1, 2, 3], snares: [1, 3], hats: [0.5, 1.5, 2.5, 3.5]);
      m.pad(0, 32, amp: 0.06);
      const p = 60.0 / 126;
      var b = 16.0;
      while (b < 24) {
        m.bass(b, freq: 55, length: 2 * p, amp: 0.3);
        b += 2 * p;
      }
      final off = (24 / p).remainder(4);
      makeSong(m,
          bpm: 126,
          seconds: 8,
          start: 24,
          kicks: [0, 1, 2, 3],
          snares: [1, 3],
          hats: [0.5, 1.5, 2.5, 3.5],
          beatOffset: off - 4 * (off / 4).floorToDouble());
      return m.buf;
    case 'acoustic80':
      final m = Mixer(16);
      const p = 60.0 / 80;
      var b = 0.0;
      while (b < 16) {
        m.strum(b, [82.4, 123.5, 164.8, 207.7, 246.9, 329.6], amp: 0.22);
        m.strum(b + p / 2, [164.8, 207.7, 246.9, 329.6], amp: 0.1);
        b += p;
      }
      return m.buf;
    case 'songChange':
      final m = Mixer(24);
      makeSong(m, bpm: 128, seconds: 12, kicks: [0, 1, 2, 3], snares: [1, 3], hats: [0.5, 1.5, 2.5, 3.5], bassNotes: _edmBass);
      makeSong(m,
          bpm: 100,
          seconds: 11.5,
          start: 12.5,
          kicks: [0, 1.5, 2],
          snares: [1, 3],
          hats: [0.5, 1.5, 2.5, 3.5],
          bassNotes: [(0, 55, 0.45), (2, 73.4, 0.45)]);
      m.pad(0, 24, freqs: [261.6, 329.6, 392]);
      return m.buf;
  }
  throw ArgumentError('unknown song $name');
}

/// FNV-1a 64 over the samples' little-endian bit patterns, as hex.
String fnv1a(Float32List samples) {
  final bytes = samples.buffer.asUint8List(samples.offsetInBytes, samples.lengthInBytes);
  var h = 0xcbf29ce484222325;
  for (final b in bytes) {
    h ^= b;
    h *= 0x100000001b3;
  }
  final hi = h >>> 32, lo = h & 0xFFFFFFFF;
  return hi == 0 ? lo.toRadixString(16) : '${hi.toRadixString(16)}${lo.toRadixString(16).padLeft(8, '0')}';
}
