// The Mac's floating mini player (MiniPlayer.swift): a 320 x 96 pt glass card with the artwork, title,
// artist, progress and transport controls. iOS draws it here, over the light screen; Android has a
// native one that floats over other apps (MiniPlayerWindow.kt), switched by the same setting.

import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:cupertino_ui/cupertino_ui.dart' show CupertinoIcons;
import 'package:flutter/widgets.dart';

import '../../platform/platform.dart';
import '../controller.dart';
import 'controls.dart';
import 'mac_style.dart';
import 'texts.dart';

/// What the card shows (MiniPlayerModel).
class MiniPlayerData {
  const MiniPlayerData({
    this.track,
    this.artwork,
    this.accent = const Color(0xFFFFFFFF),
    this.playerRunning = false,
    this.playerName = 'Spotify',
    this.canOpen = true,
  });

  final TrackInfo? track;
  final ImageProvider? artwork;
  final Color accent;
  final bool playerRunning;
  final String playerName;
  final bool canOpen;
}

class MiniPlayerCard extends StatelessWidget {
  const MiniPlayerCard({
    super.key,
    required this.data,
    required this.nowNs,
    this.onCommand,
    this.onOpen,
    this.onClose,
    this.showClose = false,
    this.glass = true,
  });

  final MiniPlayerData data;

  /// The platform clock now, for the progress (TrackInfo.positionAt).
  final int Function() nowNs;
  final ValueChanged<PlayerCommand>? onCommand;
  final VoidCallback? onOpen;
  final VoidCallback? onClose;
  final bool showClose;

  /// Blur what's behind (Liquid Glass); false draws the flat fill the Mac's offscreen render uses.
  final bool glass;

  static const size = Size(320, 96);

  @override
  Widget build(BuildContext context) {
    final style = MacTheme.of(context);
    final t = data.track;
    final title = t?.title ?? (data.playerRunning ? Texts.nothingPlaying : Texts.notOpen(data.playerName));
    final card = Padding(
      padding: const EdgeInsets.all(12),
      child: Row(crossAxisAlignment: CrossAxisAlignment.center, children: [
        _Artwork(artwork: data.artwork, accent: data.accent),
        const SizedBox(width: 12),
        Expanded(
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(title, maxLines: 1, overflow: TextOverflow.ellipsis, style: style.text(13, weight: FontWeight.w600)),
            const SizedBox(height: 4),
            Text(t?.artist ?? Texts.appName,
                maxLines: 1, overflow: TextOverflow.ellipsis, style: style.text(11, color: style.secondaryLabel)),
            if (t != null) ...[
              const SizedBox(height: 4),
              _Progress(track: t, accent: data.accent, nowNs: nowNs),
              const SizedBox(height: 4 + 1),
              _Controls(playing: t.isPlaying, onCommand: onCommand),
            ] else if (!data.playerRunning && data.canOpen) ...[
              const SizedBox(height: 6),
              _SmallButton(Texts.openPlayer(data.playerName), onPressed: onOpen),
            ],
          ]),
        ),
      ]),
    );
    const radius = BorderRadius.all(Radius.circular(22));
    // Liquid Glass tinted with the accent (MiniPlayerChrome); without [glass], the flat fill the Mac's
    // offscreen render stands in for it with (white 0.13 at 86 %), in both appearances.
    final fill = glass
        ? Color.alphaBlend(data.accent.withValues(alpha: 0.18 * 0.5), style.dark ? const Color(0xDB212121) : const Color(0xD9F5F5F5))
        : const Color(0xDB222222);
    Widget chrome = DecoratedBox(
      decoration: BoxDecoration(
        borderRadius: radius,
        color: fill,
        border: glass ? Border.all(color: style.dark ? const Color(0x26FFFFFF) : const Color(0x33FFFFFF), width: 0.5) : null,
      ),
      child: card,
    );
    if (glass) {
      chrome = ClipRRect(
        borderRadius: radius,
        child: BackdropFilter(filter: ui.ImageFilter.blur(sigmaX: 18, sigmaY: 18), child: chrome),
      );
    }
    return Semantics(
      container: true,
      label: 'BeatBorder mini player',
      child: SizedBox(
        width: size.width,
        child: Stack(clipBehavior: Clip.none, children: [
          chrome,
          if (showClose && onClose != null)
            Positioned(
              left: 6,
              top: 6,
              child: Semantics(
                container: true,
                button: true,
                label: Texts.hideMiniPlayer,
                excludeSemantics: true,
                child: GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTap: onClose,
                  child: Padding(
                    padding: const EdgeInsets.all(2),
                    child: Icon(CupertinoIcons.xmark_circle_fill, size: 16, color: style.secondaryLabel),
                  ),
                ),
              ),
            ),
        ]),
      ),
    );
  }
}

