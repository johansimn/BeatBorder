using System;
using System.IO;
using System.IO.Compression;
using System.Numerics;
using System.Runtime.InteropServices;
using System.Text.Json;

namespace BeatBorder;

/// `render <frames.json> <outdir>`: draws tools/parity frame specs with RimRaster into premultiplied
/// RGBA PNGs (the same layout as tools/parity/macrender), so compare.py can diff Windows against
/// the Mac's Metal shader.
static class ParityRender
{
    public static unsafe int Run(string specPath, string outDir)
    {
        Directory.CreateDirectory(outDir);
        using var doc = JsonDocument.Parse(File.ReadAllText(specPath));
        foreach (var spec in doc.RootElement.GetProperty("frames").EnumerateArray())
        {
            float N(string k, float d = 0) => spec.TryGetProperty(k, out var v) ? v.GetSingle() : d;
            int w = spec.GetProperty("width").GetInt32(), h = spec.GetProperty("height").GetInt32();
            string modeName = spec.GetProperty("mode").GetString()!;
            var mode = modeName == "lumn" ? AnimationMode.Lumn
                     : modeName == "constellation" ? AnimationMode.Constellation : AnimationMode.MusicSync;
            var raster = new RimRaster(w, h, N("scale", 1), N("thickness", 60), mode);
            var lut = new OKLab[256];
            int i = 0;
            foreach (var c in spec.GetProperty("lut").EnumerateArray())
            {
                lut[i++] = OKLab.FromSrgb(new Vector3(c[0].GetSingle(), c[1].GetSingle(), c[2].GetSingle()));
            }
            var eq = new float[24];
            i = 0;
            foreach (var b in spec.GetProperty("eq").EnumerateArray()) { if (i < 24) eq[i++] = b.GetSingle(); }
            var f = new LightFrame
            {
                Lut = lut, LutVersion = 1, Intensity = N("intensity"), Thickness = N("thickness", 60),
                Phase = N("phase"), ClockValue = N("clock"), Pulse = N("pulse"), Level = N("level"),
                Travel = N("travel"), Accent = N("accent"), Streaks = N("streaks", 1), Drop = N("drop"),
                EqAmount = N("eqAmount"), Eq = eq, Quality = (int)N("quality", 2),
                Lumn = mode == AnimationMode.Lumn, Constellation = mode == AnimationMode.Constellation,
            };
            var prop = typeof(LightFrame).GetField("ProportionalAlbumColor");
            prop?.SetValue(f, N("proportional") > 0.5f);
            raster.Prepare(f);
            var rgba = new byte[w * h * 4];
            for (int s = 0; s < raster.Strips.Length; s++)
            {
                var (x0, y0, sw, sh) = raster.Strips[s];
                var buf = new uint[sw * sh];
                fixed (uint* p = buf) raster.Render(s, (IntPtr)p);
                for (int y = 0; y < sh; y++)
                {
                    for (int x = 0; x < sw; x++)
                    {
                        uint v = buf[y * sw + x];
                        int o = ((y0 + y) * w + x0 + x) * 4;
                        rgba[o] = (byte)(v >> 16); rgba[o + 1] = (byte)(v >> 8); rgba[o + 2] = (byte)v; rgba[o + 3] = (byte)(v >> 24);
                    }
                }
            }
            WritePng(Path.Combine(outDir, spec.GetProperty("name").GetString() + ".png"), w, h, rgba);
        }
        Console.WriteLine($"windows render: wrote {outDir}");
        return 0;
    }

    static void WritePng(string path, int w, int h, byte[] rgba)
    {
        using var fs = File.Create(path);
        fs.Write(new byte[] { 137, 80, 78, 71, 13, 10, 26, 10 });
        var ihdr = new byte[13];
        BE(ihdr, 0, (uint)w); BE(ihdr, 4, (uint)h);
        ihdr[8] = 8; ihdr[9] = 6;
        Chunk(fs, "IHDR", ihdr);
        using var ms = new MemoryStream();
        using (var z = new ZLibStream(ms, CompressionLevel.Fastest, true))
        {
            for (int y = 0; y < h; y++) { z.WriteByte(0); z.Write(rgba, y * w * 4, w * 4); }
        }
        Chunk(fs, "IDAT", ms.ToArray());
        Chunk(fs, "IEND", Array.Empty<byte>());
    }

    static void BE(byte[] b, int o, uint v) { b[o] = (byte)(v >> 24); b[o + 1] = (byte)(v >> 16); b[o + 2] = (byte)(v >> 8); b[o + 3] = (byte)v; }

    static void Chunk(Stream s, string type, byte[] data)
    {
        var len = new byte[4]; BE(len, 0, (uint)data.Length); s.Write(len);
        var td = new byte[4 + data.Length];
        for (int i = 0; i < 4; i++) td[i] = (byte)type[i];
        Buffer.BlockCopy(data, 0, td, 4, data.Length);
        s.Write(td);
        var crc = new byte[4]; BE(crc, 0, Crc(td)); s.Write(crc);
    }

    static uint Crc(byte[] d)
    {
        uint c = 0xFFFFFFFF;
        foreach (var b in d)
        {
            c ^= b;
            for (int k = 0; k < 8; k++) c = (c & 1) != 0 ? 0xEDB88320 ^ (c >> 1) : c >> 1;
        }
        return ~c;
    }
}
