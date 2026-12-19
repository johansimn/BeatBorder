// PLACEHOLDER — to be replaced by the real renderer (lib/render) and app UI.
//
// What it is: a minimal stand-in for the Android overlay engine's `overlayMain`
// that proves the platform layer end to end. It draws a test pattern — a
// hue-cycling border that follows the screen's real rounded corners, a ring around
// each camera cut-out, a label — and leaves the rest of the screen transparent so
// touches can be checked to pass through. The border thickens with the audio level
// when PCM arrives.
//
// `main()` here is a small platform harness (permissions, light, audio, now
// playing, display, environment, themes) for trying the channels on a device:
//
//   flutter run -t lib/platform/overlay_placeholder.dart
//
// On Android the overlay engine looks up `overlayMain` in the *main* library, so
// this file works as a target on its own; the real app's lib/main.dart must define
//
//   @pragma('vm:entry-point')
//   void overlayMain() { ... }
//
// On iOS (one engine) the harness draws the same pattern inside the app.

import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter/widgets.dart';

import 'platform.dart';

@pragma('vm:entry-point')
void overlayMain() {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(const Directionality(textDirection: TextDirection.ltr, child: OverlayPlaceholder()));
}

/// The test pattern. Transparent except for the edges.
class OverlayPlaceholder extends StatefulWidget {
  const OverlayPlaceholder({super.key, this.listenToAudio = true});

  final bool listenToAudio;

  @override
  State<OverlayPlaceholder> createState() => _OverlayPlaceholderState();
}

class _OverlayPlaceholderState extends State<OverlayPlaceholder> with SingleTickerProviderStateMixin {
  final _platform = beatBorderPlatform;
  late final AnimationController _clock =
      AnimationController(vsync: this, duration: const Duration(seconds: 6))..repeat();
  final _subs = <StreamSubscription<Object?>>[];
  DisplayGeometry? _geometry;
  bool _enabled = true;
  double _level = 0;
  int _chunks = 0;
  int _sampleRate = 0;
  String _label = 'BeatBorder overlay placeholder';

  @override
  void initState() {
    super.initState();
    _platform.display().then((g) => mounted ? setState(() => _geometry = g) : null);
    _platform.settings().then((s) => mounted ? setState(() => _enabled = s['enabled'] == true) : null);
    _subs
      ..add(_platform.displayChanges.listen((g) => setState(() => _geometry = g)))
      ..add(_platform.settingsChanges.listen((c) {
        if (c.changes.containsKey('enabled')) setState(() => _enabled = c.changes['enabled'] == true);
      }))
      ..add(_platform.nowPlayingChanges.listen((s) {
        final t = s.track;
        setState(() => _label = t == null ? 'BeatBorder overlay placeholder' : '${t.title} — ${t.artist}');
      }));
    if (widget.listenToAudio) {
      _subs.add(_platform.pcm.listen((c) {
        var sum = 0.0;
        for (final v in c.frames) {
          sum += v * v;
        }
        final rms = c.frames.isEmpty ? 0.0 : math.sqrt(sum / c.frames.length);
        _chunks++;
        _sampleRate = c.sampleRate;
        _level = math.max(rms * 4, _level * 0.9).clamp(0.0, 1.0);
      }));
    }
  }

  @override
  void dispose() {
    for (final s in _subs) {
      s.cancel();
    }
    _clock.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return IgnorePointer(
      child: AnimatedOpacity(
        // The Mac lets the light fade before removing its windows.
        opacity: _enabled ? 1 : 0,
        duration: const Duration(milliseconds: 900),
        child: AnimatedBuilder(
          animation: _clock,
          builder: (context, _) => CustomPaint(
            size: Size.infinite,
            painter: _PatternPainter(
              geometry: _geometry,
              phase: _clock.value,
              level: _level,
              label: _chunks == 0 ? _label : '$_label\nPCM: $_chunks chunks @ $_sampleRate Hz',
            ),
          ),
        ),
      ),
    );
  }
}

