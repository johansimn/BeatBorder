// First-run welcome (Welcome.swift): explains each permission before the system asks for it, asks
// only when you press its button, and shows whether it worked. The phone's real steps: Android
// needs Display over other apps (the light), Notification access (what's playing) and the audio
// capture consent (the beat); iOS needs Media & Apple Music and, optionally, the microphone.

import 'dart:async';

import 'package:cupertino_ui/cupertino_ui.dart' show CupertinoActivityIndicator, CupertinoIcons;
import 'package:flutter/widgets.dart';

import '../../core/core.dart';
import '../../platform/platform.dart';
import '../actions.dart';
import '../controller.dart';
import 'app_icon.dart';
import 'controls.dart';
import 'mac_style.dart';
import 'texts.dart';

/// WelcomeModel.Step.
sealed class StepState {
  const StepState();
}

class StepIdle extends StepState {
  const StepIdle();
}

class StepWorking extends StepState {
  const StepWorking();
}

class StepDone extends StepState {
  const StepDone();
}

class StepProblem extends StepState {
  const StepProblem(this.message);
  final String message;
}

enum WelcomeStep { overlay, player, audio }

/// WelcomeModel: each step's state, driven by the platform's permission and audio status streams
/// (the Mac polls every half second; the phone is told).
class WelcomeModel extends ChangeNotifier with WidgetsBindingObserver {
  WelcomeModel(this.controller, this.actions) {
    final p = controller.permissions;
    if (_android && p[PermissionKind.overlay] == PermissionStatus.granted) states[WelcomeStep.overlay] = const StepDone();
    if (p[_playerPermission] == PermissionStatus.granted) states[WelcomeStep.player] = const StepDone();
    controller.addListener(_platformChanged);
    WidgetsBinding.instance.addObserver(this);
  }

  final BeatBorderController controller;
  final AppActions actions;
  final Map<WelcomeStep, StepState> states = {for (final s in WelcomeStep.values) s: const StepIdle()};

  /// The audio step has been reached, so capture may start (WelcomeWindowController.wantsAudio).
  bool audioRequested = false;

  bool get _android => actions.texts.phone == Phone.android;
  PermissionKind get _playerPermission => _android ? PermissionKind.notificationListener : PermissionKind.mediaLibrary;
  Texts get t => actions.texts;

  List<WelcomeStep> get steps =>
      _android ? const [WelcomeStep.overlay, WelcomeStep.player, WelcomeStep.audio] : const [WelcomeStep.player, WelcomeStep.audio];

  List<String> get installedPlayers => [for (final id in controller.nowPlaying.installed) PlayerId.displayName(id)];

  String get appList => Texts.appList(_android ? installedPlayers : const ['Apple Music']);

  void _set(WelcomeStep s, StepState v) {
    states[s] = v;
    notifyListeners();
  }

  void _platformChanged() {
    final p = controller.permissions;
    if (_android && states[WelcomeStep.overlay] is StepWorking && p[PermissionKind.overlay] == PermissionStatus.granted) {
      _set(WelcomeStep.overlay, const StepDone());
    }
    if (states[WelcomeStep.player] is StepWorking && p[_playerPermission] == PermissionStatus.granted) {
      _set(WelcomeStep.player, const StepDone());
      unawaited(controller.platform.refreshNowPlaying());
    }
    _pollAudio();
  }

  /// WelcomeModel.poll.
  void _pollAudio() {
    if (!audioRequested) return;
    final a = controller.audio;
    final current = states[WelcomeStep.audio];
    switch (a.status) {
      case AudioStatusCode.listening:
        if (current is! StepDone) _set(WelcomeStep.audio, const StepDone());
      case AudioStatusCode.denied || AudioStatusCode.needsPermission:
        if (current is StepWorking || current is StepProblem) _set(WelcomeStep.audio, StepProblem(a.message ?? t.audioDenied));
      case AudioStatusCode.failed:
        _set(WelcomeStep.audio, StepProblem(a.message ?? t.audioDenied));
      case AudioStatusCode.waiting || AudioStatusCode.silent:
        if (current is StepWorking) _set(WelcomeStep.audio, StepProblem(Texts.pressPlay(controller.playerName)));
      case AudioStatusCode.needsConsent || AudioStatusCode.off:
        break;
    }
  }

