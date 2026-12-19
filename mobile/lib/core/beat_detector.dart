// Port of Sources/BeatDetector.swift, line for line: realtime kick tracker publishing beats,
// accents, loudness, breathing, a 24-band spectrum and a tempo grid into a BeatState.
//
// Onset strength is positive spectral flux over the kick band only (40-150 Hz), log-compressed
// relative to the band's recent peak. A beat fires on the rising edge through an adaptive threshold
// `max(median + k*MAD over ~1 s, floor * recent flux peak)`. Off-beat bass notes are softened by
// comparing kick-band flux with low-mid (150-600 Hz) flux, and a kick only counts when the kick band
// actually carries energy. Each kick is stamped at its true start, found in the time domain
// (low-passed energy in 64-sample blocks). A tempo tracker (autocorrelation of ~6 s of onset
// strength, then a comb for the phase) publishes the beat grid.
//
// Feed it PCM with [BeatDetector.processInterleaved] (or planar/Int16 variants). `bufferStart` is
// the time of the buffer's first frame on the clock the display frame times use, in seconds.

import 'dart:math' as math;
import 'dart:typed_data';

import 'beat_state.dart';
import 'fft.dart';
import 'numerics.dart';

class _Range {
  const _Range(this.lo, this.hi);

  final int lo, hi; // inclusive
  int get count => hi - lo + 1;
}

class BeatDetector {
  BeatDetector(this.state)
      : _window = RealFft.hannNorm(_fftSize),
        _fft = RealFft(_fftSize);

  /// Where beats, levels and the spectrum are published.
  final BeatState state;

  static const _fftSize = 2048;
  static const bandCount = 24;

  final Float64List _window;
  final RealFft _fft;
  final Float64List _ring = Float64List(_fftSize);
  int _ringWrite = 0;
  int _pending = 0;
  final Float64List _frame = Float64List(_fftSize);
  final Float64List _mags = Float64List(_fftSize ~/ 2);
  Float64List _prevKick = Float64List(64);
  Float64List _prevMid = Float64List(64);
  Float64List _prevMidSelf = Float64List(64);
  int _fluxLag = 1; // hops between the spectra that flux compares
  int _lagSlot = 0;

  int _hop = 512;
  double _sampleRate = 48000;
  double _hopSeconds = 512.0 / 48000;
  _Range _kickBins = const _Range(2, 6);
  _Range _midBins = const _Range(7, 26);
  _Range _highBins = const _Range(64, 341);
  _Range _fullBins = const _Range(2, 64);

  Float64List _history = Float64List(128);
  Float64List _accentHistory = Float64List(128);
  Float64List _prevHigh = Float64List(512);
  double _highPeak = 1e-6;
  double _accentPeak = 1e-6;
  double _prevAccent = 0;
  double _lastAccent = -10;
  int _historyCount = 0;
  int _historyIndex = 0;
  Float64List _scratch = Float64List(128);

  double _kickPeak = 1e-6;
  double _kickRef = 1e-9; // the song's kick level (slow), for the absolute gate
  double _midPeak = 1e-6;
  double _fluxPeak = 1e-6;
  double _fluxRef = 1e-6;
  static const _refShare = 0.22;
  double _kickRatioRef = 4.0;
  double _prevFlux = 0;
  double _lastBeat = -10;
  double _onsetWindowEnd = 0;
  double _onsetBestEnergyShare = 0;
  double _onsetHighFlux = 0;
  double _loudPeak = 1e-4;
  double _bassAverage = 0;
  double _breath = 0;
  bool _gateOpen = false;
  double _silentSince = 0;
  static const _intMax = 0x7FFFFFFFFFFFFFFF;
  int _hopsSinceOpen = _intMax; // sounding hops since the silence gate last opened

  // Detection settings. Fixed: "Beat Punch" only changes how hard the light hits.
  static const _kMAD = 2.24;
  static const _floorShare = 0.55;
  static const _ratioGate = 1.13;
  static const _refractory = 0.182;
  static const _accentMAD = 2.64;
  static const _accentFloor = 0.49;

  // Onset timing: kick-band (low-passed) energy in 64-sample blocks, newest last.
  static const _blockSize = 64;
  Float64List _blockEnergy = Float64List(128);
  int _blockWrite = 0;
  double _blockAcc = 0;
  int _blockFill = 0;
  double _lpB0 = 0, _lpB1 = 0, _lpB2 = 0, _lpA1 = 0, _lpA2 = 0;
  double _lpX1 = 0, _lpX2 = 0, _lpY1 = 0, _lpY2 = 0;

  /// Typical time from a kick's start to its detection.
  double _detectionLag = 0.016;

  // Spectrum bands for the equalizer edges.
  List<_Range> _bandRanges = const [];
  final Float64List _bandPeak = Float64List(bandCount)..fillRange(0, bandCount, 1e-6);
  final Float64List _bandValue = Float64List(bandCount);
  final Float64List _bandFloor = Float64List(bandCount)..fillRange(0, bandCount, 0.06);

  // Everything continuous is delayed by the output latency, like the beats are stamped. 3 s.
  static const _maxDelaySeconds = 3.0;
  int _delayFrames = 1;
  Float64List _bandHistory = Float64List(bandCount);
  Float64List _levelHistory = Float64List(1);
  Float64List _powerHistory = Float64List(1);
  Float64List _breathHistory = Float64List(1);
  Float64List _confidenceHistory = Float64List(1);
  List<bool> _soundHistory = [false];
  int _historyWrite = 0;

