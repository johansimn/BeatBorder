using System;
using System.Collections.Generic;
using System.Linq;
using System.Numerics;
using System.Threading;

namespace BeatBorder;

/// Owns the animation state (gradient rotation, palette crossfades, beat envelope). A port of the Mac
/// app's LightEngine.swift. `Frame` runs on the render thread only; the palette setters may be called
/// from any thread.
///
/// Times passed to `Frame` are display times (when the frame will be on the glass). Beats are stamped
/// for when they're heard, so comparing the two puts the flash on the sound.
sealed class LightEngine
{
    public static readonly Vector3[] FallbackPalette = { ColorMath.Hex(0x7F5AF0), ColorMath.Hex(0x2CB1FF), ColorMath.Hex(0xFF6AD5) };
    public const int LutSize = 256;

    readonly object paletteGate = new();
    List<Vector3> targetColors = new();
    List<Palette.Region> albumPalette = new();
    AnimationMode ringMode = AnimationMode.MusicSync;
    bool balancesAlbumColors;
    OKLab[] lutTarget = Array.Empty<OKLab>();
    float paletteLuminance = 0.6f;
    bool paletteIsRed;

    OKLab[] lutNow;
    int lutVersion;

    double lastTime;
    double phase, travel, clock, colorStep, colorStepTarget;
    float streaks = 1, level, master, kick;
    double tempo;
    readonly float[] eq = new float[24];
    readonly float[] eqSlow = new float[24];
    float eqAmount;
    float shortPower, longPower;
    double musicSince = -1, lastMusic = -100, lastDrop = -100;
    float drop;
    float rest = 1;
    long awakeUntilBits = BitConverter.DoubleToInt64Bits(0);

    double attackTime = -100;
    float attackStrength;
    double lastKickSeen = -100;
    float kickStrength = 0.7f;
    double lastGridIndex = double.NaN;
    byte gridHits;
    int gridHitCount, gridMissRun;
    float smoothedPulse;
    double predictedUpTo;
    double? pendingPattern;
    int patternMisses;

    FlashGovernor flash = new();
    readonly BeatSnapshot beat = new();
    LightFrame frame = new();

    bool reduceMotion;
    bool energySaver;
    double systemChecked = -100;

    /// How often the renderer should draw right now. 0 means nothing is moving.
    public float WantedFrameRate { get; private set; } = 60;
    /// Whether beat-synced audio is currently driving the light.
    public bool HearingMusic { get; private set; }
    /// 0 when the light has fully faded out.
    public float Master => master;

    public LightEngine()
    {
        SetPalette(FallbackPalette);
        lock (paletteGate) lutNow = (OKLab[])lutTarget.Clone();
        lutVersion = 1;
    }

    float GridHitRate => gridHitCount < 4 ? 0 : (float)System.Numerics.BitOperations.PopCount(gridHits) / Math.Min(gridHitCount, 8);

    void RecordGridHit(bool hit)
    {
        gridHits = (byte)((gridHits << 1) | (hit ? 1 : 0));
        gridHitCount++;
        gridMissRun = hit ? 0 : gridMissRun + 1;
    }

    /// Keep drawing until `time` even though nothing is heard yet (sound captured before it's heard).
    public void StayAwake(double time)
    {
        long cur, next;
        do
        {
            cur = Interlocked.Read(ref awakeUntilBits);
            if (BitConverter.Int64BitsToDouble(cur) >= time) return;
            next = BitConverter.DoubleToInt64Bits(time);
        } while (Interlocked.CompareExchange(ref awakeUntilBits, next, cur) != cur);
    }

    public void SetPalette(IEnumerable<Vector3> palette)
    {
        var p = palette.ToList();
        if (p.Count == 0) p = FallbackPalette.ToList();
        if (p.Count > 6) p = p.Take(6).ToList();
        var mode = Settings.Current.Mode;
        lock (paletteGate)
        {
            if (!balancesAlbumColors && p.SequenceEqual(targetColors) && ringMode == mode) return;
            balancesAlbumColors = false;
            albumPalette = new();
            targetColors = p;
            ringMode = mode;
            SetRing(CurrentRing());
        }
    }

