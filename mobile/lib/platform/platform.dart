/// BeatBorder's platform layer. Import this one file:
///
/// ```dart
/// import 'package:beatborder_mobile/platform/platform.dart';
///
/// final platform = beatBorderPlatform;   // real on Android / iOS, fake elsewhere
/// ```
///
/// PLATFORM.md (mobile/) documents the channel contract and how each Mac feature
/// maps onto Android and iOS.
library;

import 'dart:io' show Platform;

import 'package:flutter/foundation.dart' show kIsWeb;

import 'beatborder_platform.dart';
import 'fake_platform.dart';

export 'beatborder_platform.dart';
export 'channels.dart';
export 'fake_platform.dart';
export 'models.dart';

BeatBorderPlatform? _instance;

/// The platform for this process: the channel implementation on Android and iOS,
/// [FakeBeatBorderPlatform] everywhere else (tests, desktop, web). Tests can
/// replace it with [beatBorderPlatform] `=`.
BeatBorderPlatform get beatBorderPlatform => _instance ??=
    !kIsWeb && (Platform.isAndroid || Platform.isIOS) ? MethodChannelBeatBorderPlatform() : FakeBeatBorderPlatform();

set beatBorderPlatform(BeatBorderPlatform platform) => _instance = platform;
