using System;
using System.Diagnostics;

namespace BeatBorder;

/// One clock for everything: QueryPerformanceCounter in seconds. WASAPI stamps its buffers on the
/// same counter, so beats and frames compare directly.
static class Clock
{
    static readonly double frequency = Stopwatch.Frequency;
    public static double Now => Stopwatch.GetTimestamp() / frequency;
}

/// A fixed-size ring of timed events (kicks or accents), newest written last.
public sealed class EventRing
{
    public readonly double[] Times;
    public readonly float[] Strengths;
    public ulong Written;

    public EventRing(int count)
    {
        Times = new double[count];
        Strengths = new float[count];
        Array.Fill(Times, -100);
    }

    public int Count => Times.Length;

    public void Add(double time, float strength)
    {
        int i = (int)(Written % (ulong)Times.Length);
        Times[i] = time;
        Strengths[i] = strength;
        Written++;
    }

    public void CopyTo(EventRing other)
    {
        Array.Copy(Times, other.Times, Times.Length);
        Array.Copy(Strengths, other.Strengths, Strengths.Length);
        other.Written = Written;
    }

    /// The latest event that has happened by `time`.
    public (double time, float strength)? Latest(double time)
    {
        (double, float)? best = null;
        double bestTime = double.NegativeInfinity;
        for (int i = 0; i < Times.Length; i++)
            if (Times[i] <= time && Times[i] > -99 && Times[i] > bestTime) { bestTime = Times[i]; best = (Times[i], Strengths[i]); }
        return best;
    }

    /// The event closest to `time`, if one lies within `window` seconds of it.
    public (double time, float strength)? Nearest(double time, double window)
    {
        (double, float)? best = null;
        double bestGap = window;
        for (int i = 0; i < Times.Length; i++)
        {
            if (Times[i] <= -99) continue;
            double gap = Math.Abs(Times[i] - time);
            if (gap < bestGap) { bestGap = gap; best = (Times[i], Strengths[i]); }
        }
        return best;
    }
}

/// What the audio analyser has heard most recently. Times are `Clock.Now` seconds, stamped for when
/// the sound reaches the listener (they already include output latency and the user's offset).
public sealed class BeatSnapshot
{
    public const int BandCount = 24;
    public readonly EventRing Kicks = new(32);
    public readonly EventRing Accents = new(48);
    public double Period;
    public double GridTime;
    public float TempoConfidence;
    public float Level;
    public float Power;
    public float Breath;
    public double LastSoundTime = -100;
    public readonly float[] Bands = new float[BandCount];

    public void CopyTo(BeatSnapshot o)
    {
        Kicks.CopyTo(o.Kicks);
        Accents.CopyTo(o.Accents);
        o.Period = Period; o.GridTime = GridTime; o.TempoConfidence = TempoConfidence;
        o.Level = Level; o.Power = Power; o.Breath = Breath; o.LastSoundTime = LastSoundTime;
        Array.Copy(Bands, o.Bands, BandCount);
    }

    public (double time, float strength)? BeatNear(double time, double window) => Kicks.Nearest(time, window);
    public (double time, float strength)? LatestBeat(double now) => Kicks.Latest(now);
}

static class BeatState
{
    static readonly object gate = new();
    static readonly BeatSnapshot shared = new();

    /// Raised (on the audio thread) when sound returns after a silence.
    public static event Action? SoundDidStart;

    public static void Update(Action<BeatSnapshot> body)
    {
        lock (gate) body(shared);
    }

    /// When sound was last heard (listener time), without copying the whole snapshot.
    public static double LastSoundTime
    {
        get { lock (gate) return shared.LastSoundTime; }
    }

    public static void Read(BeatSnapshot into)
    {
        lock (gate) shared.CopyTo(into);
    }

    public static void Reset()
    {
        lock (gate)
        {
            Array.Fill(shared.Kicks.Times, -100);
            Array.Fill(shared.Accents.Times, -100);
            shared.Period = 0; shared.GridTime = 0; shared.TempoConfidence = 0;
            shared.Level = 0; shared.Power = 0; shared.Breath = 0; shared.LastSoundTime = -100;
            Array.Clear(shared.Bands);
        }
    }

    public static void RaiseSoundDidStart() => SoundDidStart?.Invoke();
}