  // Tempo tracking: onset strength per hop over ~6 s, and the grid derived from it.
  Float64List _env = Float64List(2048);
  int _envLength = 560;
  int _envWrite = 0;
  int _envFilled = 0;
  Float64List _envScratch = Float64List(2048);
  Float64List _acfInput = Float64List(2048);
  Float64List _combProfile = Float64List(512);
  Float64List _acf = Float64List(512);
  int _hopsSinceTempo = 0;
  double _period = 0; // seconds per beat, 0 while unknown
  double _confidence = 0;
  double _gridTime = 0; // tap time of a beat on the grid (kick-start timeline)
  double _pendingPeriod = 0;
  int _pendingVotes = 0;
  int _stableEstimates = 0;
  double _offGridPhase = 0;
  int _offGridRun = 0;

  double _latency = 0;
  bool _tempoResetRequested = false;
  bool _phaseResetRequested = false;

  /// Called when sound returns after at least a second of silence (or the first time).
  void Function()? onSoundStart;

  /// Forget the current tempo (a new song started). Applied at the next analysis hop.
  void resetTempo() => _tempoResetRequested = true;

  /// Keep the tempo but re-learn where the beat falls (a seek, or playback resumed).
  void resetPhase() => _phaseResetRequested = true;

  /// Seconds between capture and the listener hearing it (output latency plus the user's sync
  /// offset). Beats are stamped this far in the future.
  void setLatency(double seconds) => _latency = seconds;

  double get latency => _latency;

  double get sampleRate => _sampleRate;
  int get hop => _hop;

  /// Call before audio starts flowing. A 256-sample hop halves detection latency at twice the
  /// (still tiny) CPU cost; Quality.analysisHop picks it.
  void configure({required double sampleRate, int hop = 512}) {
    _sampleRate = sampleRate > 0 ? sampleRate : 48000;
    _hop = hop;
    _hopSeconds = hop / _sampleRate;
    final binHz = _sampleRate / _fftSize;
    int bin(double hz) => math.max(1, math.min(_fftSize ~/ 2 - 1, (hz / binHz).round()));
    _kickBins = _Range(bin(40), math.max(bin(40) + 1, bin(150)));
    _midBins = _Range(_kickBins.hi + 1, math.max(_kickBins.hi + 2, bin(600)));
    _highBins = _Range(bin(1500), math.max(bin(1500) + 1, bin(8000)));
    _fullBins = _Range(bin(40), math.max(bin(40) + 2, bin(1500)));
    // 24 log-spaced bands from 40 Hz to 14 kHz, each at least one FFT bin wide.
    _bandRanges = List.generate(bandCount, (i) {
      final f0 = 40 * math.pow(14000.0 / 40, i / bandCount);
      final f1 = 40 * math.pow(14000.0 / 40, (i + 1) / bandCount);
      final lo = bin(f0.toDouble());
      return _Range(lo, math.max(lo, bin(f1.toDouble()) - 1));
    });
    for (var i = 0; i < bandCount; i++) {
      _bandPeak[i] = 1e-6;
      _bandValue[i] = 0;
      // Music's spectrum falls ~5 dB per octave, so the noise floor slopes down with frequency.
      final centre = 40 * math.pow(14000.0 / 40, (i + 0.5) / bandCount);
      _bandFloor[i] = f32(0.06 * math.min(1, 500 / centre));
    }
    _delayFrames = (_maxDelaySeconds / _hopSeconds).ceil() + 1;
    _bandHistory = Float64List(_delayFrames * bandCount);
    _levelHistory = Float64List(_delayFrames);
    _powerHistory = Float64List(_delayFrames);
    _breathHistory = Float64List(_delayFrames);
    _confidenceHistory = Float64List(_delayFrames);
    _soundHistory = List.filled(_delayFrames, false);
    _historyWrite = 0;
    // Tempo buffers sized for this rate: ~6 s of onsets, lags up to 1 s (and four times that).
    final envCount = (6.0 / _hopSeconds).ceil() + 1;
    _env = Float64List(envCount);
    _envScratch = Float64List(envCount);
    _acfInput = Float64List(envCount);
    _combProfile = Float64List((1.05 / _hopSeconds).ceil() + 2);
    _acf = Float64List(4 * (1.0 / _hopSeconds).ceil() + 8);
    _bassAverage = 0;
    _breath = 0;
    _loudPeak = 1e-4;
    final historyLength = math.min(math.max((1.0 / _hopSeconds).truncate(), 16), 256);
    _history = Float64List(historyLength);
    _accentHistory = Float64List(historyLength);
    _scratch = Float64List(historyLength);
    // Flux compares each spectrum with the one ~10.7 ms earlier whatever the hop.
    _fluxLag = math.max(1, (0.0107 * _sampleRate / hop).round());
    _lagSlot = 0;
    _prevHigh = Float64List(_highBins.count * _fluxLag);
    _highPeak = 1e-6;
    _accentPeak = 1e-6;
    _prevAccent = 0;
    _prevKick = Float64List(_kickBins.count * _fluxLag);
    _prevMid = Float64List(_midBins.count * _fluxLag);
    _prevMidSelf = Float64List(_midBins.count * _fluxLag);
    _historyCount = 0;
    _historyIndex = 0;
    _ringWrite = 0;
    _pending = 0;
    _kickPeak = 1e-6;
    _midPeak = 1e-6;
    _fluxPeak = 1e-6;
    _fluxRef = 1e-6;
    _kickRef = 1e-9;
    _prevFlux = 0;
    _gateOpen = false;
    _silentSince = 0;
    _hopsSinceOpen = _intMax;
    _envLength = math.min((6.0 / _hopSeconds).truncate(), _env.length);
    _envWrite = 0;
    _envFilled = 0;
    _hopsSinceTempo = 0;
    _period = 0;
    _confidence = 0;
    _gridTime = 0;
    _pendingPeriod = 0;
    _pendingVotes = 0;
    _offGridRun = 0;

    // Onset blocks: ~170 ms of history; 2nd-order Butterworth low-pass at 160 Hz (RBJ).
    _blockEnergy = Float64List(math.max(64, ((0.17 * _sampleRate) / _blockSize).truncate()));
    _blockWrite = 0;
    _blockAcc = 0;
    _blockFill = 0;
    final w0 = 2 * math.pi * 160 / _sampleRate;
    final alpha = math.sin(w0) / (2 * 0.7071);
    final a0 = 1 + alpha;
    _lpB0 = f32((1 - math.cos(w0)) / 2 / a0);
    _lpB1 = f32((1 - math.cos(w0)) / a0);
    _lpB2 = _lpB0;
    _lpA1 = f32(-2 * math.cos(w0) / a0);
    _lpA2 = f32((1 - alpha) / a0);
    _lpX1 = 0;
    _lpX2 = 0;
    _lpY1 = 0;
    _lpY2 = 0;
    _detectionLag = 0.5 * _hopSeconds + 0.012;
  }

