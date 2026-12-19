// Port of Sources/LightEngine.swift, line for line: the animation state (gradient rotation, palette
// crossfades, beat envelope, equalizer, drops, resting), the WCAG 2.3.1 flash governor and the
// frame-rate policy. Produces one LightFrame per display frame.

import 'dart:math' as math;
import 'dart:typed_data';

import 'beat_state.dart';
import 'color_science.dart';
import 'numerics.dart';
import 'palette.dart';
import 'settings.dart';

/// One frame's worth of lighting parameters, shared by every view that draws the rim.
class LightFrame {
  LightFrame({
    List<Vec3>? lut,
    this.lutVersion = 0,
    this.intensity = 0,
    this.thickness = 40,
    this.phase = 0,
    this.clock = 0,
    this.pulse = 0,
    this.level = 0,
    this.travel = 0,
    this.accent = 0,
    this.streaks = 1,
    this.drop = 0,
    this.eqAmount = 0,
    Float64List? eq,
    this.lumn = false,
    this.constellation = false,
    this.proportionalAlbumColor = false,
    this.quality = Quality.extreme,
  })  : lut = lut ?? const [],
        eq = eq ?? Float64List(24);

  /// The palette as a 256-stop ring around the rim (gamma-encoded Display P3, like the Mac's),
  /// already blended in OKLab with each colour holding its own stretch. Changes only while colours
  /// move; [lutVersion] changes with it.
  List<Vec3> lut;
  int lutVersion;
  double intensity;

  /// Glow reach in logical pixels (points), before the mode's own scale.
  double thickness;
  double phase;
  double clock;
  double pulse;
  double level;

  /// Position of the travelling lights around the rim, wraps at 1.
  double travel;

  /// Snare/clap sparkle envelope, 0...1.
  double accent;

  /// Strength of the travelling lights.
  double streaks;

  /// Burst after a breakdown, 0...1.
  double drop;

  /// How strongly the spectrum shapes the rim, 0...1.
  double eqAmount;

  /// Smoothed spectrum bands, 0...1, bass first.
  Float64List eq;

  /// Render the wide, soft two-colour ambient wash.
  bool lumn;

  /// Render the linked star field in the rim band.
  bool constellation;

  /// The album's colours hold their proportional stretch of the rim (the comets don't recolour it).
  bool proportionalAlbumColor;

  /// The quality the frame should be drawn at (comet count, bloom, dither).
  Quality quality;

  /// The shader's mode: 0 neon rim, 1 Lumn, 2 Constellation.
  double get shaderMode => lumn ? 1 : (constellation ? 2 : 0);

  /// The thickness the shader uses (Lumn's wash is 1.5x, Constellation's band 1.25x), in logical px.
  double get shaderThickness => thickness * (lumn ? 1.5 : (constellation ? 1.25 : 1.0));

  LightFrame copy() => LightFrame(
        lut: lut,
        lutVersion: lutVersion,
        intensity: intensity,
        thickness: thickness,
        phase: phase,
        clock: clock,
        pulse: pulse,
        level: level,
        travel: travel,
        accent: accent,
        streaks: streaks,
        drop: drop,
        eqAmount: eqAmount,
        eq: Float64List.fromList(eq),
        lumn: lumn,
        constellation: constellation,
        proportionalAlbumColor: proportionalAlbumColor,
        quality: quality,
      );
}

/// System states the engine follows (macOS: Reduce Motion, Dim Flashing Lights, Low Power Mode,
/// thermal state). The platform layer keeps these current; reading them must be cheap.
class PlatformConditions {
  /// iOS UIAccessibility.isReduceMotionEnabled / Android "Remove animations".
  bool reduceMotion = false;

  /// iOS "Dim Flashing Lights" (MADimFlashingLightsEnabled); Android has no equivalent.
  bool dimFlashingLights = false;

  /// iOS Low Power Mode / Android battery saver.
  bool lowPowerMode = false;

  /// Thermal state serious or critical.
  bool thermalSerious = false;
}

/// Owns the animation state so that every view shows exactly the same light.
///
/// Times passed to [frame] are display times: when the frame will be on the glass. Beats are
/// stamped for when they're heard, so comparing the two puts the flash on the sound.
class LightEngine {
  LightEngine({required this.settings, required this.beatState, PlatformConditions? conditions})
      : conditions = conditions ?? PlatformConditions() {
    _ringMode = settings.render.mode;
    setPalette(fallbackPalette);
    _lutNow = List.of(_lutTarget);
    _paletteMoving = false;
    _lutRGB = [for (final c in _lutNow) c.displayP3];
    _lutVersion = 1;
  }