    public void SetAlbumPalette(List<Palette.Region> palette)
    {
        if (palette.Count == 0) return;
        var mode = Settings.Current.Mode;
        lock (paletteGate)
        {
            if (balancesAlbumColors && palette.SequenceEqual(albumPalette) && ringMode == mode) return;
            balancesAlbumColors = true;
            albumPalette = palette.ToList();
            ringMode = mode;
            SetRing(CurrentRing());
        }
    }

    /// Caller holds paletteGate. The ring for the current look: a full palette cycle for the neon
    /// modes, or Lumn's two-colour 60/40 gradient.
    OKLab[] CurrentRing()
    {
        if (balancesAlbumColors)
            return ringMode == AnimationMode.Lumn ? LumnRing(albumPalette.Select(r => r.Lab).ToList()) : Palette.Ring(albumPalette, LutSize);
        return ringMode == AnimationMode.Lumn ? LumnRing(targetColors.Select(OKLab.FromSrgb).ToList()) : Ring(targetColors);
    }

    /// Lumn's two-colour gradient: primary holds 60% of the rim, secondary 40%, with short OKLab
    /// transitions and a smooth wrap. Matches LightEngine.lumnRing on macOS.
    static readonly OKLab LumnFallback = OKLab.FromDisplayP3(new Vector3(0.5f, 0.4f, 1f));   // ≈ (0.626, 0.066, −0.220)

    static OKLab[] LumnRing(List<OKLab> labs)
    {
        var primary = labs.Count > 0 ? labs[0] : LumnFallback;
        var secondary = labs.Count > 1 ? labs[1] : primary;
        var ring = new OKLab[LutSize];
        for (int i = 0; i < LutSize; i++)
        {
            float f = (float)i / LutSize;
            float d = Math.Min(f, 1 - f);
            float x = Math.Clamp((d - 0.26f) / 0.08f, 0, 1);
            ring[i] = primary.Mix(secondary, x * x * (3 - 2 * x));
        }
        return ring;
    }

    void SetRing(OKLab[] ring)
    {
        lutTarget = ring;
        var lin = ring.Select(c => c.LinearRgb).ToArray();
        paletteLuminance = lin.Average(c => 0.2126f * c.X + 0.7152f * c.Y + 0.0722f * c.Z);
        paletteIsRed = lin.Any(c => c.X / Math.Max(c.X + c.Y + c.Z, 1e-4f) >= 0.8f);
    }

    static OKLab[] Ring(List<Vector3> colors)
    {
        var labs = colors.Select(OKLab.FromSrgb).ToArray();
        int n = labs.Length;
        var ring = new OKLab[LutSize];
        for (int i = 0; i < LutSize; i++)
        {
            float f = (float)i / LutSize * n;
            int i0 = (int)f % n, i1 = ((int)f + 1) % n;
            float x = Math.Clamp((f - (int)f - 0.25f) / 0.5f, 0, 1);
            ring[i] = labs[i0].Mix(labs[i1], x * x * (3 - 2 * x));
        }
        return ring;
    }