  /// Feeds one buffer of interleaved float samples (any channel count; mixed to mono).
  void processInterleaved(Float32List samples, {int channels = 1, required double bufferStart}) {
    final ch = math.max(channels, 1);
    final frames = samples.length ~/ ch;
    final scale = f32(1 / ch);
    for (var i = 0; i < frames; i++) {
      double s = 0;
      for (var c = 0; c < ch; c++) {
        s = f32(s + samples[i * ch + c]);
      }
      _push(f32(s * scale), bufferStart, i);
    }
  }

  /// Feeds one buffer of planar float samples (one list per channel; mixed to mono).
  void processPlanar(List<Float32List> planes, {required double bufferStart}) {
    if (planes.isEmpty) return;
    final frames = planes.first.length;
    final scale = f32(1 / planes.length);
    for (var i = 0; i < frames; i++) {
      double s = 0;
      for (final p in planes) {
        if (i < p.length) s = f32(s + p[i]);
      }
      _push(f32(s * scale), bufferStart, i);
    }
  }

  /// Feeds 16-bit interleaved PCM (as Android's AudioRecord and most capture APIs deliver it).
  void processInt16Interleaved(Int16List samples, {int channels = 1, required double bufferStart}) {
    final ch = math.max(channels, 1);
    final frames = samples.length ~/ ch;
    final scale = f32(1 / ch);
    for (var i = 0; i < frames; i++) {
      double s = 0;
      for (var c = 0; c < ch; c++) {
        s = f32(s + samples[i * ch + c] / 32768.0);
      }
      _push(f32(s * scale), bufferStart, i);
    }
  }

  void _push(double sample, double bufferStart, int index) {
    final x = sample.isFinite ? sample : 0.0; // one bad sample must never poison the analysis
    _ring[_ringWrite] = x;
    _ringWrite = (_ringWrite + 1) & (_fftSize - 1);

    // Kick-band energy envelope for onset timing. In Float step for step like the Mac: the kick's
    // start is interpolated from these energies, so kick times come out identical.
    final y = f32(f32(f32(f32(f32(_lpB0 * x) + f32(_lpB1 * _lpX1)) + f32(_lpB2 * _lpX2)) - f32(_lpA1 * _lpY1)) -
        f32(_lpA2 * _lpY2));
    _lpX2 = _lpX1;
    _lpX1 = x;
    _lpY2 = _lpY1;
    _lpY1 = y.isFinite && y.abs() < 1e6 ? y : 0;
    _blockAcc = f32(_blockAcc + f32(_lpY1 * _lpY1));
    _blockFill += 1;
    if (_blockFill == _blockSize) {
      _blockEnergy[_blockWrite] = _blockAcc;
      _blockWrite = _blockWrite + 1 == _blockEnergy.length ? 0 : _blockWrite + 1;
      _blockAcc = 0;
      _blockFill = 0;
    }

    _pending += 1;
    if (_pending >= _hop) {
      _pending = 0;
      _analyse(bufferStart + (index + 1) / _sampleRate);
    }
  }

  double _e(int back) {
    final n = _blockEnergy.length;
    return _blockEnergy[(_blockWrite - 1 - back + 2 * n) % n];
  }

  /// The true start of the kick that was just detected at [time] (the end of the newest hop):
  /// where the kick band's energy first rises through 10% of its way from the floor before the hit
  /// to the hit's peak. Falls back to the typical detection lag when there's no clear rise.
  static final double _f1e9 = f32(1e-9), _f01 = f32(0.1);