  final Settings settings;
  final BeatState beatState;
  final PlatformConditions conditions;

  static final List<BBColor> fallbackPalette = [BBColor.hex(0x7F5AF0), BBColor.hex(0x2CB1FF), BBColor.hex(0xFF6AD5)];
  static const lutSize = 256;

  List<Vec3> _targetColors = const [];
  List<PaletteRegion> _albumPalette = const [];
  late AnimationMode _ringMode;
  bool _balancesAlbumColors = false;
  List<OKLab> _lutTarget = const [];
  List<OKLab> _lutNow = const [];
  List<Vec3> _lutRGB = const [];
  int _lutVersion = 0;
  bool _paletteMoving = false;
  double _paletteLuminance = 0.6; // mean relative luminance of the palette
  bool _paletteIsRed = false; // saturated red dominates (stricter flash rule)

  double _lastTime = 0;
  double _phase = 0;
  double _travel = 0;
  double _streaks = 1;
  double _clock = 0;
  double _level = 0;
  double _master = 0; // fades the whole light in and out
  double _kick = 0; // extra gradient speed after a beat
  double _tempo = 0; // seconds per beat while the tempo is confident
  final Float64List _eq = Float64List(24);
  final Float64List _eqSlow = Float64List(24); // slower follower, for per-band transients
  double _eqAmount = 0;
  double _colorStep = 0; // palette rotation added by beats, eased in
  double _colorStepTarget = 0;
  double _shortPower = 0;
  double _longPower = 0;
  double _musicSince = -1; // when the current stretch of music started
  double _lastMusic = -100; // last time music drove the light
  double _drop = 0;
  double _lastDrop = -100;
  double _rest = 1; // 0 = alive, 1 = resting (static glow, nothing drawn)
  double _awakeUntil = 0; // keep drawing until then, though nothing is heard yet

  // Beat envelope. One attack per beat: either the predicted grid beat or a detected kick.
  double _attackTime = -100;
  double _attackStrength = 0;
  double _lastKickSeen = -100;
  double _kickStrength = 0.7; // recent kicks' typical strength, for predicted beats
  double _lastGridIndex = double.nan;
  int _gridHits = 0; // last 8 grid beats, 1 = a kick landed on it
  int _gridHitCount = 0;
  int _gridMissRun = 0; // grid beats in a row with no kick
  double _smoothedPulse = 0; // for the gentle attack in Reduce Flashing
  double _predictedUpTo = 0; // pattern predictions already made up to this time
  double? _pendingPattern; // the last pattern prediction, checked once it passes
  int _patternMisses = 0;

  final FlashGovernor _flash = FlashGovernor();
  bool _dimFlashing = false;
  double _dimFlashingChecked = -100;

  LightFrame _frame = LightFrame();

  bool _hearingMusic = false;
  double _wantedFrameRate = 60;

  /// Whether the album palette (proportional shares) is what's lit.
  bool get balancesAlbumColors => _balancesAlbumColors;

  /// Whether beat-synced audio is currently driving the light.
  bool get hearingMusic => _hearingMusic;

  /// How often frames should be drawn right now. 0 means nothing is moving.
  double get wantedFrameRate => _wantedFrameRate;

  double get _gridHitRate => _gridHitCount < 4 ? 0 : _popcount8(_gridHits) / math.min(_gridHitCount, 8);

  static int _popcount8(int v) {
    var c = 0;
    for (var i = 0; i < 8; i++) {
      c += (v >> i) & 1;
    }
    return c;
  }

  void _recordGridHit(bool hit) {
    _gridHits = ((_gridHits << 1) | (hit ? 1 : 0)) & 0xFF;
    _gridHitCount += 1;
    _gridMissRun = hit ? 0 : _gridMissRun + 1;
  }

  /// Whether the kick at [k] repeats a pattern: kicks also one and two bars (or half-bars) before.
  bool _patternRepeats(double k, BeatSnapshot beat) {
    for (final bars in const [4.0, 2.0]) {
      final l = bars * beat.period;
      if (beat.beatNear(k - l, 0.035) != null && beat.beatNear(k - 2 * l, 0.035) != null) return true;
    }
    return false;
  }

