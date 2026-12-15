using System;
using System.Threading;

namespace BeatBorder;

/// Realtime kick tracker, a line-for-line port of the Mac app's BeatDetector.swift. Fed mono
/// samples on the capture thread; publishes beats, loudness and a slow "breathing" value into
/// `BeatState`.
///
/// Onset strength is positive spectral flux over the kick band (40-150 Hz), log-compressed relative
/// to the band's recent peak. A beat fires on the rising edge through an adaptive threshold, kicks
/// are told apart from bass notes by the low/low-mid ratio and an absolute kick-energy gate, each
/// kick is stamped at its true start in the time domain, and a tempo tracker (autocorrelation for
/// the period, a comb for the phase) publishes a beat grid the renderer can fire on.
public sealed class BeatDetector
{
    const int FftSize = 2048;
    const int Log2N = 11;
    int hop = 512;

    readonly float[] window = new float[FftSize];
    readonly float[] ring = new float[FftSize];
    int ringWrite;
    int pending;
    readonly float[] frame = new float[FftSize];
    readonly float[] re = new float[FftSize];
    readonly float[] im = new float[FftSize];
    readonly float[] mags = new float[FftSize / 2];
    readonly float[] twCos = new float[FftSize / 2];
    readonly float[] twSin = new float[FftSize / 2];
    readonly int[] bitrev = new int[FftSize];
    float[] prevKick = new float[64];
    float[] prevMid = new float[64];
    float[] prevMidSelf = new float[64];
    int fluxLag = 1;
    int lagSlot;

    double sampleRate = 48000;
    double hopSeconds = 512.0 / 48000;
    int kickLo = 2, kickHi = 6, midLo = 7, midHi = 26, highLo = 64, highHi = 341, fullLo = 2, fullHi = 64;
    int KickCount => kickHi - kickLo + 1;
    int MidCount => midHi - midLo + 1;
    int HighCount => highHi - highLo + 1;

    float[] history = new float[128];
    float[] accentHistory = new float[128];
    float[] prevHigh = new float[512];
    float highPeak = 1e-6f, accentPeak = 1e-6f, prevAccent;
    double lastAccent = -10;
    int historyCount, historyIndex;
    float[] scratch = new float[128];

    float kickPeak = 1e-6f, kickRef = 1e-9f, midPeak = 1e-6f, fluxPeak = 1e-6f, fluxRef = 1e-6f;
    const float RefShare = 0.22f;
    float kickRatioRef = 4.0f;
    float prevFlux;
    double lastBeat = -10;
    double onsetWindowEnd;
    float onsetBestEnergyShare, onsetHighFlux;
    float loudPeak = 1e-4f, bassAverage, breath;
    bool gateOpen;
    double silentSince;
    int hopsSinceOpen = int.MaxValue;

    const float KMAD = 2.24f, FloorShare = 0.55f, RatioGate = 1.13f, AccentMAD = 2.64f, AccentFloor = 0.49f;
    const double Refractory = 0.182;

    const int BlockSize = 64;
    float[] blockEnergy = new float[128];
    int blockWrite, blockFill;
    float blockAcc;
    float lpB0, lpB1, lpB2, lpA1, lpA2, lpX1, lpX2, lpY1, lpY2;
    double detectionLag = 0.016;

    const int BandCount = BeatSnapshot.BandCount;
    readonly (int lo, int hi)[] bandRanges = new (int, int)[BandCount];
    readonly float[] bandPeak = new float[BandCount];
    readonly float[] bandValue = new float[BandCount];
    readonly float[] bandFloor = new float[BandCount];

    const double MaxDelaySeconds = 3.0;
    int delayFrames = 1;
    float[] bandHistory = new float[BandCount];
    float[] levelHistory = new float[1], powerHistory = new float[1], breathHistory = new float[1], confidenceHistory = new float[1];
    bool[] soundHistory = new bool[1];
    int historyWrite;

    float[] env = new float[2048];
    int envLength = 560, envWrite, envFilled;
    float[] envScratch = new float[2048];
    float[] acfInput = new float[2048];
    float[] combProfile = new float[512];
    float[] acf = new float[512];
    int hopsSinceTempo;
    double period, gridTime, pendingPeriod;
    float confidence;
    int pendingVotes, stableEstimates, offGridRun;
    float offGridPhase;

    long latencyBits;
    int tempoResetRequested, phaseResetRequested;