    /// Advances the animation to display time `now` and returns the frame. Render thread only.
    public LightFrame Frame(double now)
    {
        if (lastTime != 0 && now <= lastTime) return frame;
        double dt = lastTime == 0 || now - lastTime > 0.25 ? 1.0 / 60 : now - lastTime;
        lastTime = now;

        var s = Settings.Current;
        var mode = s.Mode;
        if (now - systemChecked > 1)
        {
            systemChecked = now;
            reduceMotion = SystemInfo.ReduceMotion;
            energySaver = SystemInfo.EnergySaver;
        }
        bool gentle = s.ReduceFlashing || reduceMotion;

        if (mode != ringMode)
            lock (paletteGate) { ringMode = mode; SetRing(CurrentRing()); }

        OKLab[] target; float paletteLum; bool paletteRed;
        lock (paletteGate) { target = lutTarget; paletteLum = paletteLuminance; paletteRed = paletteIsRed; }

        // Song-to-song crossfade of the whole rim, stop by stop in OKLab.
        float colorRate = (float)(1 - Math.Exp(-dt / 0.3));
        bool colorsMoving = false;
        if (lutNow.Length != target.Length) { lutNow = (OKLab[])target.Clone(); colorsMoving = true; }
        else
        {
            for (int i = 0; i < lutNow.Length; i++)
            {
                OKLab a = lutNow[i], b = target[i];
                if (MathF.Abs(a.L - b.L) + MathF.Abs(a.A - b.A) + MathF.Abs(a.B - b.B) < 0.002f)
                {
                    if (a != b) { lutNow[i] = b; colorsMoving = true; }
                    continue;
                }
                colorsMoving = true;
                lutNow[i] = a.Mix(b, colorRate);
            }
        }
        if (colorsMoving) lutVersion++;

        float fadeTarget = s.Enabled ? 1 : 0;
        master += (fadeTarget - master) * (float)(1 - Math.Exp(-dt / 0.3));
        if (MathF.Abs(master - fadeTarget) < 0.001f) master = fadeTarget;

        BeatState.Read(beat);
        if (!float.IsFinite(beat.Level)) beat.Level = 0;
        if (!float.IsFinite(beat.Breath)) beat.Breath = 0;
        if (!float.IsFinite(beat.Power)) beat.Power = 0;
        float punch = (float)s.Sensitivity;
        float punchGain = Math.Min(punch / 0.3f, 1);
        bool extreme = s.Quality == Quality.Extreme;
        bool lumn = mode == AnimationMode.Lumn;
        bool constellation = mode == AnimationMode.Constellation;
        float pulse = 0, accent = 0, targetLevel = 0;
        HearingMusic = mode.NeedsBeat() && now - beat.LastSoundTime < 1.0;
        if (!HearingMusic) tempo = 0;

        if (HearingMusic)
        {
            lastMusic = now;
            double t = now;
            double ahead = 0.5 * Math.Min(dt, 1.0 / 30);
            float baseDecay = extreme ? 0.085f + 0.045f * punch : 0.11f + 0.055f * punch;
            double activePeriod = beat.TempoConfidence > 0.45f && beat.Period > 0.25 ? beat.Period : tempo;
            float decay = activePeriod > 0 ? Math.Min(baseDecay, (float)Math.Min(0.24, Math.Max(0.08, activePeriod * 0.32))) : baseDecay;
            if (lumn) decay = Math.Min(0.26f, Math.Max(0.12f, decay * 1.3f));

            bool gridOK = beat.TempoConfidence > 0.45f && beat.Period > 0.25 && beat.GridTime > 0;
            if (gridOK)
            {
                double index = Math.Floor((t + ahead - beat.GridTime) / beat.Period);
                double g = beat.GridTime + index * beat.Period;
                if (index != lastGridIndex)
                {
                    if (double.IsFinite(lastGridIndex)) RecordGridHit(beat.BeatNear(g - beat.Period, 0.07) != null);
                    lastGridIndex = index;
                    bool predicting = beat.TempoConfidence > 0.6f && GridHitRate >= 0.75f && gridMissRun < 2;
                    if (predicting && Math.Abs(g - attackTime) > 0.07)
                    {
                        attackTime = g;
                        attackStrength = kickStrength;
                        kick = Math.Min(kick + 0.38f * attackStrength * (0.6f + punch) * punchGain, 1.2f);
                        colorStepTarget += (0.045 + 0.06 * attackStrength) * (0.6 + punch) * punchGain;
                    }
                }
            }
            else
            {
                gridHits = 0; gridHitCount = 0; gridMissRun = 0; lastGridIndex = double.NaN;
            }
            // A repeating kick pattern is a stronger cue than a confident tempo: half-time trap
            // grooves can keep confidence below 0.45 while their kicks repeat exactly. Predict
            // those repeats early, so the flash does not wait for the detector's 10-30 ms lag.
            if (beat.TempoConfidence > 0.2f && beat.Period > 0.25 && patternMisses < 2) PredictPattern(t + ahead);
            if (pendingPattern is double pp && t - pp > 0.12)
            {
                if (beat.BeatNear(pp, 0.07) == null) patternMisses++; else patternMisses = 0;
                pendingPattern = null;
            }
            if (beat.LatestBeat(t + ahead) is { } d && d.time > lastKickSeen)
            {
                lastKickSeen = d.time;
                kickStrength += 0.25f * (d.strength - kickStrength);
                if (patternMisses >= 2 && PatternRepeats(d.time)) patternMisses = 0;
                if (Math.Abs(d.time - attackTime) > 0.07 && d.time > attackTime)
                {
                    attackTime = d.time;
                    attackStrength = d.strength;
                    kick = Math.Min(kick + 0.55f * d.strength * (0.6f + punch) * punchGain, 1.2f);
                    colorStepTarget += (0.05 + 0.08 * d.strength) * (0.6 + punch) * punchGain * (extreme ? 1.4 : 1);
                }
            }
            if (t + ahead >= attackTime && t - attackTime < 1)
            {
                float since = Math.Max((float)(t - attackTime), 0);
                float peak = Math.Min((extreme ? 0.62f : 0.54f) + 0.78f * attackStrength * (0.65f + 0.55f * punch), 1) * punchGain;
                pulse = peak * MathF.Exp(-since / decay);
            }

            tempo = beat.TempoConfidence > 0.45f && beat.Period > 0.25 ? beat.Period : 0;
            if (!lumn && beat.Accents.Latest(t) is { } a && t - a.time < 0.6)
                accent = a.strength * MathF.Exp(-(float)(t - a.time) / 0.11f);
            targetLevel = 0.5f * beat.Breath + 0.5f * beat.Level * beat.Level;

            // Lumn's ambient wash and the Constellation star field do not use the 24-band
            // equalizer; skip those 24 smoothed followers.
            if (!lumn && !constellation)
            {
                float up = (float)(1 - Math.Exp(-dt / (extreme ? 0.008 : 0.02)));
                float down = (float)(1 - Math.Exp(-dt / (extreme ? 0.09 : 0.14)));
                float slow = (float)(1 - Math.Exp(-dt / 0.25));
                for (int i = 0; i < 24; i++)
                {
                    float v = float.IsFinite(beat.Bands[i]) ? beat.Bands[i] : 0;
                    eqSlow[i] += (v - eqSlow[i]) * slow;
                    if (extreme && !gentle) v = Math.Min(v + 1.2f * Math.Max(v - eqSlow[i], 0), 1);
                    eq[i] += (v - eq[i]) * (v > eq[i] ? up : down);
                }
            }

            if (musicSince < 0)
            {
                musicSince = now;
                shortPower = beat.Power;
                longPower = beat.Power;
            }
            shortPower += (beat.Power - shortPower) * (float)(1 - Math.Exp(-dt / 0.4));
            longPower += (beat.Power - longPower) * (float)(1 - Math.Exp(-dt / 6));
            float rise = 10 * MathF.Log10(Math.Max(shortPower, 1e-9f) / Math.Max(longPower, 1e-9f));
            if (now - musicSince > 4 && rise > 4 && now - lastDrop > 8 && !gentle)
            {
                drop = 1;
                lastDrop = now;
            }
        }
        else if (mode != AnimationMode.Still && !reduceMotion)
        {
            double rate = mode == AnimationMode.Idle ? 0.09 : 0.18;
            targetLevel = (float)(0.5 + 0.5 * Math.Sin(now * 2 * Math.PI * rate)) * 0.5f;
        }

        bool resting = mode.NeedsBeat() && !HearingMusic && now - lastMusic > 8;
        rest += ((resting ? 1 : 0) - rest) * (float)(1 - Math.Exp(-dt / (resting ? 0.8 : 0.15)));
        if (resting && rest > 0.995f) rest = 1;
        if (!resting && rest < 0.005f) rest = 0;
        targetLevel += (0.22f - targetLevel) * rest;
        double motion = 1 - rest;

        if (!HearingMusic || lumn || constellation)
        {
            float fall = (float)(1 - Math.Exp(-dt / 0.3));
            for (int i = 0; i < 24; i++) { eq[i] -= eq[i] * fall; eqSlow[i] -= eqSlow[i] * fall; }
            if (lumn || constellation) eqAmount = 0;
            if (!HearingMusic) musicSince = -1;
        }
        drop *= (float)Math.Exp(-dt / 1.2);
        bool sounding = HearingMusic && now - beat.LastSoundTime < 0.15;
        if (!lumn && !constellation)
            eqAmount += ((s.Equalizer && sounding ? 1 : 0) - eqAmount) * (float)(1 - Math.Exp(-dt / (sounding ? 0.5 : 0.12)));
        if (eqAmount < 0.001f) eqAmount = 0;
        colorStep += (colorStepTarget - colorStep) * (1 - Math.Exp(-dt / 0.12));
        if (colorStepTarget > 1000) { colorStepTarget -= 1000; colorStep -= 1000; }

        double levelTau = targetLevel > level ? 0.03 : 0.18;
        level += (targetLevel - level) * (float)(1 - Math.Exp(-dt / levelTau));
        kick *= (float)Math.Exp(-dt / 0.35);
        if (kick < 0.001f) kick = 0;

        double speed = reduceMotion ? 0 : (mode.FlowSpeed() + kick * ((lumn || constellation) ? 0.08 : 0.15)) * motion;
        phase = (phase + dt * speed) % 1;
        // Lumn has no comets, but its travelling glow lobes use travel. Constellation uses the
        // same travel clock for its shooting star and star-field drift (plus the music clock for
        // twinkle and drift, sped up by kicks).
        if (lumn || constellation)
        {
            double travelSpeed = reduceMotion ? 0 : (mode.TravelSpeed() + kick * 0.20 + drop * 0.15) * motion;
            travel = (travel + dt * travelSpeed) % 1;
            if (constellation)
            {
                double starRate = reduceMotion ? 0 : (0.9 + kick * 1.4 + drop * 0.5) * motion;
                clock += dt * starRate;
            }
        }
        else
        {
            double baseTravel = tempo > 0 ? (1 / tempo) / 48 : mode.TravelSpeed();
            double travelSpeed = reduceMotion ? 0 : (baseTravel + kick * 0.5 + drop * 0.5) * motion;
            travel = (travel + dt * travelSpeed) % 1;
            float highs = 0;
            for (int i = 16; i < 24; i++) highs += eq[i];
            highs /= 8;
            double flowRate = extreme && tempo > 0 ? (1 / tempo) / 0.9 / 2 : 1 + 1.8 * highs * eqAmount;
            if (mode != AnimationMode.Still && !reduceMotion) clock += dt * flowRate * motion;
        }
        streaks += (((s.MovingLights && !lumn) ? 1 : 0) - streaks) * (float)(1 - Math.Exp(-dt / 0.4));

        if (gentle)
        {
            float a = (float)(1 - Math.Exp(-dt / 0.07));
            smoothedPulse += (pulse - smoothedPulse) * (pulse > smoothedPulse ? a : 1);
            pulse = smoothedPulse;
        }
        else if (lumn || constellation)
        {
            // Lumn and Constellation breathe in over ~45 ms so beats swell rather than flash.
            float a = (float)(1 - Math.Exp(-dt / 0.045));
            smoothedPulse += (pulse - smoothedPulse) * (pulse > smoothedPulse ? a : 1);
            pulse = smoothedPulse;
        }
        else smoothedPulse = pulse;

        var f = new LightFrame
        {
            Lut = lutNow,
            LutVersion = lutVersion,
            Intensity = (float)s.Intensity * master,
            Thickness = (float)s.Thickness,
            Phase = (float)((phase + colorStep) % 1),
            ClockValue = (float)(clock % 10000),
            Pulse = pulse,
            Level = level,
            Travel = (float)travel,
            Accent = accent,
            Streaks = streaks,
            Drop = drop,
            EqAmount = (lumn || constellation) ? 0 : eqAmount * (extreme ? 1 : 0.5f + 0.5f * punch),
            Quality = s.Quality.Level(),
            Lumn = lumn,
            Constellation = constellation,
            ProportionalAlbumColor = balancesAlbumColors,
        };
        Array.Copy(eq, f.Eq, 24);
        // Photosensitivity: never more than three flashes a second (WCAG 2.3.1).
        flash.Limit(f, now, paletteLum, paletteRed, gentle);
        frame = f;

        bool fading = master != fadeTarget;
        // Chosen cap; Infinite leaves it to the display (Overlay paces to the compositor).
        float maxRate = s.FrameRateLimit.Fps() ?? 1000f;
        bool breathing = !HearingMusic && mode != AnimationMode.Still && !reduceMotion && rest < 1;
        bool settling = eqAmount > 0.003f || kick > 0.003f || drop > 0.01f || pulse > 0.003f || accent > 0.003f
            || (!breathing && MathF.Abs(level - targetLevel) > 0.003f)
            || MathF.Abs(streaks - ((s.MovingLights && !lumn) ? 1 : 0)) > 0.003f || Math.Abs(colorStepTarget - colorStep) > 0.001
            || (rest > 0 && rest < 1);
        double awakeUntil = BitConverter.Int64BitsToDouble(Interlocked.Read(ref awakeUntilBits));
        if (HearingMusic || fading || colorsMoving || settling || now < awakeUntil) WantedFrameRate = maxRate;
        else if (master == 0 || mode == AnimationMode.Still || reduceMotion || rest == 1) WantedFrameRate = 0;
        else WantedFrameRate = Math.Min(maxRate, mode == AnimationMode.Flow ? 30 : 20);
        if (energySaver) WantedFrameRate = Math.Min(WantedFrameRate, 30);
        return frame;
    }

