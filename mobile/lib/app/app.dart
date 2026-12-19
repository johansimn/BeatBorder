// The two Dart entry points' widgets: the app (Android's UI engine; iOS's only engine, which also
// draws the light) and the light alone (Android's overlay engine).

import 'dart:async';

import 'package:cupertino_ui/cupertino_ui.dart' show CupertinoPageRoute;
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import '../platform/platform.dart';
import 'actions.dart';
import 'controller.dart';
import 'demo_platform.dart';
import 'light_layer.dart';
import 'ui/home_page.dart';
import 'ui/mac_style.dart';
import 'ui/mini_player.dart';
import 'ui/settings_page.dart';
import 'ui/welcome_page.dart';

/// `main()`: the app. On iOS this engine also draws the light, since iOS can't draw over other apps.
Future<void> runBeatBorderApp({BeatBorderPlatform? platform}) async {
  WidgetsFlutterBinding.ensureInitialized();
  final p = platform ?? _defaultPlatform();
  final info = await p.info();
  final inApp = info.capabilities.inAppGlow;
  final controller = await BeatBorderController.start(p, light: inApp, audio: inApp);
  runApp(BeatBorderApp(controller: controller, actions: AppActions(controller)));
}

BeatBorderPlatform _defaultPlatform() => demoBpm > 0 ? DemoBeatPlatform(bpm: demoBpm) : beatBorderPlatform;

/// `overlayMain()`: Android's overlay engine, the brain while the light is on.
Future<void> runLightOverlay({BeatBorderPlatform? platform}) async {
  WidgetsFlutterBinding.ensureInitialized();
  final controller = await BeatBorderController.start(platform ?? _defaultPlatform(), light: true, audio: true);
  runApp(LightOverlayApp(controller: controller));
}

/// The overlay window: transparent everywhere but the light.
class LightOverlayApp extends StatelessWidget {
  const LightOverlayApp({super.key, required this.controller});
  final BeatBorderController controller;

  @override
  Widget build(BuildContext context) =>
      Directionality(textDirection: TextDirection.ltr, child: LightLayer(controller: controller));
}

class BeatBorderApp extends StatefulWidget {
  const BeatBorderApp({super.key, required this.controller, required this.actions, this.fontFamily, this.variableFont = false});

  final BeatBorderController controller;
  final AppActions actions;

  /// The system font by default (SF Pro on iOS, Roboto on Android); tests pass a loaded font.
  final String? fontFamily;
  final bool variableFont;

  @override
  State<BeatBorderApp> createState() => _BeatBorderAppState();
}

class _BeatBorderAppState extends State<BeatBorderApp> {
  final _navigator = GlobalKey<NavigatorState>();
  late bool _onboarded = widget.controller.settings.onboardingDone;

  BeatBorderController get c => widget.controller;
  bool get _inApp => c.capabilities.inAppGlow;

  @override
  void initState() {
    super.initState();
    c.settings.addListener(_settingsChanged);
  }

  @override
  void dispose() {
    c.settings.removeListener(_settingsChanged);
    super.dispose();
  }

  void _settingsChanged() {
    // Onboarding finished here or in another engine: from the welcome to the home screen.
    final done = c.settings.onboardingDone;
    if (done != _onboarded) {
      setState(() => _onboarded = done);
      _navigator.currentState?.pushNamedAndRemoveUntil(done ? '/' : '/welcome', (_) => false);
    }
  }

  Route<void> _route(RouteSettings settings) {
    Widget page(BuildContext context) => switch (settings.name) {
          '/welcome' => WelcomePage(controller: c, actions: widget.actions),
          '/settings' => SettingsPage(controller: c, actions: widget.actions),
          _ => _Home(controller: c, actions: widget.actions),
        };
    if (settings.name == '/' || settings.name == '/welcome') {
      return PageRouteBuilder<void>(
        settings: settings,
        pageBuilder: (context, a, b) => page(context),
        transitionsBuilder: (context, a, b, child) => FadeTransition(opacity: a, child: child),
      );
    }
    return CupertinoPageRoute<void>(settings: settings, builder: page);
  }

  String? _fontFamily(BuildContext context) {
    if (widget.fontFamily != null) return widget.fontFamily;
    // SF Pro on iOS (Flutter's names for the system text font); Roboto, the default, on Android.
    return c.isIOS ? 'CupertinoSystemText' : null;
  }

  @override
  Widget build(BuildContext context) {
    return WidgetsApp(
      color: const Color(0xFF000000),
      title: 'BeatBorder',
      navigatorKey: _navigator,
      initialRoute: demoScreen == 'settings' ? '/settings' : (_onboarded ? '/' : '/welcome'),
      onGenerateRoute: _route,
      debugShowCheckedModeBanner: false,
      builder: (context, child) {
        final dark = MediaQuery.platformBrightnessOf(context) == Brightness.dark;
        final style = MacStyle(dark: dark, fontFamily: _fontFamily(context), variableFont: widget.variableFont);
        return MacTheme(
          style: style,
          child: DefaultTextStyle(
            style: style.body,
            child: AnnotatedRegion<SystemUiOverlayStyle>(
              value: dark ? SystemUiOverlayStyle.light : SystemUiOverlayStyle.dark,
              child: Stack(children: [
                Positioned.fill(child: child!),
                // iOS: the mini player and the light float over every screen, like the Mac's panel and
                // overlay windows (the light on top, as the Mac's overlay sits above the panel).
                if (_inApp) Positioned.fill(child: MiniPlayerOverlay(controller: c)),
                if (_inApp) Positioned.fill(child: LightLayer(controller: c)),
              ]),
            ),
          ),
        );
      },
    );
  }
}

class _Home extends StatefulWidget {
  const _Home({required this.controller, required this.actions});
  final BeatBorderController controller;
  final AppActions actions;

  @override
  State<_Home> createState() => _HomeState();
}

class _HomeState extends State<_Home> {
  @override
  void initState() {
    super.initState();
    // The Mac checks four seconds after launch, at most once a day.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) widget.actions.autoCheckIfDue(context);
    });
  }

  @override
  void dispose() {
    widget.actions.cancelAutoCheck();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => HomePage(
        controller: widget.controller,
        actions: widget.actions,
        onOpenSettings: () => unawaited(Navigator.of(context).pushNamed('/settings')),
      );
}
