// The magnitude spectrum the Mac gets from vDSP: Hann window (vDSP_HANN_NORM) and
// vDSP_fft_zrip, whose packed output is twice the DFT (so |X[k]| comes out doubled) with the
// Nyquist term dropped from bin 0.

import 'dart:math' as math;
import 'dart:typed_data';

/// Real FFT of a power-of-two size, computed as a half-size complex FFT.
class RealFft {
  RealFft(this.size)
      : assert(size >= 4 && (size & (size - 1)) == 0, 'size must be a power of two'),
        _half = size ~/ 2,
        _re = Float64List(size ~/ 2),
        _im = Float64List(size ~/ 2),
        _cos = Float64List(size ~/ 2),
        _sin = Float64List(size ~/ 2),
        _rev = Int32List(size ~/ 2) {
    for (var k = 0; k < _half; k++) {
      final a = 2 * math.pi * k / size;
      _cos[k] = math.cos(a);
      _sin[k] = math.sin(a);
    }
    var bits = 0;
    while ((1 << bits) < _half) {
      bits++;
    }
    for (var i = 0; i < _half; i++) {
      var r = 0;
      for (var b = 0; b < bits; b++) {
        if ((i >> b) & 1 != 0) r |= 1 << (bits - 1 - b);
      }
      _rev[i] = r;
    }
  }

  final int size;
  final int _half;
  final Float64List _re, _im, _cos, _sin;
  final Int32List _rev;

  /// vDSP_hann_window(..., vDSP_HANN_NORM): sqrt(2/3) * (1 - cos(2 pi i / N)).
  static Float64List hannNorm(int n) {
    final w = Float64List(n);
    final k = math.sqrt(2.0 / 3.0);
    for (var i = 0; i < n; i++) {
      w[i] = k * (1 - math.cos(2 * math.pi * i / n));
    }
    return w;
  }

  /// Writes `size / 2` magnitudes of [frame] (already windowed) into [mags]: bin 0 is |2 * DC|,
  /// bins 1... are 2 * |X[k]|, exactly vDSP_zvabs of vDSP_fft_zrip's output with imag[0] = 0.
  void magnitudes(Float64List frame, Float64List mags) {
    final n = _half;
    // Pack even samples as real, odd samples as imaginary (vDSP_ctoz), bit-reversed.
    for (var i = 0; i < n; i++) {
      final j = _rev[i];
      _re[j] = frame[2 * i];
      _im[j] = frame[2 * i + 1];
    }
    // Iterative radix-2 complex FFT of size n (forward, e^{-i...}). Twiddles of the size-2n table
    // at stride 2 are the size-n twiddles.
    for (var len = 2; len <= n; len <<= 1) {
      final halfLen = len >> 1;
      final step = (n ~/ len) * 2;
      for (var start = 0; start < n; start += len) {
        for (var k = 0; k < halfLen; k++) {
          final c = _cos[k * step], s = _sin[k * step];
          final a = start + k, b = a + halfLen;
          final tr = _re[b] * c + _im[b] * s;
          final ti = _im[b] * c - _re[b] * s;
          _re[b] = _re[a] - tr;
          _im[b] = _im[a] - ti;
          _re[a] += tr;
          _im[a] += ti;
        }
      }
    }
    // Split into the real signal's spectrum: X[k] = (Z[k] + conj Z[n-k]) / 2
    //   - i e^{-2 pi i k / N} (Z[k] - conj Z[n-k]) / 2; doubled like vDSP.
    mags[0] = ((_re[0] + _im[0]) * 2).abs(); // 2 * DC (the Nyquist term is dropped)
    for (var k = 1; k < n; k++) {
      final zr = _re[k], zi = _im[k], wr = _re[n - k], wi = -_im[n - k];
      final er = zr + wr, ei = zi + wi; // Z[k] + conj Z[n-k]
      final or = zr - wr, oi = zi - wi; // Z[k] - conj Z[n-k]
      final c = _cos[k], s = _sin[k];
      // -i * e^{-i a} * (or + i oi) with e^{-i a} = c - i s
      final tr = or * c + oi * s; // real of e^{-ia} * o
      final ti = oi * c - or * s; // imag of e^{-ia} * o
      final xr = er + ti; // er/2*2 + (-i * (tr + i ti)) real = ti
      final xi = ei - tr;
      mags[k] = math.sqrt(xr * xr + xi * xi);
    }
  }
}
