// BeatBorder for Android and iOS. Two entry points:
//  - main(): the app (home screen, Settings, Welcome). On iOS it also draws the light, around the
//    real screen edge inside the app, since iOS can't draw over other apps.
//  - overlayMain(): Android's overlay engine, started by GlowService in a click-through window over
//    every app while the light is on. It is the brain then: settings, audio, now playing and the
//    frames all run there (see PLATFORM.md).

import 'app/app.dart';

void main() => runBeatBorderApp();

@pragma('vm:entry-point')
void overlayMain() => runLightOverlay();