class _PatternPainter extends CustomPainter {
  _PatternPainter({required this.geometry, required this.phase, required this.level, required this.label});

  final DisplayGeometry? geometry;
  final double phase;
  final double level;
  final String label;

  @override
  void paint(Canvas canvas, Size size) {
    final g = geometry;
    final dpr = g?.devicePixelRatio ?? 1;
    final radii = g?.cornerRadii ?? const CornerRadii();
    final width = 10.0 + 26 * level;
    final rect = Offset.zero & size;
    final inner = rect.deflate(width / 2);
    Radius r(double px) => Radius.circular(math.max(px / dpr - width / 2, 0));
    final rrect = RRect.fromRectAndCorners(
      inner,
      topLeft: r(radii.topLeft),
      topRight: r(radii.topRight),
      bottomRight: r(radii.bottomRight),
      bottomLeft: r(radii.bottomLeft),
    );
    final colors = [
      for (var i = 0; i <= 6; i++)
        HSVColor.fromAHSV(1, ((i / 6) * 360 + phase * 360) % 360, 0.85, 1).toColor(),
    ];
    final border = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = width
      ..shader = SweepGradient(colors: colors).createShader(rect);
    canvas.drawRRect(rrect, border);

    // The corner radius the platform reported, drawn as a thin white guide on the true edge.
    final guide = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.5
      ..color = const Color(0xCCFFFFFF);
    Radius gr(double px) => Radius.circular(px / dpr);
    canvas.drawRRect(
      RRect.fromRectAndCorners(rect.deflate(0.75),
          topLeft: gr(radii.topLeft),
          topRight: gr(radii.topRight),
          bottomRight: gr(radii.bottomRight),
          bottomLeft: gr(radii.bottomLeft)),
      guide,
    );

    // Each cut-out (the Mac's notch rect), ringed.
    final ring = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 4
      ..color = const Color(0xFFFFFFFF);
    for (final c in g?.cutouts ?? const <Rect>[]) {
      final lr = Rect.fromLTRB(c.left / dpr, c.top / dpr, c.right / dpr, c.bottom / dpr).inflate(5);
      canvas.drawRRect(RRect.fromRectAndRadius(lr, Radius.circular(math.min(lr.height, lr.width) / 2)), ring);
    }

    String pt(double px) => (px / dpr).toStringAsFixed(1);
    final cut = g == null || g.cutouts.isEmpty
        ? 'no cut-out'
        : '${g.cutoutKind} ${g.cutouts.map((c) => '${pt(c.left)},${pt(c.top)}–${pt(c.right)},${pt(c.bottom)}').join(' ')} pt';
    final info = g == null
        ? 'waiting for display geometry'
        : '${g.widthPx.round()}×${g.heightPx.round()} px · ${g.refreshRate.round()} Hz · '
            'corners ${radii.max.round()} px (${g.cornerSource}, ${g.cornerCurve})\n'
            '$cut · safe top ${pt(g.safeInsets.top)} pt · rotation ${g.rotation}';
    final tp = TextPainter(
      text: TextSpan(
        text: '$label\n$info',
        style: const TextStyle(color: Color(0xFFFFFFFF), fontSize: 12, height: 1.4, shadows: [
          Shadow(blurRadius: 4, color: Color(0xFF000000)),
        ]),
      ),
      textAlign: TextAlign.center,
      textDirection: TextDirection.ltr,
    )..layout(maxWidth: size.width - 48);
    tp.paint(canvas, Offset((size.width - tp.width) / 2, size.height - 150 - tp.height));
  }

  @override
  bool shouldRepaint(_PatternPainter old) =>
      old.phase != phase || old.level != level || old.geometry != geometry || old.label != label;
}

// MARK: Harness

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(const _Harness());
}

class _Harness extends StatefulWidget {
  const _Harness();

  @override
  State<_Harness> createState() => _HarnessState();
}

