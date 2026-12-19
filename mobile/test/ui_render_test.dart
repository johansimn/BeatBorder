// Renders Settings, Welcome and the Mini Player at the Mac windows' sizes (480 x 2100, 520 x 560,
// 320 x 96 pt) at 2x, in dark and light, for side-by-side comparison with the Mac's own renders
// (tools/parity/macui.sh). PNGs are written only with --dart-define=UI_OUT=<dir>; without it these
// are smoke tests that every screen builds in both appearances on both phones.

import 'dart:io';

import 'package:beatborder_mobile/app/ui/mini_player.dart';
import 'package:beatborder_mobile/app/ui/settings_page.dart';
import 'package:beatborder_mobile/app/ui/texts.dart';
import 'package:beatborder_mobile/app/ui/welcome_page.dart';
import 'package:beatborder_mobile/platform/platform.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/app_harness.dart';

const out = String.fromEnvironment('UI_OUT');

void main() {
  setUpAll(loadFonts);

  for (final phone in Phone.values) {
    for (final dark in [true, false]) {
      final suffix = '${phone.name}-${dark ? 'dark' : 'light'}';

      testWidgets('Settings renders ($suffix)', (tester) async {
        setWindow(tester, const Size(480, 2100));
        final h = await makeHarness(phone: phone);
        final key = GlobalKey();
        await tester.pumpWidget(macFrame(
          RepaintBoundary(key: key, child: SettingsView(controller: h.controller, actions: h.actions)),
          dark: dark,
        ));
        await tester.pump();
        expect(find.text(Texts.general), findsOneWidget);
        if (out.isNotEmpty) await savePng(tester, find.byKey(key), '$out/settings-$suffix.png');
      });

      testWidgets('Settings renders without reasons, for the layout comparison ($suffix)', (tester) async {
        setWindow(tester, const Size(480, 2100));
        final h = await makeHarness(phone: phone);
        final key = GlobalKey();
        await tester.pumpWidget(macFrame(
          RepaintBoundary(
              key: key, child: SettingsView(controller: h.controller, actions: h.actions, showReasons: false)),
          dark: dark,
        ));
        await tester.pump();
        expect(find.text(Texts.hdrReason), findsNothing);
        if (out.isNotEmpty) await savePng(tester, find.byKey(key), '$out/settings-layout-$suffix.png');
      });

      testWidgets('Welcome renders ($suffix)', (tester) async {
        // Android has a third step (Display over other apps), so its window is taller.
        final size = Size(520, phone == Phone.android ? 680 : 560);
        setWindow(tester, size);
        final h = await makeHarness(phone: phone, settings: const {});
        h.platform.emitNowPlaying(const NowPlayingState(installed: ['spotify', 'music']));
        final key = GlobalKey();
        await tester.pumpWidget(macFrame(
          RepaintBoundary(
            key: key,
            child: SizedBox.fromSize(
              size: size,
              child: ColoredBox(
                color: dark ? const Color(0xFF1E1E1E) : const Color(0xFFFFFFFF),
                child: WelcomeView(model: WelcomeModel(h.controller, h.actions), onDone: () {}),
              ),
            ),
          ),
          dark: dark,
          size: size,
        ));
        await tester.pump();
        expect(find.text(Texts.welcomeTitle), findsOneWidget);
        if (out.isNotEmpty) await savePng(tester, find.byKey(key), '$out/welcome-$suffix.png');
      });
    }
  }

  for (final dark in [true, false]) {
    testWidgets('Mini player renders (${dark ? 'dark' : 'light'})', (tester) async {
      setWindow(tester, const Size(320, 96));
      final art = File('../tools/render4k/assets/album.jpg');
      final key = GlobalKey();
      await tester.pumpWidget(macFrame(
        RepaintBoundary(
          key: key,
          child: Align(
            alignment: Alignment.topLeft,
            child: MiniPlayerCard(
              glass: false,
              nowNs: () => 0,
              data: MiniPlayerData(
                track: const TrackInfo(
                  player: PlayerId.spotify,
                  id: 'demo',
                  title: 'Midnight City',
                  artist: 'M83',
                  isPlaying: true,
                  duration: Duration(seconds: 243),
                  position: Duration(seconds: 81),
                ),
                artwork: art.existsSync() ? MemoryImage(art.readAsBytesSync()) : null,
                playerRunning: true,
              ),
            ),
          ),
        ),
        dark: dark,
        size: const Size(320, 96),
      ));
      if (art.existsSync()) {
        await tester.runAsync(() => precacheImage(MemoryImage(art.readAsBytesSync()), tester.element(find.byKey(key))));
      }
      await tester.pump();
      expect(find.text('Midnight City'), findsOneWidget);
      expect(find.text('1:21'), findsOneWidget);
      expect(find.text('4:03'), findsOneWidget);
      if (out.isNotEmpty) await savePng(tester, find.byKey(key), '$out/miniplayer-${dark ? 'dark' : 'light'}.png');
    });
  }
}