  double _kickStart(double time) {
    final n = _blockEnergy.length;
    final blockSeconds = _blockSize / _sampleRate;
    // Hops are multiples of the block size, so the newest complete block ends exactly at `time`.
    final lookback = math.min((0.05 / blockSeconds).truncate(), n - 1); // the peak is in the last 50 ms
    final floorSpan = math.min((0.06 / blockSeconds).truncate(), n - lookback - 1);
    var peakBack = 0;
    double peak = 0;
    for (var b = 0; b < lookback; b++) {
      if (_e(b) > peak) {
        peak = _e(b);
        peakBack = b;
      }
    }
    var floor = double.maxFinite;
    for (var b = peakBack; b < peakBack + floorSpan; b++) {
      floor = math.min(floor, _e(b));
    }
    final fallback = time - _detectionLag;
    if (!(peak > f32(2.5 * floor) && peak > _f1e9)) return fallback;
    final threshold = f32(floor + f32(_f01 * f32(peak - floor)));
    // Walk back from the peak to the earliest block above the threshold. A low note's energy dips
    // twice per cycle (1-2 blocks), so only a gap of more than 3 blocks counts as "before the hit".
    var b = peakBack;
    var k = peakBack + 1;
    while (k < peakBack + floorSpan && k - b <= 3) {
      if (_e(k) > threshold) b = k;
      k += 1;
    }
    // Block `b` is the first above the threshold; interpolate where in the step from `b + 1` it crossed.
    final above = _e(b), below = _e(b + 1);
    final frac = above > below ? f32(f32(threshold - below) / f32(above - below)) : 0.0;
    // Block b spans [time - (b+1)*blk, time - b*blk]: take its start and move later by the crossing.
    final start = time - (b + 1) * blockSeconds + frac * blockSeconds - 0.0015;
    if (!(start <= time && time - start < 0.08)) return fallback;
    _detectionLag += 0.1 * ((time - start) - _detectionLag);
    return start;
  }

