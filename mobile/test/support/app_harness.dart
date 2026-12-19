// Builds the app's screens against the fake platform, with the Mac's fonts when this machine has
// them (SF Pro from macOS, CupertinoIcons from the package), and saves PNGs of them.

import 'dart:io';
import 'dart:ui' as ui;

import 'package:beatborder_mobile/app/actions.dart';
import 'package:beatborder_mobile/app/controller.dart';
import 'package:beatborder_mobile/app/ui/mac_style.dart';
import 'package:beatborder_mobile/app/ui/texts.dart';
import 'package:beatborder_mobile/core/core.dart';
import 'package:beatborder_mobile/platform/platform.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

const sfFamily = 'SF Pro';
bool _fontsLoaded = false;
bool sfAvailable = false;

/// Loads SF Pro (macOS's SFNS.ttf) and the CupertinoIcons font. Without SF Pro the screens render in
/// the test font, which is fine for everything but the visual comparison.
Future<void> loadFonts() async {
  if (_fontsLoaded) return;
  _fontsLoaded = true;
  final sf = File('/System/Library/Fonts/SFNS.ttf');
  if (sf.existsSync()) {
    final loader = FontLoader(sfFamily)..addFont(Future.value(ByteData.sublistView(sf.readAsBytesSync())));
    await loader.load();
    sfAvailable = true;
  }
  final icons = FontLoader('packages/cupertino_icons/CupertinoIcons')
    ..addFont(rootBundle.load('packages/cupertino_icons/assets/CupertinoIcons.ttf'));
  await icons.load();
}

PlatformInfo fakeInfo(Phone phone) => phone == Phone.ios
    ? const PlatformInfo(
        platform: PlatformKind.ios,
        role: PlatformRole.app,
        appVersion: '1.3.0',
        capabilities: PlatformCapabilities(
          inAppGlow: true,
          microphoneCapture: true,
          nowPlayingPlayers: ['music'],
          transportControls: true,
          seek: true,
          themeFiles: true,
          keepScreenOn: true,
        ),
      )
    : const PlatformInfo(
        platform: PlatformKind.android,
        role: PlatformRole.ui,
        appVersion: '1.3.0',
        sdkInt: 35,
        capabilities: PlatformCapabilities(
          overlay: true,
          systemAudioCapture: true,
          microphoneCapture: true,
          nowPlayingPlayers: ['spotify', 'music'],
          transportControls: true,
          seek: true,
          quickToggle: true,
          launchAtLogin: true,
          hideFromCapture: true,
          miniPlayerOverlay: true,
          themeFiles: true,
        ),
      );

class Harness {
  Harness(this.platform, this.controller, this.actions);
  final FakeBeatBorderPlatform platform;
  final BeatBorderController controller;
  final AppActions actions;
  Settings get settings => controller.settings;
}

/// An analyser that returns [palettes] without decoding or isolates (fake-async friendly).
ArtworkAnalyser fixedAnalyser(AlbumPalettes palettes) => (_) async => palettes;

Future<Harness> makeHarness({
  Phone phone = Phone.ios,
  Map<String, Object?> settings = const {'onboardingDone': true},
  bool light = false,
  bool audio = false,
  ArtworkAnalyser? analyser,
  UpdateFetch? fetch,
  DisplayGeometry? display,
}) async {
  final platform = FakeBeatBorderPlatform(info: fakeInfo(phone), settings: settings);
  if (display != null) platform.displayGeometry = display;
  final controller = await BeatBorderController.start(platform,
      light: light, audio: audio, analyser: analyser ?? fixedAnalyser(AlbumPalettes.empty));
  // Never the network: an update check in a test finds nothing newer unless [fetch] says so.
  final actions = AppActions(controller,
      phone: phone, fetch: fetch ?? (url, headers, timeout) async => UpdateHttpResponse(404, Uint8List(0)));
  return Harness(platform, controller, actions);
}

/// The screens' surroundings: MediaQuery at [size], the Mac's style, a Navigator for menus.
Widget macFrame(Widget child, {required bool dark, Size size = const Size(480, 2100), bool sf = true}) {
  final style = MacStyle(dark: dark, fontFamily: sf && sfAvailable ? sfFamily : null, variableFont: sf && sfAvailable);
  return MediaQuery(
    data: MediaQueryData(size: size, devicePixelRatio: 2, platformBrightness: dark ? Brightness.dark : Brightness.light),
    child: Directionality(
      textDirection: TextDirection.ltr,
      child: MacTheme(
        style: style,
        child: DefaultTextStyle(
          style: style.body,
          child: Navigator(
            onGenerateRoute: (_) => PageRouteBuilder<void>(pageBuilder: (context, a, b) => child),
          ),
        ),
      ),
    ),
  );
}

/// Sizes the test window to [size] points at 2x.
void setWindow(WidgetTester tester, Size size) {
  tester.view.physicalSize = size * 2;
  tester.view.devicePixelRatio = 2;
  addTearDown(tester.view.reset);
}

/// Saves what [finder] (a RepaintBoundary) shows to [path] as a 2x PNG.
Future<void> savePng(WidgetTester tester, Finder finder, String path) async {
  final boundary = tester.renderObject<RenderRepaintBoundary>(finder);
  await tester.runAsync(() async {
    final image = await boundary.toImage(pixelRatio: 2);
    final data = await image.toByteData(format: ui.ImageByteFormat.png);
    image.dispose();
    File(path)
      ..parent.createSync(recursive: true)
      ..writeAsBytesSync(data!.buffer.asUint8List());
  });
}