    public BeatDetector()
    {
        for (int i = 0; i < FftSize; i++) window[i] = 0.5f * (1 - MathF.Cos(2 * MathF.PI * i / FftSize));
        for (int i = 0; i < FftSize / 2; i++)
        {
            twCos[i] = MathF.Cos(-2 * MathF.PI * i / FftSize);
            twSin[i] = MathF.Sin(-2 * MathF.PI * i / FftSize);
        }
        for (int i = 0; i < FftSize; i++)
        {
            int r = 0;
            for (int b = 0; b < Log2N; b++) if ((i & (1 << b)) != 0) r |= 1 << (Log2N - 1 - b);
            bitrev[i] = r;
        }
        Configure(48000, 512);
    }

    /// Forget the current tempo (a new song started).
    public void ResetTempo() => Interlocked.Exchange(ref tempoResetRequested, 1);

    /// Keep the tempo but re-learn where the beat falls (a seek, or playback resumed).
    public void ResetPhase() => Interlocked.Exchange(ref phaseResetRequested, 1);

    /// Seconds between capture and the listener hearing it. Beats are stamped this far in the future.
    public void SetLatency(double seconds) => Interlocked.Exchange(ref latencyBits, BitConverter.DoubleToInt64Bits(seconds));
    double Latency => BitConverter.Int64BitsToDouble(Interlocked.Read(ref latencyBits));

    public double HopSeconds => hopSeconds;

    /// Call before audio starts flowing, on the capture thread.
    public void Configure(double rate, int newHop)
    {
        sampleRate = rate > 0 ? rate : 48000;
        hop = newHop;
        hopSeconds = hop / sampleRate;
        double binHz = sampleRate / FftSize;
        int Bin(double hz) => Math.Max(1, Math.Min(FftSize / 2 - 1, (int)Math.Round(hz / binHz)));
        kickLo = Bin(40); kickHi = Math.Max(Bin(40) + 1, Bin(150));
        midLo = kickHi + 1; midHi = Math.Max(kickHi + 2, Bin(600));
        highLo = Bin(1500); highHi = Math.Max(Bin(1500) + 1, Bin(8000));
        fullLo = Bin(40); fullHi = Math.Max(Bin(40) + 2, Bin(1500));
        for (int i = 0; i < BandCount; i++)
        {
            double f0 = 40 * Math.Pow(14000.0 / 40, (double)i / BandCount);
            double f1 = 40 * Math.Pow(14000.0 / 40, (double)(i + 1) / BandCount);
            int lo = Bin(f0);
            bandRanges[i] = (lo, Math.Max(lo, Bin(f1) - 1));
            bandPeak[i] = 1e-6f;
            bandValue[i] = 0;
            double centre = 40 * Math.Pow(14000.0 / 40, (i + 0.5) / BandCount);
            bandFloor[i] = (float)(0.06 * Math.Min(1, 500 / centre));
        }
        delayFrames = (int)Math.Ceiling(MaxDelaySeconds / hopSeconds) + 1;
        bandHistory = new float[delayFrames * BandCount];
        levelHistory = new float[delayFrames];
        powerHistory = new float[delayFrames];
        breathHistory = new float[delayFrames];
        confidenceHistory = new float[delayFrames];
        soundHistory = new bool[delayFrames];
        historyWrite = 0;
        int envCount = (int)Math.Ceiling(6.0 / hopSeconds) + 1;
        env = new float[envCount];
        envScratch = new float[envCount];
        acfInput = new float[envCount];
        combProfile = new float[(int)Math.Ceiling(1.05 / hopSeconds) + 2];
        acf = new float[4 * (int)Math.Ceiling(1.0 / hopSeconds) + 8];
        bassAverage = 0; breath = 0; loudPeak = 1e-4f;
        int historyLength = Math.Min(Math.Max((int)(1.0 / hopSeconds), 16), 256);
        history = new float[historyLength];
        accentHistory = new float[historyLength];
        scratch = new float[historyLength];
        fluxLag = Math.Max(1, (int)Math.Round(0.0107 * sampleRate / hop));
        lagSlot = 0;
        prevHigh = new float[HighCount * fluxLag];
        highPeak = 1e-6f; accentPeak = 1e-6f; prevAccent = 0;
        prevKick = new float[KickCount * fluxLag];
        prevMid = new float[MidCount * fluxLag];
        prevMidSelf = new float[MidCount * fluxLag];
        historyCount = 0; historyIndex = 0; ringWrite = 0; pending = 0;
        kickPeak = 1e-6f; midPeak = 1e-6f; fluxPeak = 1e-6f; fluxRef = 1e-6f; kickRef = 1e-9f;
        prevFlux = 0;
        gateOpen = false;
        silentSince = 0;
        hopsSinceOpen = int.MaxValue;
        envLength = Math.Min((int)(6.0 / hopSeconds), env.Length);
        envWrite = 0; envFilled = 0; hopsSinceTempo = 0;
        period = 0; confidence = 0; gridTime = 0; pendingPeriod = 0; pendingVotes = 0; offGridRun = 0;

        blockEnergy = new float[Math.Max(64, (int)(0.17 * sampleRate / BlockSize))];
        blockWrite = 0; blockAcc = 0; blockFill = 0;
        double w0 = 2 * Math.PI * 160 / sampleRate;
        double alpha = Math.Sin(w0) / (2 * 0.7071);
        double a0 = 1 + alpha;
        lpB0 = (float)((1 - Math.Cos(w0)) / 2 / a0);
        lpB1 = (float)((1 - Math.Cos(w0)) / a0);
        lpB2 = lpB0;
        lpA1 = (float)(-2 * Math.Cos(w0) / a0);
        lpA2 = (float)((1 - alpha) / a0);
        lpX1 = lpX2 = lpY1 = lpY2 = 0;
        detectionLag = 0.5 * hopSeconds + 0.012;
    }

