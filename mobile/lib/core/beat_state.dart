// Port of Sources/BeatState.swift: the timed event rings (kicks, accents) and the snapshot of what
// the audio analyser heard most recently. Times are in seconds on the clock the PCM timestamps and
// the display frame times share, stamped for when the sound reaches the listener.

import 'dart:typed_data';

/// One kick or accent: when it is heard and how strong it is (0...1).
class BeatEvent {
  const BeatEvent(this.time, this.strength);

  final double time;
  final double strength;

  @override
  String toString() => 'BeatEvent($time, $strength)';
}

/// A fixed-size ring of timed events, newest written last. Deep enough to hold every event of the
/// longest supported output latency (3 s), so none is overwritten before it is shown.
class EventRing {
  EventRing(this.count)
      : times = Float64List(count)..fillRange(0, count, -100),
        strengths = Float64List(count);

  EventRing._copy(EventRing o)
      : count = o.count,
        times = Float64List.fromList(o.times),
        strengths = Float64List.fromList(o.strengths),
        written = o.written;

  final int count;
  final Float64List times;
  final Float64List strengths;

  /// Total events ever written; the newest is at `(written - 1) % count`.
  int written = 0;

  void add(double time, double strength) {
    final i = written % count;
    times[i] = time;
    strengths[i] = strength;
    written += 1;
  }

  void removeAll() {
    for (var i = 0; i < count; i++) {
      times[i] = -100;
      strengths[i] = 0;
    }
  }

  /// The latest event that has happened by [time] (largest stamp <= time).
  BeatEvent? latestBefore(double time) {
    var bestIndex = -1;
    for (var i = 0; i < count; i++) {
      if (times[i] <= time && times[i] > -99) {
        if (bestIndex < 0 || times[i] > times[bestIndex]) bestIndex = i;
      }
    }
    return bestIndex < 0 ? null : BeatEvent(times[bestIndex], strengths[bestIndex]);
  }

  /// The event closest to [time], if one lies within [window] seconds of it.
  BeatEvent? nearest(double time, double window) {
    var bestIndex = -1;
    var bestGap = window;
    for (var i = 0; i < count; i++) {
      if (times[i] > -99) {
        final gap = (times[i] - time).abs();
        if (gap < bestGap) {
          bestGap = gap;
          bestIndex = i;
        }
      }
    }
    return bestIndex < 0 ? null : BeatEvent(times[bestIndex], strengths[bestIndex]);
  }

  /// Whether any event lies in [lo]...[hi].
  bool anyIn(double lo, double hi) {
    for (var i = 0; i < count; i++) {
      if (times[i] >= lo && times[i] <= hi) return true;
    }
    return false;
  }

  EventRing copy() => EventRing._copy(this);
}

/// What the audio analyser has heard most recently.
class BeatSnapshot {
  BeatSnapshot()
      : kicks = EventRing(32),
        accents = EventRing(48),
        bands = Float64List(bandCount);

  BeatSnapshot._copy(BeatSnapshot o)
      : kicks = o.kicks.copy(),
        accents = o.accents.copy(),
        period = o.period,
        gridTime = o.gridTime,
        tempoConfidence = o.tempoConfidence,
        level = o.level,
        power = o.power,
        breath = o.breath,
        lastSoundTime = o.lastSoundTime,
        bands = Float64List.fromList(o.bands);

  static const bandCount = 24;

  /// Kicks (full beat flashes). 32 covers ~5 kicks/s for 3 s of output latency.
  final EventRing kicks;

  /// Snare/clap-type accents (sparkles). Up to ~11/s, so 48 covers 3 s of latency.
  final EventRing accents;

  /// Seconds per beat from the tempo tracker, 0 while unknown.
  double period = 0;

  /// A beat on the tempo grid (latency-stamped); 0 while unknown.
  double gridTime = 0;

  /// 0...1.
  double tempoConfidence = 0;

  /// Loudness relative to the recent peak, 0...1.
  double level = 0;

  /// Absolute loudness (mean square), for drop detection.
  double power = 0;

  /// Bass energy relative to its own average, 0...1.
  double breath = 0;

  /// When the most recent audible hop reaches the listener (latency-stamped like the beats).
  double lastSoundTime = -100;

  /// Spectrum in 24 log-spaced bands (40 Hz-14 kHz), each 0...1 against its own recent peak.
  final Float64List bands;

  int get beatCount => kicks.written;

  /// A detected kick within [window] seconds of [time], if any.
  BeatEvent? beatNear(double time, double window) => kicks.nearest(time, window);

  /// The most recent kick that has already happened at [now].
  BeatEvent? latestBeat(double now) => kicks.latestBefore(now);

  BeatSnapshot copy() => BeatSnapshot._copy(this);
}

/// Shared between the analyser (writer) and the light engine (reader). Dart isolates do not share
/// memory, so both live on the same isolate; [snapshot] hands out a copy like the Mac's lock does.
class BeatState {
  BeatSnapshot _state = BeatSnapshot();

  void update(void Function(BeatSnapshot s) body) => body(_state);

  /// Replaces everything (a fresh start).
  void reset() => _state = BeatSnapshot();

  BeatSnapshot get snapshot => _state.copy();
}