    bool PatternRepeats(double k)
    {
        foreach (double bars in new[] { 4.0, 2.0 })
        {
            double L = bars * beat.Period;
            if (beat.BeatNear(k - L, 0.035) != null && beat.BeatNear(k - 2 * L, 0.035) != null) return true;
        }
        return false;
    }

    void PredictPattern(double limit)
    {
        double from = Math.Max(predictedUpTo, limit - 0.1);
        predictedUpTo = limit;
        (double time, float strength)? due = null;
        for (int i = 0; i < beat.Kicks.Count; i++)
        {
            double k = beat.Kicks.Times[i];
            if (k <= -99) continue;
            foreach (double bars in new[] { 4.0, 2.0 })
            {
                double L = bars * beat.Period;
                double p = k + L;
                if (!(p > from && p <= limit)) continue;
                if (beat.BeatNear(k - L, 0.035) != null && (due == null || p < due.Value.time))
                    due = (p, beat.Kicks.Strengths[i]);
            }
        }
        if (due is not { } d || !(Math.Abs(d.time - attackTime) > 0.07 && d.time > attackTime)) return;
        attackTime = d.time;
        attackStrength = d.strength;
        pendingPattern = d.time;
    }
}

/// Keeps the light within the WCAG 2.3.1 general and red flash thresholds: at most three flashes in
/// any second. Port of the Mac app's FlashGovernor.
sealed class FlashGovernor
{
    readonly List<double> transitions = new();
    int direction;
    float high, low;
    bool started, suppressing;
    readonly List<(double time, float value)> recent = new();