    /// Feed mono samples. `bufferStart` is the `Clock.Now` time of the first sample.
    public void Process(ReadOnlySpan<float> samples, double bufferStart)
    {
        for (int i = 0; i < samples.Length; i++)
        {
            float x = float.IsFinite(samples[i]) ? samples[i] : 0;
            ring[ringWrite] = x;
            ringWrite = (ringWrite + 1) & (FftSize - 1);

            float y = lpB0 * x + lpB1 * lpX1 + lpB2 * lpX2 - lpA1 * lpY1 - lpA2 * lpY2;
            lpX2 = lpX1; lpX1 = x;
            lpY2 = lpY1; lpY1 = float.IsFinite(y) && MathF.Abs(y) < 1e6f ? y : 0;
            blockAcc += lpY1 * lpY1;
            if (++blockFill == BlockSize)
            {
                blockEnergy[blockWrite] = blockAcc;
                blockWrite = blockWrite + 1 == blockEnergy.Length ? 0 : blockWrite + 1;
                blockAcc = 0;
                blockFill = 0;
            }

            if (++pending >= hop)
            {
                pending = 0;
                Analyse(bufferStart + (i + 1) / sampleRate);
            }
        }
    }

    float E(int back)
    {
        int n = blockEnergy.Length;
        return blockEnergy[(blockWrite - 1 - back + 2 * n) % n];
    }

    /// The true start of the kick just detected at `time`: where the kick band's energy first rises
    /// through 10% of its way from the floor before the hit to the hit's peak.
    double KickStart(double time)
    {
        int n = blockEnergy.Length;
        double blockSeconds = BlockSize / sampleRate;
        int lookback = Math.Min((int)(0.05 / blockSeconds), n - 1);
        int floorSpan = Math.Min((int)(0.06 / blockSeconds), n - lookback - 1);
        int peakBack = 0;
        float peak = 0;
        for (int b = 0; b < lookback; b++) if (E(b) > peak) { peak = E(b); peakBack = b; }
        float floor = float.MaxValue;
        for (int b = peakBack; b < peakBack + floorSpan; b++) floor = Math.Min(floor, E(b));
        double fallback = time - detectionLag;
        if (!(peak > 2.5f * floor && peak > 1e-9f)) return fallback;
        float threshold = floor + 0.1f * (peak - floor);
        int bb = peakBack, k = peakBack + 1;
        while (k < peakBack + floorSpan && k - bb <= 3)
        {
            if (E(k) > threshold) bb = k;
            k++;
        }
        float above = E(bb), below = E(bb + 1);
        double frac = above > below ? (threshold - below) / (above - below) : 0;
        double start = time - (bb + 1) * blockSeconds + frac * blockSeconds - 0.0015;
        if (!(start <= time && time - start < 0.08)) return fallback;
        detectionLag += 0.1 * ((time - start) - detectionLag);
        return start;
    }