class _Artwork extends StatelessWidget {
  const _Artwork({required this.artwork, required this.accent});
  final ImageProvider? artwork;
  final Color accent;

  @override
  Widget build(BuildContext context) {
    final style = MacTheme.of(context);
    const r = BorderRadius.all(Radius.circular(12));
    return ExcludeSemantics(
      child: Container(
        width: 70,
        height: 70,
        decoration: BoxDecoration(
          borderRadius: r,
          boxShadow: [BoxShadow(color: accent.withValues(alpha: 0.45), blurRadius: 10)],
        ),
        child: ClipRRect(
          borderRadius: r,
          child: artwork == null
              ? ColoredBox(
                  color: style.quaternaryFill,
                  child: Center(child: Icon(CupertinoIcons.music_note, size: 22, color: style.secondaryLabel)),
                )
              : Image(image: artwork!, fit: BoxFit.cover, gaplessPlayback: true),
        ),
      ),
    );
  }
}

/// Ticks once a second while playing; a paused track shows a still bar.
class _Progress extends StatefulWidget {
  const _Progress({required this.track, required this.accent, required this.nowNs});
  final TrackInfo track;
  final Color accent;
  final int Function() nowNs;

  @override
  State<_Progress> createState() => _ProgressState();
}

class _ProgressState extends State<_Progress> {
  Timer? _timer;

  @override
  void initState() {
    super.initState();
    _schedule();
  }

  @override
  void didUpdateWidget(_Progress old) {
    super.didUpdateWidget(old);
    if (old.track.isPlaying != widget.track.isPlaying) _schedule();
  }

  void _schedule() {
    _timer?.cancel();
    _timer = widget.track.isPlaying ? Timer.periodic(const Duration(seconds: 1), (_) => setState(() {})) : null;
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final style = MacTheme.of(context);
    final t = widget.track;
    final pos = t.positionAt(widget.nowNs()).inMicroseconds / 1e6;
    final duration = t.duration.inMicroseconds / 1e6;
    final frac = duration > 0 ? (pos / duration).clamp(0.0, 1.0) : 0.0;
    final ts = style.text(9, weight: FontWeight.w500, color: style.secondaryLabel, mono: true);
    return Semantics(
      label: Texts.playbackPosition,
      value: '${Texts.time(pos)} of ${Texts.time(duration)}',
      excludeSemantics: true,
      child: Row(children: [
        Text(Texts.time(pos), style: ts),
        const SizedBox(width: 6),
        Expanded(
          child: SizedBox(
            height: 4,
            child: LayoutBuilder(
              builder: (context, c) => Stack(children: [
                DecoratedBox(
                  decoration: BoxDecoration(color: style.label.withValues(alpha: 0.15), borderRadius: BorderRadius.circular(2)),
                  child: const SizedBox.expand(),
                ),
                SizedBox(
                  width: c.maxWidth * frac,
                  height: 4,
                  child: DecoratedBox(decoration: BoxDecoration(color: widget.accent, borderRadius: BorderRadius.circular(2))),
                ),
              ]),
            ),
          ),
        ),
        const SizedBox(width: 6),
        Text(Texts.time(duration), style: ts),
      ]),
    );
  }
}

class _Controls extends StatelessWidget {
  const _Controls({required this.playing, this.onCommand});
  final bool playing;
  final ValueChanged<PlayerCommand>? onCommand;

  @override
  Widget build(BuildContext context) {
    Widget b(IconData icon, String label, double size, PlayerCommand c) => _SymbolButton(
          icon: icon,
          label: label,
          size: size,
          scale: c == PlayerCommand.playPause ? 1.2 : 1.4,
          onTap: onCommand == null ? null : () => onCommand!(c),
        );
    return Row(children: [
      b(CupertinoIcons.backward_fill, Texts.previousTrack, 12, PlayerCommand.previous),
      const SizedBox(width: 18),
      b(playing ? CupertinoIcons.pause_fill : CupertinoIcons.play_fill, playing ? Texts.pause : Texts.play, 15, PlayerCommand.playPause),
      const SizedBox(width: 18),
      b(CupertinoIcons.forward_fill, Texts.nextTrack, 12, PlayerCommand.next),
    ]);
  }
}

class _SymbolButton extends StatelessWidget {
  const _SymbolButton({required this.icon, required this.label, required this.size, this.onTap, this.scale = 1.2});
  final IconData icon;
  final double scale;
  final String label;
  final double size;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final style = MacTheme.of(context);
    return Semantics(
      container: true,
      button: true,
      label: label,
      excludeSemantics: true,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onTap,
        child: SizedBox(
          width: 22,
          height: 18,
          // CupertinoIcons draw these smaller than SF Symbols' semibold ones at the same point size.
          child: Center(child: Icon(icon, size: size * scale, color: style.label)),
        ),
      ),
    );
  }
}

