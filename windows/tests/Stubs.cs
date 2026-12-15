namespace BeatBorder;

/// Test stand-in for Native.cs's OS accessibility checks. The pure engine only reads these flags.
static class SystemInfo
{
    public static bool ReduceMotion => false;
    public static bool EnergySaver => false;
}