    void Fft()
    {
        // In-place iterative radix-2 FFT of `re`/`im` (bit-reversed copy of the windowed frame).
        for (int size = 2; size <= FftSize; size <<= 1)
        {
            int half = size >> 1, step = FftSize / size;
            for (int start = 0; start < FftSize; start += size)
            {
                for (int j = 0; j < half; j++)
                {
                    float wr = twCos[j * step], wi = twSin[j * step];
                    int a = start + j, b = a + half;
                    float tr = re[b] * wr - im[b] * wi;
                    float ti = re[b] * wi + im[b] * wr;
                    re[b] = re[a] - tr; im[b] = im[a] - ti;
                    re[a] += tr; im[a] += ti;
                }
            }
        }
    }

    void Analyse(double time)
    {
        if (Interlocked.Exchange(ref tempoResetRequested, 0) != 0)
        {
            envFilled = 0; period = 0; confidence = 0; gridTime = 0; pendingVotes = 0; offGridRun = 0; stableEstimates = 0;
            kickPeak = 1e-6f; fluxPeak = 1e-6f; fluxRef = 1e-6f; kickRef = 1e-9f; midPeak = 1e-6f; kickRatioRef = 4.0f;
            highPeak = 1e-6f; accentPeak = 1e-6f; loudPeak = 1e-4f; bassAverage = 0; breath = 0;
            prevFlux = 0; prevAccent = 0; historyCount = 0; historyIndex = 0; lastBeat = -10; lastAccent = -10;
            for (int i = 0; i < BandCount; i++) { bandPeak[i] = 1e-6f; bandValue[i] = 0; }
        }
        if (Interlocked.Exchange(ref phaseResetRequested, 0) != 0) ForgetPhase();

        const int n = FftSize;
        int tail = n - ringWrite;
        Array.Copy(ring, ringWrite, frame, 0, tail);
        Array.Copy(ring, 0, frame, tail, ringWrite);

        double sq = 0;
        for (int i = n - hop; i < n; i++) sq += frame[i] * frame[i];
        float rms = (float)Math.Sqrt(sq / hop);
        float db = 20 * MathF.Log10(Math.Max(rms, 1e-9f));
        if (gateOpen && db < -60)
        {
            gateOpen = false;
            silentSince = time;
        }
        else if (!gateOpen && db > -50)
        {
            gateOpen = true;
            hopsSinceOpen = 0;
            if (silentSince > 0 && time - silentSince >= 0.25) ForgetPhase();
            if (silentSince == 0 || time - silentSince >= 1.0) BeatState.RaiseSoundDidStart();
        }

        if (!gateOpen)
        {
            env[envWrite] = 0;
            envWrite = (envWrite + 1) % envLength;
            envFilled = Math.Min(envFilled + 1, envLength);
            prevFlux = 0;
            prevAccent = 0;
            Publish(time, 0, 0, null, null, false);
            return;
        }

        for (int i = 0; i < n; i++) { re[bitrev[i]] = frame[i] * window[i]; im[bitrev[i]] = 0; }
        Fft();
        for (int k = 0; k < n / 2; k++) mags[k] = MathF.Sqrt(re[k] * re[k] + im[k] * im[k]);
        mags[0] = MathF.Abs(re[0]);

        float dt = (float)hopSeconds;

        float loudestPeak = 1e-6f;
        for (int i = 0; i < BandCount; i++)
        {
            var (lo0, hi0) = bandRanges[i];
            float sum = 0;
            for (int k = lo0; k <= hi0; k++) sum += mags[k];
            float e = sum / (hi0 - lo0 + 1);
            bandPeak[i] = Math.Max(e, bandPeak[i] * MathF.Exp(-dt / 3));
            loudestPeak = Math.Max(loudestPeak, bandPeak[i]);
            bandValue[i] = e;
        }
        for (int i = 0; i < BandCount; i++)
            bandValue[i] = Math.Min(bandValue[i] / Math.Max(bandPeak[i], bandFloor[i] * loudestPeak), 1);

        float kickMax = 0, midMax = 0, bassEnergy = 0, fullEnergy = 0;
        for (int k = kickLo; k <= kickHi; k++) { kickMax = Math.Max(kickMax, mags[k]); bassEnergy += mags[k] * mags[k]; }
        for (int k = midLo; k <= midHi; k++) midMax = Math.Max(midMax, mags[k]);
        for (int k = fullLo; k <= fullHi; k++) fullEnergy += mags[k] * mags[k];
        kickPeak = Math.Max(kickMax, kickPeak * MathF.Exp(-dt / 6));
        midPeak = Math.Max(midMax, midPeak * MathF.Exp(-dt / 6));
        kickRef = Math.Max(kickMax, kickRef * MathF.Exp(-dt / 30));
        float kickShare = bassEnergy / Math.Max(fullEnergy, 1e-12f);

        float kickFlux = 0;
        int kickBase = lagSlot * KickCount, midBase = lagSlot * MidCount, highBase = lagSlot * HighCount;
        lagSlot = (lagSlot + 1) % fluxLag;
        for (int j = 0, k = kickLo; k <= kickHi; j++, k++)
        {
            float v = MathF.Log(1 + 10 * mags[k] / kickPeak);
            kickFlux += Math.Max(0, v - prevKick[kickBase + j]);
            prevKick[kickBase + j] = v;
        }
        float midFlux = 0, midFluxSelf = 0;
        for (int j = 0, k = midLo; k <= midHi; j++, k++)
        {
            float v = MathF.Log(1 + 10 * mags[k] / kickPeak);
            midFlux += Math.Max(0, v - prevMid[midBase + j]);
            prevMid[midBase + j] = v;
            float w = MathF.Log(1 + 10 * mags[k] / midPeak);
            midFluxSelf += Math.Max(0, w - prevMidSelf[midBase + j]);
            prevMidSelf[midBase + j] = w;
        }
        bool fresh = hopsSinceOpen < fluxLag;
        if (hopsSinceOpen < int.MaxValue) hopsSinceOpen++;
        if (fresh) { kickFlux = 0; midFlux = 0; midFluxSelf = 0; }
        float lo = kickFlux / KickCount;
        float mid = midFlux / MidCount;
        float midSelf = midFluxSelf / MidCount;
        float flux = kickFlux;

        fluxPeak = Math.Max(flux, fluxPeak * MathF.Exp(-dt / 3));
        fluxRef = Math.Max(flux, fluxRef * MathF.Exp(-dt / 10));
        history[historyIndex] = flux;
        historyIndex = (historyIndex + 1) % history.Length;
        historyCount = Math.Min(historyCount + 1, history.Length);
        var (median, mad) = MedianAndMad(history);
        float threshold = Math.Max(Math.Max(median + KMAD * mad, FloorShare * fluxPeak), Math.Max(RefShare * fluxRef, 0.02f));

        float highMax = 0;
        for (int k = highLo; k <= highHi; k++) highMax = Math.Max(highMax, mags[k]);
        highPeak = Math.Max(highMax, highPeak * MathF.Exp(-dt / 6));
        float highFlux = 0;
        for (int j = 0, k = highLo; k <= highHi; j++, k++)
        {
            float v = MathF.Log(1 + 10 * mags[k] / highPeak);
            highFlux += Math.Max(0, v - prevHigh[highBase + j]);
            prevHigh[highBase + j] = v;
        }
        highFlux = fresh ? 0 : highFlux / HighCount;
        accentPeak = Math.Max(highFlux, accentPeak * MathF.Exp(-dt / 3));

        env[envWrite] = 0.5f * flux / Math.Max(fluxPeak, 1e-6f) + 0.5f * highFlux / Math.Max(accentPeak, 1e-6f);
        envWrite = (envWrite + 1) % envLength;
        envFilled = Math.Min(envFilled + 1, envLength);
        hopsSinceTempo++;
        if (hopsSinceTempo * hop >= (int)(sampleRate / 2))
        {
            hopsSinceTempo = 0;
            EstimateTempo(time);
        }

        (double time, float strength)? beat = null;
        (double time, float strength)? accent = null;
        float ratio = lo / Math.Max(midSelf, 1e-6f);
        if (flux > threshold && prevFlux <= threshold && time - lastBeat > Refractory && historyCount > 8)
        {
            onsetWindowEnd = time + 0.03;
            onsetBestEnergyShare = 0;
            onsetHighFlux = 0;
        }
        onsetBestEnergyShare = Math.Max(onsetBestEnergyShare, kickShare);
        onsetHighFlux = Math.Max(onsetHighFlux, highFlux / Math.Max(accentPeak, 1e-6f));
        float? phNow = PhaseOnGrid(time);
        bool onBeatHint = period > 0 && confidence > 0.55f && MathF.Abs(phNow ?? 1) < 0.14f && flux > 0.65f * fluxPeak;
        bool bassNote = onsetBestEnergyShare > 0.85f && onsetHighFlux < 0.15f && !onBeatHint;
        bool hasKickEnergy = kickMax > 0.063f * kickRef && onsetBestEnergyShare > 0.15f && !bassNote;
        if (time <= onsetWindowEnd && flux > threshold && ratio >= RatioGate && hasKickEnergy)
        {
            onsetWindowEnd = 0;
            float kRatio = lo / Math.Max(mid, 1e-6f);
            kickRatioRef += 0.15f * (kRatio - kickRatioRef);
            float kickness = Math.Clamp(kRatio / Math.Max(kickRatioRef, 1.8f), 0.45f, 1);
            float strength = Math.Clamp(flux / fluxPeak, 0.35f, 1) * kickness;
            double start = KickStart(time);
            float? ph = PhaseOnGrid(start);
            bool early = period == 0 || hopsSinceOpen * hopSeconds < 8;
            if (ph is float p && MathF.Abs(p) > 0.2f)
            {
                if (flux < 0.85f * fluxPeak && onsetBestEnergyShare > 0.8f && (confidence > 0.6f || early))
                {
                    accent = (start, strength * 0.6f);
                }
                else
                {
                    beat = (start, strength * 0.8f);
                    if (flux >= 0.7f * fluxPeak)
                    {
                        float gap = MathF.Abs(p - offGridPhase);
                        gap = Math.Min(gap, 1 - gap);
                        offGridRun = offGridRun > 0 && gap < 0.08f ? offGridRun + 1 : 1;
                        offGridPhase = p;
                        if (offGridRun >= 2) { ForgetPhase(); AnchorPhase(start); }
                    }
                }
            }
            else if (ph == null && early && flux < 0.85f * fluxPeak && onsetBestEnergyShare > 0.8f)
            {
                accent = (start, strength * 0.6f);
            }
            else
            {
                beat = (start, strength);
                offGridRun = 0;
                if (ph is float q && MathF.Abs(q) < 0.12f) gridTime += 0.25 * q * period;
                else if (period > 0 && gridTime == 0 && strength > 0.45f) AnchorPhase(start);
            }
            lastBeat = time;
            if (beat is { } b) AddKickImpulse(b.time, time);
        }
        prevFlux = flux;

        accentHistory[historyIndex == 0 ? accentHistory.Length - 1 : historyIndex - 1] = highFlux;
        var (aMedian, aMad) = MedianAndMad(accentHistory);
        float aThreshold = Math.Max(Math.Max(aMedian + AccentMAD * aMad, AccentFloor * accentPeak), 1e-3f);
        if (highFlux > aThreshold && prevAccent <= aThreshold && time - lastAccent > 0.09 && historyCount > 8)
        {
            float s = Math.Clamp(highFlux / accentPeak, 0.3f, 1);
            double t = time - 0.5 * hopSeconds - 0.004;
            accent = accent is { } a ? (a.time, Math.Max(a.strength, s)) : (t, s);
            lastAccent = time;
        }
        prevAccent = highFlux;

        bassAverage += (bassEnergy - bassAverage) * (1 - MathF.Exp(-dt / 4));
        float rel = bassEnergy / Math.Max(bassAverage, 1e-9f);
        float target = Math.Clamp((rel - 0.7f) / 1.3f, 0, 1);
        float tau = target > breath ? 0.02f : 0.25f;
        breath += (target - breath) * (1 - MathF.Exp(-dt / tau));

        loudPeak = Math.Max(rms, loudPeak * MathF.Exp(-dt / 5));
        float level = Math.Min(rms / Math.Max(loudPeak, 1e-5f), 1);
        Publish(time, level, rms * rms, beat, accent, true);
    }

