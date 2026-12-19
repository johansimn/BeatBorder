// The app's wiring against the fake platform: PCM from the platform pulses the light's frames,
// settings reach the light (both ways), mode switches, screen recording hides the light, and the
// ticker stops when nothing moves.

import 'dart:math' as math;
import 'dart:typed_data';

import 'package:beatborder_mobile/app/app.dart';
import 'package:beatborder_mobile/app/light_layer.dart';
import 'package:beatborder_mobile/app/ui/texts.dart';
import 'package:beatborder_mobile/core/core.dart';
import 'package:beatborder_mobile/platform/platform.dart';
import 'package:beatborder_mobile/render/glow_view.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/app_harness.dart';
import 'support/synth.dart';

/// Feeds [pcm] (mono, 48 kHz) through the fake platform from [t0] seconds on the platform clock in
/// 10 ms chunks, and renders a frame every [frameEvery] seconds once the sound is in.
Future<List<LightFrame>> playThrough(Harness h, Float32List pcm, {double t0 = 1000, double frameEvery = 1 / 60}) async {
  final frames = <LightFrame>[];
  const chunk = 480;
  var nextFrame = t0 + 0.05;
  for (var i = 0; i * chunk < pcm.length; i++) {
    final start = i * chunk;
    final end = math.min(start + chunk, pcm.length);
    h.platform.emitPcm(PcmChunk(
      sampleRate: 48000,
      timeNs: ((t0 + start / sr) * 1e9).round(),
      frames: Float32List.sublistView(pcm, start, end),
      seq: i,
      restart: i == 0,
    ));
    if (i % 10 == 9) {
      await pumpEventQueue();
      final heard = t0 + end / sr;
      while (nextFrame <= heard) {
        frames.add(h.controller.renderAt(nextFrame).copy());
        nextFrame += frameEvery;
      }
    }
  }
  return frames;
}