  void _analyse(double time) {
    if (_tempoResetRequested) {
      _tempoResetRequested = false;
      _envFilled = 0;
      _period = 0;
      _confidence = 0;
      _gridTime = 0;
      _pendingVotes = 0;
      _offGridRun = 0;
      _stableEstimates = 0;
      // Auto-calibrate every feature cleanly for the new song.
      _kickPeak = 1e-6;
      _fluxPeak = 1e-6;
      _fluxRef = 1e-6;
      _kickRef = 1e-9;
      _midPeak = 1e-6;
      _kickRatioRef = 4.0;
      _highPeak = 1e-6;
      _accentPeak = 1e-6;
      _loudPeak = 1e-4;
      _bassAverage = 0;
      _breath = 0;
      _prevFlux = 0;
      _prevAccent = 0;
      _historyCount = 0;
      _historyIndex = 0;
      _lastBeat = -10;
      _lastAccent = -10;
      for (var i = 0; i < bandCount; i++) {
        _bandPeak[i] = 1e-6;
        _bandValue[i] = 0;
      }
    }
    if (_phaseResetRequested) {
      _phaseResetRequested = false;
      _forgetPhase();
    }

    const n = _fftSize;
    // Unroll the ring so the newest sample is last.
    final tail = n - _ringWrite;
    for (var i = 0; i < tail; i++) {
      _frame[i] = _ring[_ringWrite + i];
    }
    for (var i = 0; i < _ringWrite; i++) {
      _frame[tail + i] = _ring[i];
    }

    // Loudness of the newest hop, in dBFS, through a silence gate with hysteresis.
    double sumSq = 0;
    for (var i = n - _hop; i < n; i++) {
      sumSq += _frame[i] * _frame[i];
    }
    final rms = math.sqrt(sumSq / _hop);
    final db = 20 * math.log(math.max(rms, 1e-9)) / math.ln10;
    if (_gateOpen && db < -60) {
      _gateOpen = false;
      _silentSince = time;
    } else if (!_gateOpen && db > -50) {
      _gateOpen = true;
      _hopsSinceOpen = 0;
      // Back from a pause (or a gap in the track): the beat can land anywhere now.
      if (_silentSince > 0 && time - _silentSince >= 0.25) _forgetPhase();
      if (_silentSince == 0 || time - _silentSince >= 1.0) onSoundStart?.call();
    }

    if (!_gateOpen) {
      // Silence still counts as time passing for the tempo tracker.
      _env[_envWrite] = 0;
      _envWrite = (_envWrite + 1) % _envLength;
      _envFilled = math.min(_envFilled + 1, _envLength);
      _prevFlux = 0;
      _prevAccent = 0;
      _publish(time, 0, 0, null, null, false);
      return;
    }

    for (var i = 0; i < n; i++) {
      _frame[i] *= _window[i];
    }
    _fft.magnitudes(_frame, _mags);
    final mags = _mags;

    final dt = _hopSeconds;

    // Equalizer bands: mean magnitude per band against that band's own slowly decaying peak,
    // floored by the loudest band so near-silent bands don't get amplified into noise.
    double loudestPeak = 1e-6;
    for (var i = 0; i < bandCount; i++) {
      final r = _bandRanges[i];
      double sum = 0;
      for (var k = r.lo; k <= r.hi; k++) {
        sum += mags[k];
      }
      final e = sum / (r.hi - r.lo + 1);
      _bandPeak[i] = math.max(e, _bandPeak[i] * math.exp(-dt / 3));
      loudestPeak = math.max(loudestPeak, _bandPeak[i]);
      _bandValue[i] = e;
    }
    for (var i = 0; i < bandCount; i++) {
      _bandValue[i] = math.min(_bandValue[i] / math.max(_bandPeak[i], _bandFloor[i] * loudestPeak), 1);
    }

    // Level-relative log compression: v = log1p(10 * mag / recentPeak).
    double kickMax = 0, midMax = 0, bassEnergy = 0, fullEnergy = 0;
    for (var k = _kickBins.lo; k <= _kickBins.hi; k++) {
      kickMax = math.max(kickMax, mags[k]);
      bassEnergy += mags[k] * mags[k];
    }
    for (var k = _midBins.lo; k <= _midBins.hi; k++) {
      midMax = math.max(midMax, mags[k]);
    }
    for (var k = _fullBins.lo; k <= _fullBins.hi; k++) {
      fullEnergy += mags[k] * mags[k];
    }
    _kickPeak = math.max(kickMax, _kickPeak * math.exp(-dt / 6));
    _midPeak = math.max(midMax, _midPeak * math.exp(-dt / 6));
    _kickRef = math.max(kickMax, _kickRef * math.exp(-dt / 30));
    // Share of the 40 Hz-1.5 kHz energy that sits in the kick band.
    final kickShare = bassEnergy / math.max(fullEnergy, 1e-12);

    double kickFlux = 0;
    final kickBase = _lagSlot * _kickBins.count,
        midBase = _lagSlot * _midBins.count,
        highBase = _lagSlot * _highBins.count;
    _lagSlot = (_lagSlot + 1) % _fluxLag;
    for (var j = 0; j < _kickBins.count; j++) {
      final v = _log1p(10 * mags[_kickBins.lo + j] / _kickPeak);
      kickFlux += math.max(0, v - _prevKick[kickBase + j]);
      _prevKick[kickBase + j] = v;
    }
    // Low-mid flux two ways: against the kick band's reference (strength) and against its own
    // reference (tells kicks from bass-note changes).
    double midFlux = 0, midFluxSelf = 0;
    for (var j = 0; j < _midBins.count; j++) {
      final m = mags[_midBins.lo + j];
      final v = _log1p(10 * m / _kickPeak);
      midFlux += math.max(0, v - _prevMid[midBase + j]);
      _prevMid[midBase + j] = v;
      final w = _log1p(10 * m / _midPeak);
      midFluxSelf += math.max(0, w - _prevMidSelf[midBase + j]);
      _prevMidSelf[midBase + j] = w;
    }
    // The first hop(s) after the gate opens compare against a spectrum from before the sound: that
    // jump is the music starting, not an onset.
    final fresh = _hopsSinceOpen < _fluxLag;
    if (_hopsSinceOpen < _intMax) _hopsSinceOpen += 1;
    if (fresh) {
      kickFlux = 0;
      midFlux = 0;
      midFluxSelf = 0;
    }
    final lo = kickFlux / _kickBins.count;
    final mid = midFlux / _midBins.count;
    final midSelf = midFluxSelf / _midBins.count;
    final flux = kickFlux;

    // Adaptive threshold: median + k*MAD over the last second, floored by the recent peak.
    _fluxPeak = math.max(flux, _fluxPeak * math.exp(-dt / 3));
    _fluxRef = math.max(flux, _fluxRef * math.exp(-dt / 10));
    _history[_historyIndex] = flux;
    _historyIndex = (_historyIndex + 1) % _history.length;
    _historyCount = math.min(_historyCount + 1, _history.length);
    final (median, mad) = _medianAndMAD(_history);
    // The song's own kicks (fluxRef, ~20 s memory) set an absolute floor too.
    final threshold = math.max(math.max(median + _kMAD * mad, _floorShare * _fluxPeak),
        math.max(_refShare * _fluxRef, 0.02));

    // Accents: snares, claps and other sharp hits, from flux in 1.5-8 kHz.
    double highMax = 0;
    for (var k = _highBins.lo; k <= _highBins.hi; k++) {
      highMax = math.max(highMax, mags[k]);
    }
    _highPeak = math.max(highMax, _highPeak * math.exp(-dt / 6));
    double highFlux = 0;
    for (var j = 0; j < _highBins.count; j++) {
      final v = _log1p(10 * mags[_highBins.lo + j] / _highPeak);
      highFlux += math.max(0, v - _prevHigh[highBase + j]);
      _prevHigh[highBase + j] = v;
    }
    highFlux = fresh ? 0 : highFlux / _highBins.count;
    _accentPeak = math.max(highFlux, _accentPeak * math.exp(-dt / 3));

    // Onset strength for the tempo tracker: kick-led, with some help from the highs.
    _env[_envWrite] = 0.5 * flux / math.max(_fluxPeak, 1e-6) + 0.5 * highFlux / math.max(_accentPeak, 1e-6);
    _envWrite = (_envWrite + 1) % _envLength;
    _envFilled = math.min(_envFilled + 1, _envLength);
    _hopsSinceTempo += 1;
    if (_hopsSinceTempo * _hop >= (_sampleRate / 2).truncate()) {
      _hopsSinceTempo = 0;
      _estimateTempo(time);
    }

    BeatEvent? beat;
    BeatEvent? accent;
    // The self-referenced low/mid ratio tells kicks from bass-line note changes.
    final ratio = lo / math.max(midSelf, 1e-6);
    // An onset opens a short window: fire on the first instant that passes the kick/bass test.
    if (flux > threshold && _prevFlux <= threshold && time - _lastBeat > _refractory && _historyCount > 8) {
      _onsetWindowEnd = time + 0.03;
      _onsetBestEnergyShare = 0;
      _onsetHighFlux = 0;
    }
    _onsetBestEnergyShare = math.max(_onsetBestEnergyShare, kickShare);
    _onsetHighFlux = math.max(_onsetHighFlux, highFlux / math.max(_accentPeak, 1e-6));
    // Absolute gate: the kick band must be within 24 dB of the song's kicks and carry a real share
    // of the low/mid energy. Pure low end with no transient above 1.5 kHz is a bass note.
    final onBeatHint =
        _period > 0 && _confidence > 0.55 && (_phaseOnGrid(time) ?? 1).abs() < 0.14 && flux > 0.65 * _fluxPeak;
    final bassNote = _onsetBestEnergyShare > 0.85 && _onsetHighFlux < 0.15 && !onBeatHint;
    final hasKickEnergy = kickMax > 0.063 * _kickRef && _onsetBestEnergyShare > 0.15 && !bassNote;
    if (time <= _onsetWindowEnd && flux > threshold && ratio >= _ratioGate && hasKickEnergy) {
      _onsetWindowEnd = 0;
      final kRatio = lo / math.max(mid, 1e-6);
      _kickRatioRef += 0.15 * (kRatio - _kickRatioRef);
      final kickness = math.min(math.max(kRatio / math.max(_kickRatioRef, 1.8), 0.45), 1.0);
      final strength = math.min(math.max(flux / _fluxPeak, 0.35), 1.0) * kickness;
      final start = _kickStart(time);
      final ph = _phaseOnGrid(start);
      // The first seconds of the music (or of a new song), before the grid is trusted.
      final early = _period == 0 || _hopsSinceOpen * _hopSeconds < 8;
      if (ph != null && ph.abs() > 0.2) {
        if (flux < 0.85 * _fluxPeak && _onsetBestEnergyShare > 0.8 && (_confidence > 0.6 || early)) {
          // An off-beat bass note: sparkle, don't flash.
          accent = BeatEvent(start, strength * 0.6);
        } else {
          // A real kick off the grid: flash it, but don't let it drag the grid. Two in a row at the
          // same phase mean the grid is wrong.
          beat = BeatEvent(start, strength * 0.8);
          if (flux >= 0.7 * _fluxPeak) {
            var gap = (ph - _offGridPhase).abs();
            gap = math.min(gap, 1 - gap);
            _offGridRun = _offGridRun > 0 && gap < 0.08 ? _offGridRun + 1 : 1;
            _offGridPhase = ph;
            if (_offGridRun >= 2) {
              _forgetPhase();
              _anchorPhase(start);
            }
          }
        }
      } else if (ph == null && early && flux < 0.85 * _fluxPeak && _onsetBestEnergyShare > 0.8) {
        // No trusted grid yet: a weak onset with nothing but low end is more often a bass note.
        accent = BeatEvent(start, strength * 0.6);
      } else {
        beat = BeatEvent(start, strength);
        _offGridRun = 0;
        if (ph != null && ph.abs() < 0.12) {
          // Phase-lock: each kick right on the beat pulls the grid a quarter of the way onto itself.
          _gridTime += 0.25 * ph * _period;
        } else if (_period > 0 && _gridTime == 0 && strength > 0.45) {
          // Tempo known, phase not (after silence or a seek): this kick is a beat.
          _anchorPhase(start);
        }
      }
      _lastBeat = time;
      if (beat != null) _addKickImpulse(beat.time, time);
    }
    _prevFlux = flux;

    _accentHistory[_historyIndex == 0 ? _accentHistory.length - 1 : _historyIndex - 1] = highFlux;
    final (aMedian, aMAD) = _medianAndMAD(_accentHistory);
    final aThreshold = math.max(math.max(aMedian + _accentMAD * aMAD, _accentFloor * _accentPeak), 1e-3);
    if (highFlux > aThreshold && _prevAccent <= aThreshold && time - _lastAccent > 0.09 && _historyCount > 8) {
      final s = math.min(math.max(highFlux / _accentPeak, 0.3), 1.0);
      // High-band onsets are sharp, so their detection lag is about half a hop.
      final t = time - 0.5 * _hopSeconds - 0.004;
      accent = accent != null ? BeatEvent(accent.time, math.max(accent.strength, s)) : BeatEvent(t, s);
      _lastAccent = time;
    }
    _prevAccent = highFlux;

    // Breathing: bass energy relative to its own ~4 s average (1.0 means "normal").
    _bassAverage += (bassEnergy - _bassAverage) * (1 - math.exp(-dt / 4));
    final rel = bassEnergy / math.max(_bassAverage, 1e-9);
    final target = math.min(math.max((rel - 0.7) / 1.3, 0.0), 1.0);
    final tau = target > _breath ? 0.02 : 0.25;
    _breath += (target - _breath) * (1 - math.exp(-dt / tau));

    _loudPeak = math.max(rms, _loudPeak * math.exp(-dt / 5));
    final level = math.min(rms / math.max(_loudPeak, 1e-5), 1.0);
    _publish(time, level, rms * rms, beat, accent, true);
  }