    void AddKickImpulse(double start, double time)
    {
        double back = (time - start) / hopSeconds;
        if (!(back >= 0 && back + 2 < envFilled)) return;
        int newest = (envWrite - 1 + envLength) % envLength;
        int whole = (int)back;
        float frac = (float)(back - whole);
        int i0 = (newest - whole + envLength) % envLength;
        int i1 = (i0 - 1 + envLength) % envLength;
        env[i0] += 1 - frac;
        env[i1] += frac;
    }

    void ForgetPhase() { gridTime = 0; envFilled = 0; offGridRun = 0; }

    void AnchorPhase(double time) { gridTime = time; offGridRun = 0; }

    float? PhaseOnGrid(double time)
    {
        if (!(period > 0 && confidence > 0.45f && gridTime > 0)) return null;
        double beats = (time - gridTime) / period;
        return (float)(beats - Math.Round(beats, MidpointRounding.AwayFromZero));
    }

    void EstimateTempo(double time)
    {
        int n = envFilled;
        if (n < (int)(3.0 / hopSeconds)) return;
        int start0 = (envWrite - n + envLength) % envLength;
        for (int i = 0; i < n; i++) envScratch[i] = env[(start0 + i) % envLength];
        float mean = 0;
        for (int i = 0; i < n; i++) mean += envScratch[i];
        mean /= n;

        int minLag = Math.Max(2, (int)Math.Floor(60.0 / 200.0 / hopSeconds));
        int maxLag = Math.Min(Math.Min((int)Math.Ceiling(60.0 / 60.0 / hopSeconds), n / 3), acf.Length / 2 - 1);
        if (maxLag <= minLag + 2) return;

        for (int i = 0; i < n; i++) envScratch[i] -= mean;
        for (int i = 0; i < n; i++)
        {
            float a = envScratch[Math.Max(i - 2, 0)], b = envScratch[Math.Max(i - 1, 0)], c = envScratch[i],
                  d = envScratch[Math.Min(i + 1, n - 1)], e = envScratch[Math.Min(i + 2, n - 1)];
            acfInput[i] = 0.0625f * a + 0.25f * b + 0.375f * c + 0.25f * d + 0.0625f * e;
        }
        float energy = 0;
        for (int i = 0; i < n; i++) energy += acfInput[i] * acfInput[i];
        energy /= n;
        if (energy <= 1e-6f) return;
        for (int lag = minLag; lag <= 4 * maxLag + 3 && lag < acf.Length; lag++)
        {
            if (lag >= n) { acf[lag] = 0; continue; }
            float v = 0;
            for (int i = 0; i < n - lag; i++) v += acfInput[i + lag] * acfInput[i];
            acf[lag] = v / (n - lag) / energy;
        }

        int usable = Math.Min(n - n / 4, acf.Length);
        float R(int lag, int spread)
        {
            float v = 0;
            for (int j = Math.Max(lag - spread, 0); j <= lag + spread; j++) if (j < usable) v = Math.Max(v, acf[j]);
            return v;
        }
        const float w2 = 0.5f, w4 = 1.0f;
        const double sigma = 0.9;
        int best = minLag;
        float bestScore = float.NegativeInfinity;
        for (int lag = minLag; lag <= maxLag; lag++)
        {
            double bpm = 60 / (lag * hopSeconds);
            double octaves = Math.Log2(bpm / 120) / sigma;
            float prior = (float)Math.Exp(-0.5 * octaves * octaves);
            float score = (acf[lag] + w2 * R(2 * lag, 1) + w4 * R(4 * lag, 2)) * prior;
            if (score > bestScore) { bestScore = score; best = lag; }
        }
        double lagF = best;
        if (best > minLag && best < maxLag)
        {
            float a = acf[best - 1], b = acf[best], c = acf[best + 1];
            float denom = a - 2 * b + c;
            if (b >= a && b >= c && denom < -1e-6f) lagF += Math.Clamp(0.5f * (a - c) / denom, -0.5f, 0.5f);
        }
        double acfPeriod = lagF * hopSeconds;
        if (!(acfPeriod > minLag * hopSeconds * 0.95 && acfPeriod < maxLag * hopSeconds * 1.05)) return;
        float acfConfidence = Math.Clamp(acf[best], 0, 1);

        for (int i = n - 1; i > 0; i--) envScratch[i] = Math.Max(envScratch[i] - envScratch[i - 1], 0);
        envScratch[0] = 0;

        double bestPeriod = acfPeriod, bestOffset = 0;
        float bestComb = float.NegativeInfinity;
        for (int step = -16; step <= 16; step++)
        {
            double candidate = acfPeriod * (1 + step * 0.0025);
            double periodHops = candidate / hopSeconds;
            int span = Math.Min(Math.Min((int)Math.Round(periodHops), maxLag + 1), combProfile.Length);
            if (span < 5) continue;
            int beats = Math.Max(1, Math.Min(12, (int)((n - 1 - span) / periodHops)));
            for (int j = 0; j < span; j++)
            {
                float sum = 0;
                for (int k = 0; k < beats; k++)
                {
                    int i = n - 1 - j - (int)Math.Round(k * periodHops, MidpointRounding.AwayFromZero);
                    if (i >= 0) sum += envScratch[i];
                }
                combProfile[j] = sum;
            }
            for (int j = 0; j < span; j++)
            {
                float C(int o) => combProfile[(j + o + span) % span];
                float smoothed = (C(-2) + 2 * C(-1) + 3 * C(0) + 2 * C(1) + C(2)) / 9;
                if (smoothed > bestComb) { bestComb = smoothed; bestPeriod = candidate; bestOffset = j; }
            }
        }
        double newPeriod = bestPeriod;
        if (!(newPeriod > 0.25 && newPeriod < 1.05)) return;

        if (period > 0 && Math.Abs(newPeriod - period) / period < 0.02) stableEstimates = Math.Min(stableEstimates + 1, 12);
        else stableEstimates = 0;
        float agreement = stableEstimates >= 6 ? Math.Min(0.85f, 0.08f * stableEstimates) : 0;
        float newConfidence = Math.Max(acfConfidence, agreement);
        if (period == 0 || Math.Abs(newPeriod - period) / period < 0.04)
        {
            period = period == 0 ? newPeriod : period * 0.6 + newPeriod * 0.4;
            pendingVotes = 0;
        }
        else if (Math.Abs(newPeriod - pendingPeriod) / newPeriod < 0.04)
        {
            pendingVotes++;
            if (pendingVotes >= 2) { period = newPeriod; gridTime = 0; pendingVotes = 0; }
        }
        else
        {
            pendingPeriod = newPeriod;
            pendingVotes = 1;
        }
        confidence = confidence * 0.6f + newConfidence * 0.4f;

        double observed = time - bestOffset * hopSeconds;
        if (gridTime == 0) gridTime = observed;
        else
        {
            double k = Math.Round((observed - gridTime) / period, MidpointRounding.AwayFromZero);
            double predicted = gridTime + k * period;
            double error = observed - predicted;
            if (error > period / 2) error -= period; else if (error < -period / 2) error += period;
            gridTime = predicted + 0.2 * error;
        }
    }