void main() {
  test('a beat played through the platform pulses the light in time', () async {
    final h = await makeHarness(phone: Phone.android, audio: true);
    final song = buildSong('edm128');
    final frames = await playThrough(h, song);
    expect(h.controller.core.engine.hearingMusic, isTrue);
    expect(h.controller.core.beatState.snapshot.period, closeTo(60 / 128, 0.01));

    // The last eight seconds: the pulse rises on the beat and falls between beats.
    final tail = frames.sublist(frames.length - 8 * 60);
    final pulses = [for (final f in tail) f.pulse];
    expect(pulses.reduce(math.max), greaterThan(0.5));
    expect(pulses.reduce(math.min), lessThan(0.2));
    var peaks = 0;
    for (var i = 1; i < pulses.length; i++) {
      if (pulses[i] - pulses[i - 1] > 0.25) peaks++;
    }
    // 128 BPM is 17 beats in eight seconds; allow for the odd skipped or doubled one.
    expect(peaks, inInclusiveRange(13, 21));
    expect(h.controller.core.wantedFrameRate, greaterThan(0));
    h.controller.dispose();
  });

  test('settings changed in the app reach the platform, and changes from elsewhere reach the light', () async {
    final h = await makeHarness(phone: Phone.android);
    final s = h.settings;

    s.mode = AnimationMode.lumn;
    expect(h.controller.renderAt(10).lumn, isTrue);
    await pumpEventQueue();
    expect((await h.platform.settings())['mode'], 'lumn');

    s.mode = AnimationMode.constellation;
    expect(h.controller.renderAt(10.1).constellation, isTrue);

    // Another engine (the overlay) or a Quick Settings tile changes something.
    var notified = 0;
    h.controller.addListener(() => notified++);
    h.platform.externalSettingsChange({'mode': 'musicSync', 'thickness': 90.0}, origin: 'overlay');
    await pumpEventQueue();
    expect(s.mode, AnimationMode.musicSync);
    expect(s.thickness, 90);
    final f = h.controller.renderAt(10.2);
    expect(f.lumn || f.constellation, isFalse);
    expect(notified, greaterThan(0));

    // Echoes of this engine's own writes don't loop back.
    s.intensity = 1.2;
    await pumpEventQueue();
    expect((await h.platform.settings())['intensity'], 1.2);
    expect(s.intensity, 1.2);
    h.controller.dispose();
  });

  testWidgets('the ticker stops when nothing moves and wakes on a change', (tester) async {
    final h = await tester.runAsync(() => makeHarness(phone: Phone.ios, light: true, settings: const {
          'onboardingDone': true,
          'mode': 'still',
        }));
    final c = h!.controller;
    expect(c.ticking, isTrue); // woken at start
    // A still glow settles, then asks for no frames at all.
    for (var t = 0.0; t < 6 && c.ticking; t += 1 / 60) {
      c.renderAt(100 + t);
    }
    expect(c.core.wantedFrameRate, 0);
    expect(c.ticking, isFalse);

    c.settings.mode = AnimationMode.flow;
    expect(c.ticking, isTrue);
    c.renderAt(107);
    expect(c.core.wantedFrameRate, greaterThan(0));
    expect(c.ticking, isTrue);
    c.dispose();
  });

  testWidgets('screen recording hides the light when asked, and stops its frames', (tester) async {
    final h = await tester.runAsync(() => makeHarness(phone: Phone.ios, light: true));
    final c = h!.controller;
    expect(c.lightVisible.value, isTrue);
    h.platform.emitEnvironment(const EnvironmentState(screenRecording: true));
    await tester.runAsync(pumpEventQueue);
    expect(c.lightVisible.value, isTrue, reason: 'hiding is off by default');
    c.settings.hideFromCapture = true;
    expect(c.lightVisible.value, isFalse);
    expect(c.ticking, isFalse);
    h.platform.emitEnvironment(const EnvironmentState(screenRecording: false));
    await tester.runAsync(pumpEventQueue);
    expect(c.lightVisible.value, isTrue);
    expect(c.ticking, isTrue);
    c.dispose();
  });

  testWidgets('the light layer follows the display: corners, Dynamic Island, resolution', (tester) async {
    setWindow(tester, const Size(393, 852));
    final h = await tester.runAsync(() => makeHarness(
          phone: Phone.ios,
          light: true,
          display: const DisplayGeometry(
            widthPx: 1179,
            heightPx: 2556,
            devicePixelRatio: 3,
            refreshRate: 120,
            cornerRadii: CornerRadii.all(165),
            cutouts: [Rect.fromLTRB(438, 33, 741, 141)],
            fullScreen: true,
          ),
        ));
    final c = h!.controller;
    await tester.pumpWidget(Directionality(textDirection: TextDirection.ltr, child: LightLayer(controller: c)));
    var glow = tester.widget<GlowView>(find.byType(GlowView));
    expect(glow.cornerRadius, 55);
    expect(glow.cutout, const Rect.fromLTRB(146, 11, 247, 47));
    expect(glow.devicePixelRatio, closeTo(2, 1e-9)); // tester view is 2x; Display (Native)
    expect(glow.windowAlpha, 1);

    c.settings.resolution = RenderResolution.p720;
    await tester.pump();
    glow = tester.widget<GlowView>(find.byType(GlowView));
    expect(glow.devicePixelRatio, isNot(closeTo(2, 1e-9)));
    expect(find.byType(ResolutionScaled), findsOneWidget);

    c.settings.hideFromCapture = true;
    h.platform.emitEnvironment(const EnvironmentState(screenRecording: true));
    await tester.runAsync(pumpEventQueue);
    await tester.pump();
    expect(find.byType(GlowView), findsNothing);
    c.dispose();
  });

  testWidgets('the app opens on the welcome until it is done, then the home screen', (tester) async {
    setWindow(tester, const Size(393, 852));
    await loadFonts();
    final h = await tester.runAsync(() => makeHarness(phone: Phone.android, settings: const {}));
    await tester.pumpWidget(BeatBorderApp(controller: h!.controller, actions: h.actions));
    await tester.pumpAndSettle();
    expect(find.text(Texts.welcomeTitle), findsOneWidget);
    expect(find.text(Texts.showTheLight), findsOneWidget);

    // On a phone the welcome scrolls; Done is at the end.
    await tester.ensureVisible(find.text(Texts.done));
    await tester.tap(find.text(Texts.done));
    await tester.pumpAndSettle();
    expect(h.settings.onboardingDone, isTrue);
    expect(find.text(Texts.welcomeTitle), findsNothing);
    expect(find.text(Texts.lightOnMenu), findsOneWidget);

    // Light On in the menu turns the light off and on.
    await tester.tap(find.text(Texts.lightOnMenu));
    await tester.pump();
    expect(h.settings.enabled, isFalse);

    // Settings… opens Settings; its switch writes the same setting.
    await tester.tap(find.text(Texts.settingsMenu));
    await tester.pumpAndSettle();
    expect(find.text(Texts.general), findsOneWidget);
    await tester.tap(find.text(Texts.lightOn));
    await tester.pump();
    expect(h.settings.enabled, isTrue);
    await tester.runAsync(pumpEventQueue);
    expect((await tester.runAsync(h.platform.settings))!['enabled'], isTrue);
    h.controller.dispose();
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('the home menu shows what is playing and sends the controls', (tester) async {
    setWindow(tester, const Size(393, 852));
    await loadFonts();
    final h = await tester.runAsync(() => makeHarness(phone: Phone.android));
    h!.platform.emitNowPlaying(const NowPlayingState(
      access: PermissionStatus.granted,
      running: true,
      installed: ['spotify'],
      track: TrackInfo(
          player: PlayerId.spotify,
          id: 'x',
          title: 'Midnight City',
          artist: 'M83',
          isPlaying: true,
          duration: Duration(seconds: 243)),
    ));
    await tester.runAsync(pumpEventQueue);
    await tester.pumpWidget(BeatBorderApp(controller: h.controller, actions: h.actions));
    await tester.pumpAndSettle();
    expect(find.text('Midnight City'), findsOneWidget);
    await tester.tap(find.bySemanticsLabel(Texts.pause));
    await tester.tap(find.bySemanticsLabel(Texts.nextTrack));
    await tester.runAsync(pumpEventQueue);
    expect(h.platform.commands, [PlayerCommand.playPause, PlayerCommand.next]);

    // Animation opens its choices in place; picking one changes the light.
    await tester.tap(find.text(Texts.animation));
    await tester.pump();
    await tester.tap(find.text(AnimationMode.lumn.title));
    await tester.pump();
    expect(h.settings.mode, AnimationMode.lumn);
    h.controller.dispose();
    await tester.pumpWidget(const SizedBox());
  });
}