    static float Smooth(float a, float b, float x)
    {
        float t = Math.Clamp((x - a) / (b - a), 0, 1);
        return t * t * (3 - 2 * t);
    }

    public static float Luminance(LightFrame f, float k = 1, float paletteLuminance = 1)
    {
        if (f.Constellation)
        {
            // Sparse stars and thin links: estimate the brightest local star cluster.
            float star = 0.18f + 0.34f * f.Pulse * k + 0.10f * f.Level * k + 0.12f * f.Drop * k;
            float cv = Math.Clamp(star, 0, 1) * 0.62f;
            return OKLab.Linear(cv) * paletteLuminance;
        }
        if (f.Lumn)
        {
            float thr = 0.075f * (1 + 0.26f * f.Pulse * k + 0.05f * f.Level * k + 0.12f * f.Drop * k);
            const float dl = 0.018f;
            float cut = 1 - Smooth(0.86f, 1.42f, dl / thr);
            float thin = MathF.Exp(-dl / (thr * 0.018f));
            float wash = MathF.Exp(-MathF.Max(dl - thr * 0.056f, 0) / (thr * 0.071f));
            float halo = 0.06f * MathF.Exp(-dl / (thr * 0.35f));
            float profile = cut * (0.90f * thin + 1.85f * wash + halo);
            float drv = 0.62f + 0.95f * f.Pulse * k + 0.16f * f.Level * k + 0.25f * f.Drop * k;
            float lumnGain = profile * f.Intensity * drv * 1.90f;
            float a = 0.98f * (1 - MathF.Exp(-lumnGain * 1.85f));
            float v = MathF.Min(1 - MathF.Exp(-lumnGain * 1.8f), a);
            return OKLab.Linear(v) * paletteLuminance;
        }
        const float d = 0.3f;
        float beatSwell = 1 + 0.32f * f.Pulse * k + 0.07f * f.Level * k + 0.14f * f.Drop * k;
        float near = MathF.Exp(-d / (0.16f * beatSwell));
        float haze = MathF.Exp(-d / (0.42f * beatSwell));
        float bloom = MathF.Exp(-d / (0.7f * beatSwell)) * 0.14f;
        float eqMax = 0;
        foreach (var v in f.Eq) eqMax = Math.Max(eqMax, v);
        float eqGain = 1 + (0.3f + 1.4f * eqMax - 1) * f.EqAmount * k;
        float lw = f.Streaks;
        float beatWave = 1 + 0.28f * f.Pulse * k;
        float extra = 0.55f * lw + 1.45f * f.Pulse * k + 0.35f * f.Level * k + 0.85f * f.Accent * lw * k + 1.1f * f.Drop * k;
        float drive = 0.28f + 1.85f * MathF.Tanh(extra * 0.58f);
        float g = (near * 0.78f * beatWave * eqGain + haze * 0.30f + bloom) * f.Intensity * drive;
        float v2 = 0.95f * (1 - MathF.Exp(-g * 1.62f));
        return OKLab.Linear(v2) * paletteLuminance;
    }