    (float median, float mad) MedianAndMad(float[] values)
    {
        int count = Math.Min(historyCount, values.Length);
        if (count <= 2) return (0, 0);
        Array.Copy(values, scratch, count);
        Array.Sort(scratch, 0, count);
        float median = scratch[count / 2];
        for (int i = 0; i < count; i++) scratch[i] = MathF.Abs(scratch[i] - median);
        Array.Sort(scratch, 0, count);
        return (median, scratch[count / 2]);
    }

    void Publish(double time, float level, float power, (double time, float strength)? beat,
                 (double time, float strength)? accent, bool sounding)
    {
        double lat = Latency;
        double tempoPeriod = period, tempoGrid = gridTime;
        const int nb = BandCount;
        for (int i = 0; i < nb; i++) bandHistory[historyWrite * nb + i] = sounding ? bandValue[i] : 0;
        levelHistory[historyWrite] = level;
        powerHistory[historyWrite] = power;
        breathHistory[historyWrite] = sounding ? breath : 0;
        confidenceHistory[historyWrite] = confidence;
        soundHistory[historyWrite] = sounding;
        int back = Math.Clamp((int)Math.Round(lat / hopSeconds), 0, delayFrames - 1);
        int read = (historyWrite - back + delayFrames) % delayFrames;
        historyWrite = (historyWrite + 1) % delayFrames;
        double heardAt = time - back * hopSeconds + lat;

        BeatState.Update(s =>
        {
            s.Level = levelHistory[read];
            s.Power = powerHistory[read];
            s.Breath = breathHistory[read];
            s.TempoConfidence = confidenceHistory[read];
            s.Period = tempoPeriod;
            s.GridTime = tempoGrid > 0 ? tempoGrid + lat : 0;
            for (int i = 0; i < nb; i++) s.Bands[i] = bandHistory[read * nb + i];
            if (soundHistory[read]) s.LastSoundTime = heardAt;
            if (beat is { } b) s.Kicks.Add(b.time + lat, b.strength);
            if (accent is { } a) s.Accents.Add(a.time + lat, a.strength);
        });
    }
}