class _HarnessState extends State<_Harness> {
  final _p = beatBorderPlatform;
  final _subs = <StreamSubscription<Object?>>[];
  PlatformInfo? _info;
  Map<String, Object?> _settings = const {};
  Map<PermissionKind, PermissionStatus> _permissions = const {};
  GlowState? _glow;
  AudioStatus? _audio;
  NowPlayingState? _now;
  EnvironmentState? _env;
  DisplayGeometry? _display;
  String _log = '';

  @override
  void initState() {
    super.initState();
    _load();
    _subs
      ..add(_p.settingsChanges.listen((c) => setState(() => _settings = {..._settings, ...c.changes})))
      ..add(_p.permissionChanges.listen((v) => setState(() => _permissions = v)))
      ..add(_p.glowChanges.listen((v) => setState(() => _glow = v)))
      ..add(_p.audioStatusChanges.listen((v) => setState(() => _audio = v)))
      ..add(_p.nowPlayingChanges.listen((v) => setState(() => _now = v)))
      ..add(_p.environmentChanges.listen((v) => setState(() => _env = v)))
      ..add(_p.displayChanges.listen((v) => setState(() => _display = v)));
  }

  Future<void> _load() async {
    final info = await _p.info();
    final settings = await _p.settings();
    final permissions = await _p.permissions();
    final glow = await _p.glowState();
    final audio = await _p.audioStatus();
    final display = await _p.display();
    final env = await _p.environment();
    if (!mounted) return;
    setState(() {
      _info = info;
      _settings = settings;
      _permissions = permissions;
      _glow = glow;
      _audio = audio;
      _display = display;
      _env = env;
    });
    if (info.capabilities.keepScreenOn) await _p.setKeepScreenOn(settings['enabled'] == true);
  }

  @override
  void dispose() {
    for (final s in _subs) {
      s.cancel();
    }
    super.dispose();
  }

  void _run(String what, Future<Object?> Function() f) {
    f().then((v) => setState(() => _log = '$what → $v'), onError: (Object e) => setState(() => _log = '$what failed: $e'));
  }

  Widget _button(String label, VoidCallback onTap) => GestureDetector(
        onTap: onTap,
        child: Container(
          margin: const EdgeInsets.only(right: 8, bottom: 8),
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
          decoration: BoxDecoration(color: const Color(0xFF2A2440), borderRadius: BorderRadius.circular(10)),
          child: Text(label),
        ),
      );