  /// Fires a predicted kick when a repeating pattern says one is due by [limit].
  void _predictPattern(BeatSnapshot beat, double limit) {
    final from = math.max(_predictedUpTo, limit - 0.1);
    _predictedUpTo = limit;
    double? dueTime;
    double dueStrength = 0;
    for (var i = 0; i < beat.kicks.count; i++) {
      final k = beat.kicks.times[i];
      if (!(k > -99)) continue;
      for (final bars in const [4.0, 2.0]) {
        final l = bars * beat.period;
        final p = k + l;
        if (!(p > from && p <= limit)) continue;
        if (beat.beatNear(k - l, 0.035) != null && (dueTime == null || p < dueTime)) {
          dueTime = p;
          dueStrength = beat.kicks.strengths[i];
        }
      }
    }
    if (dueTime == null || !((dueTime - _attackTime).abs() > 0.07 && dueTime > _attackTime)) return;
    _attackTime = dueTime;
    _attackStrength = dueStrength;
    _pendingPattern = dueTime;
  }

  /// Keep the frames coming until display time [time] even though nothing is heard yet (sound is
  /// captured up to the output latency before it's heard; see BeatDetector.onSoundStart).
  void stayAwake(double time) => _awakeUntil = math.max(_awakeUntil, time);

  /// A preset, custom or fallback palette (at most 6 colours are used).
  void setPalette(List<BBColor> palette) {
    var p = [for (final c in palette) _f32v(c.p3)];
    if (p.isEmpty) p = [for (final c in fallbackPalette) _f32v(c.p3)];
    if (p.length > 6) p = p.sublist(0, 6);
    final mode = settings.render.mode;
    if (!(_balancesAlbumColors || !_listEquals(p, _targetColors) || _ringMode != mode)) return;
    _balancesAlbumColors = false;
    _albumPalette = const [];
    _targetColors = p;
    _ringMode = mode;
    _setRing(_currentRing());
  }

  /// The album's own palette, each colour over its share of the rim.
  void setAlbumPalette(List<PaletteRegion> palette) {
    final mode = settings.render.mode;
    if (palette.isEmpty || !(!_balancesAlbumColors || !_listEquals(palette, _albumPalette) || _ringMode != mode)) {
      return;
    }
    _balancesAlbumColors = true;
    _albumPalette = List.of(palette);
    _ringMode = mode;
    _setRing(_currentRing());
  }

  static Vec3 _f32v(Vec3 v) => Vec3(f32(v.x), f32(v.y), f32(v.z));