  static double _log1p(double x) {
    // log(1 + x) without losing small x.
    if (x.abs() < 1e-4) return x - x * x / 2 + x * x * x / 3;
    return math.log(1 + x);
  }

  /// Adds a unit impulse to the onset signal at the kick's true start, split between the two hops
  /// it falls between.
  void _addKickImpulse(double start, double time) {
    final back = (time - start) / _hopSeconds; // hops before the newest entry
    if (!(back >= 0 && back + 2 < _envFilled)) return;
    final newest = (_envWrite - 1 + _envLength) % _envLength;
    final whole = back.truncate();
    final frac = back - whole;
    final i0 = (newest - whole + _envLength) % _envLength;
    final i1 = (i0 - 1 + _envLength) % _envLength;
    _env[i0] += 1 - frac;
    _env[i1] += frac;
  }

  /// Phase unknown: keep the tempo, drop the grid and the onset history that would drag it back.
  void _forgetPhase() {
    _gridTime = 0;
    _envFilled = 0;
    _offGridRun = 0;
  }

  void _anchorPhase(double time) {
    _gridTime = time;
    _offGridRun = 0;
  }

  /// Where [time] falls relative to the beat grid, in beats: 0 on a beat, +-0.5 halfway between.
  /// null while the grid isn't trustworthy.
  double? _phaseOnGrid(double time) {
    if (!(_period > 0 && _confidence > 0.45 && _gridTime > 0)) return null;
    final beats = (time - _gridTime) / _period;
    return beats - beats.roundToDouble();
  }