  Widget _section(String title, String body, [List<Widget> actions = const []]) => Padding(
        padding: const EdgeInsets.only(bottom: 18),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(title, style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w700)),
          const SizedBox(height: 4),
          Text(body, style: const TextStyle(color: Color(0xB3FFFFFF))),
          if (actions.isNotEmpty) Padding(padding: const EdgeInsets.only(top: 8), child: Wrap(children: actions)),
        ]),
      );

  @override
  Widget build(BuildContext context) {
    final info = _info;
    final enabled = _settings['enabled'] == true;
    final t = _now?.track;
    final d = _display;
    final inApp = info?.capabilities.inAppGlow ?? false;
    return Directionality(
      textDirection: TextDirection.ltr,
      child: DefaultTextStyle(
        style: const TextStyle(color: Color(0xFFFFFFFF), fontSize: 13, height: 1.35),
        child: Stack(children: [
          const Positioned.fill(child: ColoredBox(color: Color(0xFF0B0912))),
          SafeArea(
            child: ListView(padding: const EdgeInsets.fromLTRB(24, 24, 24, 160), children: [
              const Text('BeatBorder platform harness', style: TextStyle(fontSize: 22, fontWeight: FontWeight.w800)),
              const SizedBox(height: 4),
              Text(info == null
                  ? '…'
                  : '${info.platform.name} ${info.osVersion} · role ${info.role.name} · v${info.appVersion} · ${info.deviceModel}'),
              const SizedBox(height: 18),
              _section('Light', 'state ${_glow?.phase.name} · overlay engine ${_glow?.overlayEngineRunning} · '
                  'window alpha ${_glow?.windowAlpha} · mini player ${_glow?.miniPlayerShown}', [
                _button(enabled ? 'Turn Light Off' : 'Turn Light On', () => _run('enabled', () => _p.setSetting('enabled', !enabled))),
                _button(_settings['miniPlayer'] == true ? 'Hide Mini Player' : 'Show Mini Player',
                    () => _run('miniPlayer', () => _p.setSetting('miniPlayer', _settings['miniPlayer'] != true))),
                _button(_settings['onboardingDone'] == true ? 'Onboarding: done' : 'Onboarding: not done',
                    () => _run('onboardingDone', () => _p.setSetting('onboardingDone', _settings['onboardingDone'] != true))),
              ]),
              _section('Permissions', _permissions.entries.map((e) => '${e.key.name}: ${e.value.name}').join('\n'), [
                for (final k in PermissionKind.values)
                  if (_permissions[k] != PermissionStatus.unsupported && _permissions[k] != PermissionStatus.granted)
                    _button('Allow ${k.name}', () => _run(k.name, () => _p.requestPermission(k))),
              ]),
              _section(
                  'Beat Sync',
                  '${_audio?.status.name}${_audio?.message == null ? '' : ' — ${_audio!.message}'}\n'
                      'input ${_audio?.input.name} · ${_audio?.route} "${_audio?.routeName}" · '
                      'latency ${_audio?.latencyMs.round()} ms (output ${_audio?.outputLatencyMs.round()} ms) · '
                      '${_audio?.sampleRate} Hz',
                  [
                    _button('Request audio access', () => _run('audio', _p.requestAudioAccess)),
                    _button('Input: ${_settings['audioInput']}', () => _run('audioInput',
                        () => _p.setSetting('audioInput', _settings['audioInput'] == 'microphone' ? 'playback' : 'microphone'))),
                  ]),
              _section(
                  'Now playing',
                  t == null
                      ? 'access ${_now?.access.name} · active ${_now?.activePlayer} · running ${_now?.running} · '
                          'open: ${_now?.preferredPlayer}'
                      : '${t.title} — ${t.artist} (${t.album})\n${t.isPlaying ? 'playing' : 'paused'} · '
                          '${t.position.inSeconds}/${t.duration.inSeconds} s · art ${_now?.artwork?.length ?? 0} B',
                  [
                    _button('Previous', () => _run('previous', () => _p.playerCommand(PlayerCommand.previous))),
                    _button('Play/Pause', () => _run('playPause', () => _p.playerCommand(PlayerCommand.playPause))),
                    _button('Next', () => _run('next', () => _p.playerCommand(PlayerCommand.next))),
                    _button('Open player', () => _run('openPlayer', _p.openPlayer)),
                  ]),
              _section('Display', d == null ? '…' : '${d.widthPx.round()}×${d.heightPx.round()} px @${d.devicePixelRatio} · '
                  'rotation ${d.rotation} · ${d.refreshRate} Hz (max ${d.maxRefreshRate}) · corners ${d.cornerRadii.toMap()} '
                  '(${d.cornerSource}) · cut-outs ${d.cutouts} ${d.cutoutKind} · present delay ${d.presentDelayNs} ns · '
                  'model ${d.model}'),
              _section('Environment', _env == null ? '…' : _env!.toMap().entries.map((e) => '${e.key}: ${e.value}').join(' · ')),
              _section('Theme & links', _log, [
                _button('Export theme', () => _run('export', () async {
                  final json = const JsonEncoder.withIndent('  ').convert({'version': 1, 'name': 'Harness', ..._settings});
                  return _p.exportTheme(json: json, fileName: 'Harness.beatborder.json');
                })),
                _button('Import theme', () => _run('import', () async => (await _p.importTheme())?.length)),
                _button('Open releases', () => _run('openUrl',
                    () => _p.openUrl(Uri.parse('https://github.com/johansimn/BeatBorder/releases/latest')))),
                _button('App settings', () => _run('settings', () => _p.openSystemSettings(SystemSettingsPage.app))),
              ]),
            ]),
          ),
          // iOS: the light is drawn inside the app, over everything, around the real screen edge.
          if (inApp) const Positioned.fill(child: OverlayPlaceholder()),
        ]),
      ),
    );
  }
}