  static bool _listEquals<T>(List<T> a, List<T> b) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }

  /// The palette ring for the current animation mode and colour source.
  List<OKLab> _currentRing() {
    final labs = _balancesAlbumColors
        ? [for (final r in _albumPalette) r.lab]
        : [for (final c in _targetColors) OKLab.fromDisplayP3(c)];
    if (_ringMode == AnimationMode.lumn) return _lumnRing(labs);
    if (_balancesAlbumColors) return Palette.ring(_albumPalette, lutSize);
    return _ring(_targetColors);
  }

  /// Lumn's two-colour gradient: the primary colour holds 60% of the rim and the secondary 40%,
  /// with short perceptual OKLab transitions at the two boundaries.
  static List<OKLab> _lumnRing(List<OKLab> labs) {
    final primary = labs.isNotEmpty ? labs.first : OKLab.fromDisplayP3(Vec3(f32(0.5), f32(0.4), 1));
    final secondary = labs.length > 1 ? labs[1] : primary;
    return List.generate(lutSize, (i) {
      final f = i / lutSize;
      final d = math.min(f, 1 - f); // 0 at the primary centre, 0.5 opposite
      final x = math.max(0.0, math.min((d - 0.26) / 0.08, 1.0));
      final s = x * x * (3 - 2 * x); // primary 0..26%, blend 8%, secondary 32%+
      return primary.mix(secondary, s);
    });
  }

  void _setRing(List<OKLab> ring) {
    _lutTarget = ring;
    _paletteMoving = true;
    final lin = [for (final c in ring) c.linearP3];
    var sum = 0.0;
    for (final c in lin) {
      sum += 0.2126 * c.x + 0.7152 * c.y + 0.0722 * c.z;
    }
    _paletteLuminance = sum / lin.length;
    // Saturated red: red carries 80% or more of the linear light of at least one main colour.
    _paletteIsRed = lin.any((c) => c.x / math.max(c.x + c.y + c.z, 1e-4) >= 0.8);
  }

  /// The palette spread around the rim in [lutSize] stops: each colour holds its own stretch and
  /// hands over to the next in a short perceptual (OKLab) blend.
  static List<OKLab> _ring(List<Vec3> colors) {
    final labs = [for (final c in colors) OKLab.fromDisplayP3(c)];
    final n = labs.length;
    return List.generate(lutSize, (i) {
      final f = i / lutSize * n;
      final i0 = f.truncate() % n, i1 = (f.truncate() + 1) % n;
      final x = math.min(math.max((f - f.truncate() - 0.25) / 0.5, 0.0), 1.0);
      return labs[i0].mix(labs[i1], x * x * (3 - 2 * x));
    });
  }

  /// Advances the animation to display time [now] (idempotent for repeated calls with the same
  /// time) and returns the frame.
  LightFrame frame(double now) {
    if (_lastTime != 0 && now <= _lastTime) return _frame;
    // After a pause (light off, display asleep, resting) continue smoothly from one normal frame.
    final dt = _lastTime == 0 || now - _lastTime > 0.25 ? 1.0 / 60 : now - _lastTime;
    _lastTime = now;

    final s = settings.render;
    final mode = s.mode;
    final lumn = mode == AnimationMode.lumn;
    final constellation = mode == AnimationMode.constellation;
    // Switching between the neon and Lumn looks builds the matching palette ring (crossfaded).
    if (mode != _ringMode) {
      _ringMode = mode;
      _setRing(_currentRing());
    }
    final reduceMotion = conditions.reduceMotion;
    if (now - _dimFlashingChecked > 1) {
      _dimFlashingChecked = now;
      _dimFlashing = conditions.dimFlashingLights;
    }
    final gentle = s.reduceFlashing || _dimFlashing || reduceMotion;

    // Song-to-song crossfade of the whole rim, stop by stop in OKLab.
    if (_paletteMoving) {
      final colorRate = 1 - math.exp(-dt / 0.3);
      _paletteMoving = false;
      var changed = false;
      List<Vec3>? rgb;
      for (var i = 0; i < lutSize; i++) {
        final a = _lutNow[i], b = _lutTarget[i];
        if (a == b) continue;
        if ((a.L - b.L).abs() + (a.a - b.a).abs() + (a.b - b.b).abs() < 0.002) {
          _lutNow[i] = b;
        } else {
          _lutNow[i] = a.mix(b, colorRate);
          _paletteMoving = true;
        }
        rgb ??= List.of(_lutRGB);
        rgb[i] = _lutNow[i].displayP3;
        changed = true;
      }
      if (changed) {
        _lutRGB = rgb!;
        _lutVersion += 1;
      }
    }

    final fadeTarget = s.enabled ? 1.0 : 0.0;
    _master += (fadeTarget - _master) * (1 - math.exp(-dt / 0.3));
    if ((_master - fadeTarget).abs() < 0.001) _master = fadeTarget;

    final beat = beatState.snapshot;
    // Never let a bad value from the audio side stick in the integrators below.
    if (!beat.level.isFinite) beat.level = 0;
    if (!beat.breath.isFinite) beat.breath = 0;
    if (!beat.power.isFinite) beat.power = 0;
    final punch = s.sensitivity;
    // Beat Punch 0 really is no beat flashes; from 0.3 up it scales how hard and long they hit.
    final punchGain = math.min(punch / 0.3, 1.0);
    // Extreme reacts to everything as hard and as fast as it can.
    final extreme = s.quality == Quality.extreme;
    double pulse = 0;
    double accent = 0;
    double targetLevel = 0;
    _hearingMusic = mode.needsBeat && now - beat.lastSoundTime < 1.0;
    if (!_hearingMusic) _tempo = 0;

    if (_hearingMusic) {
      _lastMusic = now;
      final t = now;
      // A predicted beat fires on the frame closest to it (never more than half a frame off).
      final ahead = 0.5 * math.min(dt, 1.0 / 30);
      final baseDecay = extreme ? 0.085 + 0.045 * punch : 0.11 + 0.055 * punch;
      final activePeriod = beat.tempoConfidence > 0.45 && beat.period > 0.25 ? beat.period : _tempo;
      var decay = activePeriod > 0 ? math.min(baseDecay, math.min(0.24, math.max(0.08, activePeriod * 0.32))) : baseDecay;
      // The wide wash swells and releases a little more slowly than a neon flash.
      if (lumn) decay = math.min(0.26, math.max(0.12, decay * 1.3));

      // Tempo grid: in songs with a kick on (nearly) every beat, the grid owns the pulse.
      final gridOK = beat.tempoConfidence > 0.45 && beat.period > 0.25 && beat.gridTime > 0;
      if (gridOK) {
        final index = ((t + ahead - beat.gridTime) / beat.period).floorToDouble();
        final g = beat.gridTime + index * beat.period;
        if (index != _lastGridIndex) {
          if (_lastGridIndex.isFinite) _recordGridHit(beat.beatNear(g - beat.period, 0.07) != null);
          _lastGridIndex = index;
          final predicting = beat.tempoConfidence > 0.6 && _gridHitRate >= 0.75 && _gridMissRun < 2;
          if (predicting && (g - _attackTime).abs() > 0.07) {
            _attackTime = g;
            _attackStrength = _kickStrength;
            _kick = math.min(_kick + 0.38 * _attackStrength * (0.6 + punch) * punchGain, 1.2);
            _colorStepTarget += (0.045 + 0.06 * _attackStrength) * (0.6 + punch) * punchGain;
          }
        }
      } else {
        _gridHits = 0;
        _gridHitCount = 0;
        _gridMissRun = 0;
        _lastGridIndex = double.nan;
      }
      // Repeating kick patterns: a kick that also landed one and two bars (or half-bars) ago will
      // land again one bar (half-bar) later. Predict it, so these grooves flash on time too.
      if (beat.tempoConfidence > 0.2 && beat.period > 0.25 && _patternMisses < 2) {
        _predictPattern(beat, t + ahead);
      }
      final p = _pendingPattern;
      if (p != null && t - p > 0.12) {
        // Was the last predicted kick real?
        if (beat.beatNear(p, 0.07) == null) {
          _patternMisses += 1;
        } else {
          _patternMisses = 0;
        }
        _pendingPattern = null;
      }
      // Detected kicks. Within 70 ms of the current attack it's the same beat: confirm, don't
      // flash it twice.
      final d = beat.latestBeat(t + ahead);
      if (d != null && d.time > _lastKickSeen) {
        _lastKickSeen = d.time;
        _kickStrength += 0.25 * (d.strength - _kickStrength);
        if (_patternMisses >= 2 && _patternRepeats(d.time, beat)) _patternMisses = 0;
        if ((d.time - _attackTime).abs() > 0.07 && d.time > _attackTime) {
          _attackTime = d.time;
          _attackStrength = d.strength;
          _kick = math.min(_kick + 0.55 * d.strength * (0.6 + punch) * punchGain, 1.2);
          // Each kick turns the album colours a notch around the screen.
          _colorStepTarget += (0.05 + 0.08 * d.strength) * (0.6 + punch) * punchGain * (extreme ? 1.4 : 1);
        }
      }
      if (t + ahead >= _attackTime && t - _attackTime < 1) {
        final since = math.max(t - _attackTime, 0.0);
        // Instant attack, tempo-scaled decay so kicks punch distinctly against the resting glow.
        final peak = math.min((extreme ? 0.62 : 0.54) + 0.78 * _attackStrength * (0.65 + 0.55 * punch), 1.0) * punchGain;
        pulse = peak * math.exp(-since / decay);
      }

      _tempo = beat.tempoConfidence > 0.45 && beat.period > 0.25 ? beat.period : 0;
      if (!lumn) {
        final a = beat.accents.latestBefore(t);
        if (a != null && t - a.time < 0.6) accent = a.strength * math.exp(-(t - a.time) / 0.11);
      }
      targetLevel = 0.5 * beat.breath + 0.5 * beat.level * beat.level;

      // Equalizer: fast rise, quick fall, so the rim dances with the spectrum.
      if (!lumn && !constellation) {
        final up = 1 - math.exp(-dt / (extreme ? 0.008 : 0.02));
        final down = 1 - math.exp(-dt / (extreme ? 0.09 : 0.14));
        final slow = 1 - math.exp(-dt / 0.25);
        for (var i = 0; i < 24; i++) {
          var v = beat.bands[i].isFinite ? beat.bands[i] : 0.0;
          _eqSlow[i] += (v - _eqSlow[i]) * slow;
          if (extreme && !gentle) v = math.min(v + 1.2 * math.max(v - _eqSlow[i], 0.0), 1.0);
          _eq[i] += (v - _eq[i]) * (v > _eq[i] ? up : down);
        }
      }

      // Drops: real loudness jumping 4 dB or more above the last few seconds sets off a burst.
      if (_musicSince < 0) {
        _musicSince = now;
        _shortPower = beat.power;
        _longPower = beat.power;
      }
      _shortPower += (beat.power - _shortPower) * (1 - math.exp(-dt / 0.4));
      _longPower += (beat.power - _longPower) * (1 - math.exp(-dt / 6));
      final rise = 10 * math.log(math.max(_shortPower, 1e-9) / math.max(_longPower, 1e-9)) / math.ln10;
      if (now - _musicSince > 4 && rise > 4 && now - _lastDrop > 8 && !gentle) {
        _drop = 1;
        _lastDrop = now;
      }
    } else if (mode != AnimationMode.still && !reduceMotion) {
      // Gentle breathing so the light still feels alive without music.
      final rate = mode == AnimationMode.idle ? 0.09 : 0.18;
      targetLevel = (0.5 + 0.5 * math.sin(now * 2 * math.pi * rate)) * 0.5;
    }

    // Music modes with nothing playing: after a while the light settles into a still glow and stops
    // drawing entirely (the first sound wakes it).
    final resting = mode.needsBeat && !_hearingMusic && now - _lastMusic > 8;
    _rest += ((resting ? 1 : 0) - _rest) * (1 - math.exp(-dt / (resting ? 0.8 : 0.15)));
    if (resting && _rest > 0.995) _rest = 1;
    if (!resting && _rest < 0.005) _rest = 0;
    targetLevel += (0.22 - targetLevel) * _rest;
    final motion = 1 - _rest;

    if (!_hearingMusic || lumn || constellation) {
      final fall = 1 - math.exp(-dt / 0.3);
      for (var i = 0; i < 24; i++) {
        _eq[i] -= _eq[i] * fall;
        _eqSlow[i] -= _eqSlow[i] * fall;
      }
      if (lumn || constellation) _eqAmount = 0;
      if (!_hearingMusic) _musicSince = -1;
    }
    _drop *= math.exp(-dt / 1.2);
    // Follow sound actually being there right now.
    final sounding = _hearingMusic && now - beat.lastSoundTime < 0.15;
    if (!lumn && !constellation) {
      _eqAmount += ((s.equalizer && sounding ? 1 : 0) - _eqAmount) * (1 - math.exp(-dt / (sounding ? 0.5 : 0.12)));
    }
    if (_eqAmount < 0.001) _eqAmount = 0;
    _colorStep += (_colorStepTarget - _colorStep) * (1 - math.exp(-dt / 0.12));
    if (_colorStepTarget > 1000) {
      _colorStepTarget -= 1000;
      _colorStep -= 1000;
    }

    final levelTau = targetLevel > _level ? 0.03 : 0.18;
    _level += (targetLevel - _level) * (1 - math.exp(-dt / levelTau));
    _kick *= math.exp(-dt / 0.35);
    if (_kick < 0.001) _kick = 0;

    final speed = reduceMotion ? 0.0 : (mode.flowSpeed + _kick * ((lumn || constellation) ? 0.08 : 0.15)) * motion;
    _phase = (_phase + dt * speed).remainder(1);
    // The travelling lights get a burst of speed on every kick.
    if (lumn || constellation) {
      final travelSpeed = reduceMotion ? 0.0 : (mode.travelSpeed + _kick * 0.20 + _drop * 0.15) * motion;
      _travel = (_travel + dt * travelSpeed).remainder(1);
      if (constellation) {
        // Twinkle and star drift run on the music clock; beats speed them up.
        final starRate = reduceMotion ? 0.0 : (0.9 + _kick * 1.4 + _drop * 0.5) * motion;
        _clock += dt * starRate;
      }
    } else {
      final baseTravel = _tempo > 0 ? (1 / _tempo) / 48 : mode.travelSpeed;
      final travelSpeed = reduceMotion ? 0.0 : (baseTravel + _kick * 0.5 + _drop * 0.5) * motion;
      _travel = (_travel + dt * travelSpeed).remainder(1);
      double highs = 0;
      for (var i = 16; i < 24; i++) {
        highs += _eq[i];
      }
      highs /= 8;
      final flowRate = extreme && _tempo > 0 ? (1 / _tempo) / 0.9 / 2 : 1 + 1.8 * highs * _eqAmount;
      if (mode != AnimationMode.still && !reduceMotion) _clock += dt * flowRate * motion;
    }
    _streaks += (((s.movingLights && !lumn) ? 1 : 0) - _streaks) * (1 - math.exp(-dt / 0.4));

    // Reduce Flashing: beats swell in over ~70 ms instead of striking. Lumn and Constellation always
    // use a softer ~45 ms swell.
    if (gentle) {
      final a = 1 - math.exp(-dt / 0.07);
      _smoothedPulse += (pulse - _smoothedPulse) * (pulse > _smoothedPulse ? a : 1);
      pulse = _smoothedPulse;
    } else if (lumn || constellation) {
      final a = 1 - math.exp(-dt / 0.045);
      _smoothedPulse += (pulse - _smoothedPulse) * (pulse > _smoothedPulse ? a : 1);
      pulse = _smoothedPulse;
    } else {
      _smoothedPulse = pulse;
    }

    final f = LightFrame(
      lut: _lutRGB,
      lutVersion: _lutVersion,
      intensity: s.intensity * _master,
      thickness: s.thickness,
      phase: (_phase + _colorStep).remainder(1),
      clock: _clock.remainder(10000),
      pulse: pulse,
      level: _level,
      travel: _travel,
      accent: accent,
      streaks: _streaks,
      drop: _drop,
      eqAmount: (lumn || constellation) ? 0 : _eqAmount * (extreme ? 1 : 0.5 + 0.5 * punch),
      eq: Float64List.fromList(_eq),
      lumn: lumn,
      constellation: constellation,
      proportionalAlbumColor: _balancesAlbumColors,
      quality: s.quality,
    );
    // Photosensitivity: never more than three flashes a second (WCAG 2.3.1), and much gentler
    // changes when asked for.
    _flash.limit(f, now, _paletteLuminance, _paletteIsRed, gentle);
    _frame = f;

    // Frame pacing: the chosen cap only while something moves. Breathing without music needs far
    // less, and a resting light none at all.
    final fading = _master != fadeTarget;
    final maxRate = s.frameRateLimit.fps ?? 1000;
    // Keep drawing until fading values settle. The idle breathing is not "settling".
    final breathing = !_hearingMusic && mode != AnimationMode.still && !reduceMotion && _rest < 1;
    final settling = _eqAmount > 0.003 ||
        _kick > 0.003 ||
        _drop > 0.01 ||
        pulse > 0.003 ||
        accent > 0.003 ||
        (!breathing && (_level - targetLevel).abs() > 0.003) ||
        (_streaks - ((s.movingLights && !lumn) ? 1 : 0)).abs() > 0.003 ||
        (_colorStepTarget - _colorStep).abs() > 0.001 ||
        (_rest > 0 && _rest < 1);
    if (_hearingMusic || fading || _paletteMoving || settling || now < _awakeUntil) {
      _wantedFrameRate = maxRate;
    } else if (_master == 0 || mode == AnimationMode.still || reduceMotion || _rest == 1) {
      _wantedFrameRate = 0;
    } else {
      _wantedFrameRate = math.min(maxRate, mode == AnimationMode.flow ? 30 : 20);
    }
    if (conditions.lowPowerMode) _wantedFrameRate = math.min(_wantedFrameRate, 30);
    if (conditions.thermalSerious) _wantedFrameRate = math.min(_wantedFrameRate, 60);
    return f;
  }
}