class _SmallButton extends StatelessWidget {
  const _SmallButton(this.title, {this.onPressed});
  final String title;
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) {
    final style = MacTheme.of(context);
    return GestureDetector(
      onTap: onPressed,
      child: Container(
        height: 20,
        padding: const EdgeInsets.symmetric(horizontal: 9),
        decoration: BoxDecoration(color: style.controlFill, borderRadius: BorderRadius.circular(5)),
        alignment: Alignment.center,
        child: Text(title, style: style.text(11)),
      ),
    );
  }
}

/// iOS: the card floating over the app, draggable, shown while the light and the mini player are
/// on (MiniPlayerController.applyVisibility). Tap shows the close button for a few seconds (the
/// Mac shows it on hover); a long press offers Hide Mini Player and Open (the player).
class MiniPlayerOverlay extends StatefulWidget {
  const MiniPlayerOverlay({super.key, required this.controller});
  final BeatBorderController controller;

  @override
  State<MiniPlayerOverlay> createState() => _MiniPlayerOverlayState();
}

class _MiniPlayerOverlayState extends State<MiniPlayerOverlay> {
  Offset? _drag;
  bool _showClose = false;
  Timer? _closeTimer;
  final _stopwatch = Stopwatch()..start();
  int _nsAtStart = 0;

  BeatBorderController get c => widget.controller;

  @override
  void initState() {
    super.initState();
    c.platform.clock().then((v) => _nsAtStart = v.monotonicNs - _stopwatch.elapsedMicroseconds * 1000, onError: (Object _) {});
  }

  @override
  void dispose() {
    _closeTimer?.cancel();
    super.dispose();
  }

  int _now() => _nsAtStart + _stopwatch.elapsedMicroseconds * 1000;

  void _flashClose() {
    _closeTimer?.cancel();
    setState(() => _showClose = true);
    _closeTimer = Timer(const Duration(seconds: 3), () {
      if (mounted) setState(() => _showClose = false);
    });
  }

  void _close() => c.settings.miniPlayer = false;

  Future<void> _menu(BuildContext context, Rect anchor) async {
    final canOpen = c.preferredPlayerName != null;
    final picked = await showMacMenu<int>(context, anchor: anchor, choices: [
      const MacChoice(0, Texts.hideMiniPlayer),
      if (canOpen) MacChoice(1, Texts.openPlayer(c.playerName)),
    ]);
    if (picked == 0) _close();
    if (picked == 1) unawaited(c.openPlayer());
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: c,
      builder: (context, _) {
        final s = c.settings;
        if (!s.miniPlayer || !s.enabled) return const SizedBox.shrink();
        final media = MediaQuery.of(context);
        final screen = media.size;
        final w = MiniPlayerCard.size.width, h = MiniPlayerCard.size.height;
        // Default: the top right, like the Mac's (20 pt from the side, below the status bar).
        final storedX = c.sync.value('miniPlayerX'), storedY = c.sync.value('miniPlayerY');
        var pos = _drag ??
            Offset(storedX is num ? storedX.toDouble() : screen.width - w - 20,
                storedY is num ? storedY.toDouble() : media.padding.top + 12);
        pos = Offset(pos.dx.clamp(8.0, math.max(8.0, screen.width - w - 8)),
            pos.dy.clamp(media.padding.top, math.max(media.padding.top, screen.height - h - media.padding.bottom - 8)));
        final colors = c.albumColors;
        final data = MiniPlayerData(
          track: c.nowPlaying.track,
          artwork: c.nowPlaying.artwork == null ? null : MemoryImage(c.nowPlaying.artwork!),
          accent: colors.isEmpty ? const Color(0xFFFFFFFF) : bbColor(colors.first),
          playerRunning: c.nowPlaying.running,
          playerName: c.playerName,
          canOpen: c.preferredPlayerName != null,
        );
        return Stack(children: [
          Positioned(
            left: pos.dx,
            top: pos.dy,
            child: Builder(builder: (cardContext) {
              return GestureDetector(
                onTap: _flashClose,
                onLongPress: () {
                  final box = cardContext.findRenderObject() as RenderBox?;
                  if (box != null) unawaited(_menu(cardContext, box.localToGlobal(Offset.zero) & box.size));
                },
                onPanUpdate: (d) => setState(() => _drag = pos + d.delta),
                onPanEnd: (_) {
                  final p = _drag;
                  if (p == null) return;
                  c.sync.setValue('miniPlayerX', p.dx);
                  c.sync.setValue('miniPlayerY', p.dy);
                },
                child: MiniPlayerCard(
                  data: data,
                  nowNs: _now,
                  showClose: _showClose,
                  onClose: _close,
                  onOpen: () => unawaited(c.openPlayer()),
                  onCommand: (cmd) => unawaited(c.command(cmd)),
                ),
              );
            }),
          ),
        ]);
      },
    );
  }
}