  /// Back from a system Settings page with the permission still off.
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed) return;
    Timer(const Duration(milliseconds: 600), () {
      final p = controller.permissions;
      if (_android && states[WelcomeStep.overlay] is StepWorking && p[PermissionKind.overlay] != PermissionStatus.granted) {
        _set(WelcomeStep.overlay, StepProblem(t.overlayDenied));
      }
      if (states[WelcomeStep.player] is StepWorking && p[_playerPermission] != PermissionStatus.granted) {
        _set(WelcomeStep.player, StepProblem(_android ? t.playerDenied : t.playerNoAnswer));
      }
    });
  }

  Future<void> allowOverlay() async {
    _set(WelcomeStep.overlay, const StepWorking());
    final s = await controller.platform.requestPermission(PermissionKind.overlay).catchError((_) => PermissionStatus.notGranted);
    if (s == PermissionStatus.granted) _set(WelcomeStep.overlay, const StepDone());
  }

  /// Step: see what's playing.
  Future<void> allowPlayer() async {
    _set(WelcomeStep.player, const StepWorking());
    final s = await actions.allowNowPlaying();
    switch (s) {
      case PermissionStatus.granted:
        _set(WelcomeStep.player, const StepDone());
        unawaited(controller.platform.refreshNowPlaying());
      case PermissionStatus.denied || PermissionStatus.restricted:
        _set(WelcomeStep.player, StepProblem(t.playerDenied));
      case PermissionStatus.pending:
        break; // a Settings page opened: the permissions stream (or coming back) tells
      case PermissionStatus.notGranted || PermissionStatus.unsupported:
        if (!_android) _set(WelcomeStep.player, StepProblem(t.playerNoAnswer));
    }
  }

  /// Step: move with the beat (starts listening, which brings up the system's prompts).
  Future<void> allowAudio() async {
    audioRequested = true;
    _set(WelcomeStep.audio, const StepWorking());
    final s = controller.settings;
    if (!s.mode.needsBeat) s.mode = AnimationMode.musicSync;
    await actions.requestAudio();
    _pollAudio();
  }

  bool get launchAtLogin => controller.sync.boolValue('launchAtLogin');
  set launchAtLogin(bool v) {
    controller.sync.setValue('launchAtLogin', v);
    notifyListeners();
  }

  void finish() => controller.settings.onboardingDone = true;

  @override
  void dispose() {
    controller.removeListener(_platformChanged);
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }
}

class WelcomePage extends StatefulWidget {
  const WelcomePage({super.key, required this.controller, required this.actions, this.onDone});

  final BeatBorderController controller;
  final AppActions actions;
  final VoidCallback? onDone;

  @override
  State<WelcomePage> createState() => _WelcomePageState();
}

class _WelcomePageState extends State<WelcomePage> {
  late final WelcomeModel _model = WelcomeModel(widget.controller, widget.actions);

  @override
  void dispose() {
    _model.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final style = MacTheme.of(context);
    final media = MediaQuery.of(context);
    return ColoredBox(
      color: style.windowBackground,
      child: LayoutBuilder(builder: (context, c) {
        return SingleChildScrollView(
          child: ConstrainedBox(
            constraints: BoxConstraints(minHeight: c.maxHeight),
            child: IntrinsicHeight(
              child: Padding(
                padding: EdgeInsets.only(top: media.padding.top, bottom: media.padding.bottom),
                child: WelcomeView(
                  model: _model,
                  onDone: () {
                    _model.finish();
                    widget.onDone?.call();
                  },
                ),
              ),
            ),
          ),
        );
      }),
    );
  }
}

/// WelcomeView's layout: 32 pt padding, 22 pt between blocks.
class WelcomeView extends StatelessWidget {
  const WelcomeView({super.key, required this.model, required this.onDone});

  final WelcomeModel model;
  final VoidCallback onDone;