double _tanh(double x) {
  if (x > 20) return 1;
  if (x < -20) return -1;
  final e = math.exp(-2 * x.abs());
  final t = (1 - e) / (1 + e);
  return x < 0 ? -t : t;
}

double _smoothstep(double edge0, double edge1, double x) {
  final t = math.max(0.0, math.min((x - edge0) / (edge1 - edge0), 1.0));
  return t * t * (3 - 2 * t);
}

/// Keeps the light within the WCAG 2.3.1 general and red flash thresholds: at most three flashes in
/// any second, where a flash is a pair of opposing changes of 10% or more in relative luminance
/// (for saturated red, judged as if the light were white). Works on a luminance estimate of the
/// rim computed with the shader's own brightness curve; a new rise is allowed only if it and the
/// fall that must follow it still fit in the trailing second, otherwise the frame's moving parts are
/// scaled down just enough. In gentle mode nothing may rise more than 7% above the last second's low.
class FlashGovernor {
  final List<double> _transitions = [];
  int _direction = 0; // 1 after a rise, -1 after a fall, 0 at the start
  double _high = 0;
  double _low = 0;
  bool _started = false;
  bool _suppressing = false;
  final List<(double, double)> _recent = [];

  /// Estimated relative luminance of the rim for [f] with the dynamic parts scaled by [k].
  static double luminance(LightFrame f, {double k = 1, double paletteLuminance = 1}) {
    if (f.constellation) {
      // Sparse stars and thin links: estimate the brightest local star cluster.
      final star = 0.18 + 0.34 * f.pulse * k + 0.10 * f.level * k + 0.12 * f.drop * k;
      final v = math.min(math.max(star, 0.0), 1.0) * 0.62;
      return OKLab.linear(v) * paletteLuminance;
    }
    if (f.lumn) {
      // Worst-case bright Lumn lobe, sampled in the wash shoulder.
      final thr = 0.075 * (1 + 0.26 * f.pulse * k + 0.05 * f.level * k + 0.12 * f.drop * k);
      const d = 0.018;
      final cut = 1 - _smoothstep(0.86, 1.42, d / thr);
      final thin = math.exp(-d / (thr * 0.018));
      final wash = math.exp(-math.max(d - thr * 0.056, 0.0) / (thr * 0.071));
      final halo = 0.06 * math.exp(-d / (thr * 0.35));
      final profile = cut * (0.90 * thin + 1.85 * wash + halo);
      final drive = 0.62 + 0.95 * f.pulse * k + 0.16 * f.level * k + 0.25 * f.drop * k;
      final g = profile * f.intensity * drive * 1.90;
      final a = 0.98 * (1 - math.exp(-g * 1.85));
      final v = math.min(1 - math.exp(-g * 1.8), a);
      return OKLab.linear(v) * paletteLuminance;
    }
    const d = 0.3; // distance from the edge, in widths
    final beatSwell = 1 + 0.32 * f.pulse * k + 0.07 * f.level * k + 0.14 * f.drop * k;
    final near = math.exp(-d / (0.16 * beatSwell));
    final haze = math.exp(-d / (0.42 * beatSwell));
    final bloom = math.exp(-d / (0.7 * beatSwell)) * 0.14;
    double eqMax = 0;
    if (f.eqAmount > 0) {
      for (var i = 0; i < 24; i++) {
        eqMax = math.max(eqMax, f.eq[i]);
      }
    }
    final eqGain = 1 + (0.3 + 1.4 * eqMax - 1) * f.eqAmount * k;
    final lw = f.streaks; // worst case: a travelling light passes here
    final beatWave = 1 + 0.28 * f.pulse * k;
    final extra = 0.55 * lw + 1.45 * f.pulse * k + 0.35 * f.level * k + 0.85 * f.accent * lw * k + 1.1 * f.drop * k;
    final drive = 0.28 + 1.85 * _tanh(extra * 0.58);
    final g = (near * 0.78 * beatWave * eqGain + haze * 0.30 + bloom) * f.intensity * drive;
    final v = 0.95 * (1 - math.exp(-g * 1.62));
    return OKLab.linear(v) * paletteLuminance;
  }