  /// Tempo from the autocorrelation of onset strength (60-200 BPM, with a gentle preference for
  /// ~120 and support from the double period), then phase from a comb over the most recent beats.
  void _estimateTempo(double time) {
    final n = _envFilled;
    if (n < (3.0 / _hopSeconds).truncate()) return;
    final x = _envScratch;
    final start = (_envWrite - n + _envLength) % _envLength;
    for (var i = 0; i < n; i++) {
      x[i] = _env[(start + i) % _envLength];
    }
    double mean = 0;
    for (var i = 0; i < n; i++) {
      mean += x[i];
    }
    mean /= n;

    final minLag = math.max(2, (60.0 / 200.0 / _hopSeconds).floor());
    final maxLag = math.min(math.min((60.0 / 60.0 / _hopSeconds).ceil(), n ~/ 3), _acf.length ~/ 2 - 1);
    if (!(maxLag > minLag + 2)) return;

    for (var i = 0; i < n; i++) {
      x[i] -= mean;
    }
    // The autocorrelation runs on a smoothed copy (a period between two whole hops would otherwise
    // split its peak and lose to the half tempo).
    final y = _acfInput;
    for (var i = 0; i < n; i++) {
      final a = x[math.max(i - 2, 0)], b = x[math.max(i - 1, 0)], c = x[i];
      final d = x[math.min(i + 1, n - 1)], e = x[math.min(i + 2, n - 1)];
      y[i] = 0.0625 * a + 0.25 * b + 0.375 * c + 0.25 * d + 0.0625 * e;
    }
    double energy = 0;
    for (var i = 0; i < n; i++) {
      energy += y[i] * y[i];
    }
    energy /= n;
    if (!(energy > 1e-6)) return;
    final acf = _acf;
    for (var lag = minLag; lag <= 4 * maxLag + 3; lag++) {
      if (lag >= acf.length) continue;
      if (lag >= n) {
        acf[lag] = 0;
        continue;
      }
      double v = 0;
      for (var i = 0; i < n - lag; i++) {
        v += y[lag + i] * y[i];
      }
      acf[lag] = v / (n - lag) / energy;
    }

    // Score each beat period by its own periodicity plus that of the half bar and the bar.
    final usable = math.min(n - n ~/ 4, acf.length);
    double r(int lag, int spread) {
      double v = 0;
      for (var j = math.max(lag - spread, 0); j <= lag + spread; j++) {
        if (j < usable) v = math.max(v, acf[j]);
      }
      return v;
    }

    const w2 = 0.5, w4 = 1.0, sigma = 0.9;
    var best = minLag;
    var bestScore = double.negativeInfinity;
    for (var lag = minLag; lag <= maxLag; lag++) {
      final bpm = 60 / (lag * _hopSeconds);
      final octaves = (math.log(bpm / 120) / math.ln2) / sigma;
      final prior = math.exp(-0.5 * octaves * octaves);
      final score = (acf[lag] + w2 * r(2 * lag, 1) + w4 * r(4 * lag, 2)) * prior;
      if (score > bestScore) {
        bestScore = score;
        best = lag;
      }
    }
    // Sub-hop precision from a parabola through the peak.
    var lagF = best.toDouble();
    if (best > minLag && best < maxLag) {
      final a = acf[best - 1], b = acf[best], c = acf[best + 1];
      final denom = a - 2 * b + c;
      // Only at a true peak, and never more than half a hop.
      if (b >= a && b >= c && denom < -1e-6) lagF += math.min(math.max(0.5 * (a - c) / denom, -0.5), 0.5);
    }
    final acfPeriod = lagF * _hopSeconds;
    if (!(acfPeriod > minLag * _hopSeconds * 0.95 && acfPeriod < maxLag * _hopSeconds * 1.05)) return;
    final acfConfidence = math.min(math.max(acf[best], 0.0), 1.0);

    // Refine period and phase together with a comb over the rising edges of the onset signal.
    if (n > 1) {
      for (var i = n - 1; i > 0; i--) {
        x[i] = math.max(x[i] - x[i - 1], 0);
      }
    }
    x[0] = 0;
    var bestPeriod = acfPeriod, bestOffset = 0.0;
    var bestComb = double.negativeInfinity;
    final comb = _combProfile;
    for (var step = -16; step <= 16; step++) {
      final candidate = acfPeriod * (1 + step * 0.0025);
      final periodHops = candidate / _hopSeconds;
      final span = math.min(math.min(periodHops.round(), maxLag + 1), comb.length);
      if (span < 5) continue;
      final beats = math.max(1, math.min(12, ((n - 1 - span) / periodHops).truncate()));
      for (var j = 0; j < span; j++) {
        double sum = 0;
        for (var k = 0; k < beats; k++) {
          final i = n - 1 - j - (k * periodHops).round();
          if (i >= 0) sum += x[i];
        }
        comb[j] = sum;
      }
      for (var j = 0; j < span; j++) {
        // Circular over one period, weights 1 2 3 2 1.
        double c(int o) => comb[(j + o + span) % span];
        final smoothed = (c(-2) + 2 * c(-1) + 3 * c(0) + 2 * c(1) + c(2)) / 9;
        if (smoothed > bestComb) {
          bestComb = smoothed;
          bestPeriod = candidate;
          bestOffset = j.toDouble();
        }
      }
    }
    final newPeriod = bestPeriod;
    if (!(newPeriod > 0.25 && newPeriod < 1.05)) return;

    // Keep a steady tempo through small wobbles; switch only when a new one is seen twice.
    if (_period > 0 && (newPeriod - _period).abs() / _period < 0.02) {
      _stableEstimates = math.min(_stableEstimates + 1, 12);
    } else {
      _stableEstimates = 0;
    }
    final agreement = _stableEstimates >= 6 ? math.min(0.85, 0.08 * _stableEstimates) : 0.0;
    final newConfidence = math.max(acfConfidence, agreement);
    if (_period == 0 || (newPeriod - _period).abs() / _period < 0.04) {
      _period = _period == 0 ? newPeriod : _period * 0.6 + newPeriod * 0.4;
      _pendingVotes = 0;
    } else if ((newPeriod - _pendingPeriod).abs() / newPeriod < 0.04) {
      _pendingVotes += 1;
      if (_pendingVotes >= 2) {
        _period = newPeriod;
        _gridTime = 0;
        _pendingVotes = 0;
      }
    } else {
      _pendingPeriod = newPeriod;
      _pendingVotes = 1;
    }
    _confidence = _confidence * 0.6 + newConfidence * 0.4;

    // Phase: blend the comb's estimate into the grid (the per-beat phase lock does the fine work).
    final observed = time - bestOffset * _hopSeconds;
    if (_gridTime == 0) {
      _gridTime = observed;
    } else {
      final k = ((observed - _gridTime) / _period).roundToDouble();
      final predicted = _gridTime + k * _period;
      var error = observed - predicted;
      if (error > _period / 2) {
        error -= _period;
      } else if (error < -_period / 2) {
        error += _period;
      }
      _gridTime = predicted + 0.2 * error;
    }
  }