  @override
  Widget build(BuildContext context) {
    final style = MacTheme.of(context);
    final t = model.t;
    return ListenableBuilder(
      listenable: model,
      builder: (context, _) {
        final apps = model.appList;
        final rows = <Widget>[];
        var n = 0;
        for (final step in model.steps) {
          n++;
          rows.add(switch (step) {
            WelcomeStep.overlay => StepRow(
                number: n, title: Texts.showTheLight, detail: t.overlayDetail, step: model.states[step]!, onAllow: model.allowOverlay),
            WelcomeStep.player => StepRow(
                number: n, title: Texts.seeWhatsPlaying, detail: t.playerDetail(apps), step: model.states[step]!, onAllow: model.allowPlayer),
            WelcomeStep.audio => StepRow(
                number: n, title: Texts.moveWithTheBeat, detail: t.audioDetail(apps), step: model.states[step]!, onAllow: model.allowAudio),
          });
        }
        return Padding(
          // The Mac's 32 pt margins, a little less on a phone held upright.
          padding: EdgeInsets.all(MediaQuery.sizeOf(context).width < 480 ? 24 : 32),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            const AppIcon(size: 56),
            const SizedBox(height: 6),
            Semantics(header: true, child: Text(Texts.welcomeTitle, style: style.text(26, weight: FontWeight.w700, height: 29.5 / 26))),
            const SizedBox(height: 6),
            Text(t.welcomeSubtitle, style: style.body.copyWith(color: style.secondaryLabel)),
            for (final r in rows) ...[const SizedBox(height: 22), r],
            if (model.controller.capabilities.launchAtLogin) ...[
              const SizedBox(height: 22),
              // The switch and its label are one control (a SwiftUI Toggle).
              MergeSemantics(
                child: Row(crossAxisAlignment: CrossAxisAlignment.center, children: [
                  _Badge(child: Icon(CupertinoIcons.power, size: 17, color: style.label)),
                  const SizedBox(width: 14),
                  Flexible(child: Text(t.loginToggle, style: style.body)),
                  const SizedBox(width: 8),
                  MacSwitch(value: model.launchAtLogin, onChanged: (v) => model.launchAtLogin = v, large: true),
                ]),
              ),
            ],
            const Spacer(),
            const SizedBox(height: 22),
            Row(crossAxisAlignment: CrossAxisAlignment.center, children: [
              Expanded(child: Text(t.welcomeFooter, style: style.caption)),
              const SizedBox(width: 12),
              MacButton(Texts.done, large: true, prominent: true, onPressed: onDone),
            ]),
          ]),
        );
      },
    );
  }
}

class _Badge extends StatelessWidget {
  const _Badge({required this.child, this.color});
  final Widget child;
  final Color? color;

  @override
  Widget build(BuildContext context) {
    final style = MacTheme.of(context);
    return ExcludeSemantics(
      child: Container(
        width: 28,
        height: 28,
        decoration: BoxDecoration(shape: BoxShape.circle, color: color ?? style.quaternaryFill),
        alignment: Alignment.center,
        child: child,
      ),
    );
  }
}

/// StepRow: the numbered circle (a check when done), the title, the explanation, a problem in
/// orange, and Allow / a spinner / "Allowed" on the right.
class StepRow extends StatelessWidget {
  const StepRow({super.key, required this.number, required this.title, required this.detail, required this.step, required this.onAllow});

  final int number;
  final String title;
  final String detail;
  final StepState step;
  final VoidCallback onAllow;

  @override
  Widget build(BuildContext context) {
    final style = MacTheme.of(context);
    final done = step is StepDone;
    final s = step;
    // Welcome.swift: a container labelled "Step n: title" holding the texts and the button.
    return Semantics(
      container: true,
      explicitChildNodes: true,
      label: 'Step $number: $title',
      child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
        _Badge(
          color: done ? style.green.withValues(alpha: 0.2) : style.secondaryLabel.withValues(alpha: 0.15 * style.secondaryLabel.a),
          child: done
              ? Icon(CupertinoIcons.checkmark_alt, size: 15, color: style.green)
              : Text('$number', style: style.text(13, weight: FontWeight.w600)),
        ),
        const SizedBox(width: 14),
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Semantics(container: true, child: Text(title, style: style.headline)),
            const SizedBox(height: 4),
            Semantics(container: true, child: Text(detail, style: style.body.copyWith(color: style.secondaryLabel))),
            if (s is StepProblem) ...[
              const SizedBox(height: 4),
              Semantics(container: true, liveRegion: true, child: Text(s.message, style: style.text(12, color: style.orange))),
            ],
          ]),
        ),
        // HStack spacing 14, Spacer(minLength: 12), spacing 14; on a narrow phone just the 12.
        SizedBox(width: MediaQuery.sizeOf(context).width < 480 ? 12 : 40),
        switch (step) {
          StepDone() => Semantics(
              container: true,
              child: Padding(
                padding: const EdgeInsets.only(top: 2),
                child: Text(Texts.allowed, style: style.body.copyWith(color: style.secondaryLabel)),
              ),
            ),
          StepWorking() => const Padding(padding: EdgeInsets.only(top: 2), child: CupertinoActivityIndicator(radius: 8)),
          _ => MacButton(Texts.allow, onPressed: onAllow),
        },
      ]),
    );
  }
}
