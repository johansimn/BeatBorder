using System;

namespace BeatBorder;

/// One frame's worth of lighting parameters, shared by every display.
sealed class LightFrame
{
    /// The palette as a 256-stop ring around the rim, in OKLab.
    public OKLab[] Lut = Array.Empty<OKLab>();
    public int LutVersion;
    public float Intensity;
    public float Thickness = 40;   // points
    public float Phase;
    public float ClockValue;
    public float Pulse;
    public float Level;
    public float Travel;
    public float Accent;
    public float Streaks = 1;
    public float Drop;
    public float EqAmount;
    public float[] Eq = new float[24];
    public int Quality;
    public bool Lumn;
    public bool Constellation;
    /// Album palettes hold each colour's share of the rim, so the travelling lights keep the band's
    /// colour instead of carrying palette colours of their own (Overlay.swift's proportionalAlbumColor).
    public bool ProportionalAlbumColor;

    public LightFrame Clone()
    {
        var f = (LightFrame)MemberwiseClone();
        f.Eq = (float[])Eq.Clone();
        return f;
    }
}