  static void _scale(LightFrame f, double cap, double weight) {
    if (!(luminance(f, paletteLuminance: weight) > cap)) return;
    double lo = 0, hi = 1;
    for (var i = 0; i < 12; i++) {
      final mid = (lo + hi) / 2;
      if (luminance(f, k: mid, paletteLuminance: weight) > cap) {
        hi = mid;
      } else {
        lo = mid;
      }
    }
    f.pulse *= lo;
    f.accent *= lo;
    f.drop *= lo;
    f.level *= lo;
    f.eqAmount *= lo;
  }

  void limit(LightFrame f, double now, double lum, bool red, bool gentle) {
    final weight = red ? 1.0 : lum;
    const step = 0.1;
    _transitions.removeWhere((t) => now - t >= 1.0);

    if (gentle) {
      _recent.removeWhere((r) => now - r.$1 >= 1.0);
      if (_recent.isNotEmpty) {
        var floor = _recent.first.$2;
        for (final r in _recent) {
          floor = math.min(floor, r.$2);
        }
        _scale(f, floor + 0.07, weight);
      }
    }
    var b = luminance(f, paletteLuminance: weight);
    if (gentle) _recent.add((now, b));
    if (!_started) {
      _started = true;
      _high = b;
      _low = b;
    }

    switch (_direction) {
      case 1:
        _high = math.max(_high, b);
        if (_high - b >= step && b < 0.8) {
          _transitions.add(now);
          _direction = -1;
          _low = b;
        }
      case -1:
        _low = math.min(_low, b);
        if (_suppressing && b - _low < step * 0.95) _suppressing = false;
        if (b - _low >= step && _low < 0.8) {
          if (_suppressing || _transitions.length + 2 > 7) {
            // A fourth flash this second: hold this rise under the threshold until it has passed.
            _suppressing = true;
            _scale(f, _low + step * 0.95, weight);
            b = luminance(f, paletteLuminance: weight);
          } else {
            _transitions.add(now);
            _direction = 1;
            _high = b;
          }
        }
      default:
        _high = math.max(_high, b);
        _low = math.min(_low, b);
        if (_high - _low >= step && _low < 0.8) {
          _transitions.add(now);
          if (b >= _high) {
            _direction = 1;
            _high = b;
          } else {
            _direction = -1;
            _low = b;
          }
        }
    }
  }
}