  (double, double) _medianAndMAD(Float64List values) {
    final count = math.min(_historyCount, values.length);
    if (count <= 2) return (0, 0);
    final s = _scratch;
    for (var i = 0; i < count; i++) {
      s[i] = values[i];
    }
    _sortPrefix(s, count);
    final median = s[count ~/ 2];
    for (var i = 0; i < count; i++) {
      s[i] = (s[i] - median).abs();
    }
    _sortPrefix(s, count);
    return (median, s[count ~/ 2]);
  }

  static void _sortPrefix(Float64List s, int count) {
    // Insertion sort: at most 256 values, nearly sorted on the second pass.
    for (var i = 1; i < count; i++) {
      final v = s[i];
      var j = i - 1;
      while (j >= 0 && s[j] > v) {
        s[j + 1] = s[j];
        j--;
      }
      s[j + 1] = v;
    }
  }

  void _publish(double time, double level, double power, BeatEvent? beat, BeatEvent? accent, bool sounding) {
    final lat = _latency;
    final tempoPeriod = _period, tempoGrid = _gridTime;

    // Store this hop's continuous values, then publish the ones from `latency` ago.
    const n = bandCount;
    for (var i = 0; i < n; i++) {
      _bandHistory[_historyWrite * n + i] = sounding ? _bandValue[i] : 0;
    }
    _levelHistory[_historyWrite] = level;
    _powerHistory[_historyWrite] = power;
    _breathHistory[_historyWrite] = sounding ? _breath : 0;
    _confidenceHistory[_historyWrite] = _confidence;
    _soundHistory[_historyWrite] = sounding;
    final back = math.min(math.max((lat / _hopSeconds).round(), 0), _delayFrames - 1);
    final read = (_historyWrite - back + _delayFrames) % _delayFrames;
    _historyWrite = (_historyWrite + 1) % _delayFrames;
    // When the hop being published reaches the listener.
    final heardAt = time - back * _hopSeconds + lat;

    state.update((s) {
      s.level = _levelHistory[read];
      s.power = _powerHistory[read];
      s.breath = _breathHistory[read];
      s.tempoConfidence = _confidenceHistory[read];
      s.period = tempoPeriod;
      s.gridTime = tempoGrid > 0 ? tempoGrid + lat : 0;
      for (var i = 0; i < n; i++) {
        s.bands[i] = _bandHistory[read * n + i];
      }
      if (_soundHistory[read]) s.lastSoundTime = heardAt;
      if (beat != null) s.kicks.add(beat.time + lat, beat.strength);
      if (accent != null) s.accents.add(accent.time + lat, accent.strength);
    });
  }
}