    static void Scale(LightFrame f, float cap, float weight)
    {
        if (Luminance(f, 1, weight) <= cap) return;
        float lo = 0, hi = 1;
        for (int i = 0; i < 12; i++)
        {
            float mid = (lo + hi) / 2;
            if (Luminance(f, mid, weight) > cap) hi = mid; else lo = mid;
        }
        f.Pulse *= lo; f.Accent *= lo; f.Drop *= lo; f.Level *= lo; f.EqAmount *= lo;
    }

    public void Limit(LightFrame f, double now, float lum, bool red, bool gentle)
    {
        float weight = red ? 1 : lum;
        const float step = 0.1f;
        transitions.RemoveAll(t => now - t >= 1.0);

        if (gentle)
        {
            recent.RemoveAll(r => now - r.time >= 1.0);
            if (recent.Count > 0) Scale(f, recent.Min(r => r.value) + 0.07f, weight);
        }
        float b = Luminance(f, 1, weight);
        if (gentle) recent.Add((now, b));
        if (!started) { started = true; high = b; low = b; }

        switch (direction)
        {
            case 1:
                high = Math.Max(high, b);
                if (high - b >= step && b < 0.8f) { transitions.Add(now); direction = -1; low = b; }
                break;
            case -1:
                low = Math.Min(low, b);
                if (suppressing && b - low < step * 0.95f) suppressing = false;
                if (b - low >= step && low < 0.8f)
                {
                    if (suppressing || transitions.Count + 2 > 7)
                    {
                        suppressing = true;
                        Scale(f, low + step * 0.95f, weight);
                    }
                    else { transitions.Add(now); direction = 1; high = b; }
                }
                break;
            default:
                high = Math.Max(high, b); low = Math.Min(low, b);
                if (high - low >= step && low < 0.8f)
                {
                    transitions.Add(now);
                    if (b >= high) { direction = 1; high = b; } else { direction = -1; low = b; }
                }
                break;
        }
    }
}
