// What the menu, Settings and Welcome do beyond changing a setting: theme files, the update check,
// colour picking, links and permission prompts (the Mac's ThemeIO, Updater, NSColorPanel and
// System Settings links).

import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart' show PlatformException;
import 'package:flutter/widgets.dart';

import '../core/core.dart';
import '../platform/platform.dart';
import 'controller.dart';
import 'ui/alerts.dart';
import 'ui/color_picker.dart';
import 'ui/texts.dart';

/// GitHub requests over dart:io (no plugins).
Future<UpdateHttpResponse> httpFetch(Uri url, Map<String, String> headers, Duration timeout) async {
  final client = HttpClient()
    ..connectionTimeout = timeout
    ..userAgent = headers['User-Agent'];
  try {
    final request = await client.getUrl(url).timeout(timeout);
    headers.forEach(request.headers.set);
    final response = await request.close().timeout(timeout);
    final bytes = await consolidateHttpClientResponseBytes(response).timeout(timeout);
    return UpdateHttpResponse(response.statusCode, bytes);
  } on TimeoutException {
    throw const UpdateError('The request timed out.');
  } on SocketException {
    throw const UpdateError('The Internet connection appears to be offline.');
  } on HandshakeException {
    throw const UpdateError('A secure connection to GitHub could not be made.');
  } on HttpException catch (e) {
    throw UpdateError(e.message);
  } finally {
    client.close(force: true);
  }
}

class AppActions {
  AppActions(this.controller, {Phone? phone, UpdateFetch? fetch})
      : texts = Texts(phone ?? (controller.isAndroid ? Phone.android : Phone.ios)),
        _fetch = fetch ?? httpFetch;

  final BeatBorderController controller;
  final Texts texts;
  final UpdateFetch _fetch;

  BeatBorderPlatform get _platform => controller.platform;
  Settings get _settings => controller.settings;

  late final Updater updater = Updater(
    fetch: _fetch,
    localVersion: controller.info.appVersion,
    platform: texts.phone == Phone.android ? UpdatePlatform.android : UpdatePlatform.ios,
    store: controller.sync.store,
  );

  // MARK: Links and system pages

  Future<void> openUrl(Uri url) => _platform.openUrl(url);
  Future<void> openAppSettings() => _platform.openSystemSettings(SystemSettingsPage.app);

  /// Everything Beat Sync needs: the microphone, or Android's capture consent.
  Future<void> requestAudio() async {
    try {
      await _platform.requestAudioAccess();
    } catch (_) {}
  }

  /// Notification access (Android) or Media & Apple Music (iOS): the Mac's Automation permission.
  Future<PermissionStatus> allowNowPlaying() async {
    final kind = texts.phone == Phone.android ? PermissionKind.notificationListener : PermissionKind.mediaLibrary;
    try {
      return await _platform.requestPermission(kind);
    } catch (_) {
      return PermissionStatus.notGranted;
    }
  }

  // MARK: Themes (ThemeIO)

  Future<void> exportTheme(BuildContext context) async {
    final theme = BeatBorderTheme.fromSettings(_settings);
    try {
      await _platform.exportTheme(json: theme.encode(), fileName: BeatBorderTheme.fileName(theme.name));
    } catch (e) {
      if (context.mounted) await showMacAlert(context, title: Texts.exportFailedTitle, message: _describe(e));
    }
  }

  Future<void> importTheme(BuildContext context) async {
    String? text;
    try {
      text = await _platform.importTheme();
    } catch (e) {
      if (context.mounted) {
        await showMacAlert(context, title: "Couldn't read that theme", message: _describe(e));
      }
      return;
    }
    if (text == null) return;
    try {
      BeatBorderTheme.importText(text).apply(_settings);
    } on ThemeImportError catch (e) {
      if (context.mounted) await showMacAlert(context, title: e.title, message: e.message);
    }
  }

  static String _describe(Object e) => e is PlatformException ? (e.message ?? e.code) : '$e';

  // MARK: Updates (Updater.checkForUpdates / autoCheckIfDue)

  bool _autoChecked = false;
  Timer? _autoTimer;

  /// At launch: once every 24 hours when automatic checks are on, silent unless there's an update.
  void autoCheckIfDue(BuildContext context) {
    if (_autoChecked) return;
    _autoChecked = true;
    _autoTimer = Timer(const Duration(seconds: 4), () {
      if (context.mounted && updater.autoCheckDue) unawaited(checkForUpdates(context, manual: false));
    });
  }

  /// The screen that asked for the launch check is gone.
  void cancelAutoCheck() => _autoTimer?.cancel();

  Future<void> checkForUpdates(BuildContext context, {required bool manual}) async {
    final UpdateCheckResult result;
    try {
      result = await updater.check();
    } on UpdateError catch (e) {
      if (manual && context.mounted) await showMacAlert(context, title: Texts.updateFailedTitle, message: e.message);
      return;
    } catch (e) {
      if (manual && context.mounted) await showMacAlert(context, title: Texts.updateFailedTitle, message: '$e');
      return;
    }
    if (!context.mounted) return;
    switch (result.status) {
      case UpdateStatus.upToDate || UpdateStatus.noDownload:
        if (manual) await showMacAlert(context, title: result.title, message: result.message);
      case UpdateStatus.available:
        final release = result.release!;
        final asset = result.asset;
        final android = texts.phone == Phone.android && asset != null;
        // The Mac: Install Update · Later · View Release. A sideloaded APK can't replace itself, so
        // Android downloads it in the browser and installs it from there; iOS updates elsewhere.
        final buttons = android ? [texts.installUpdate, Texts.later_, Texts.viewRelease] : [Texts.viewRelease, Texts.later_];
        final choice = await showMacAlert(context, title: result.title, message: result.message, buttons: buttons);
        if (choice == null) return;
        if (android && choice == 0) {
          await openUrl(asset.browserDownloadUrl);
        } else if (buttons[choice] == Texts.viewRelease) {
          await openUrl(release.htmlUrl);
        }
    }
  }

  // MARK: Colours (StatusMenu.pickColor)

  /// Opens the colour picker for the custom gradient's start (0) or end (1), switching the colour
  /// source to Custom Gradient like the Mac's menu does.
  Future<void> pickColor(BuildContext context, int slot) async {
    if (_settings.colorSource != ColorSource.custom) _settings.colorSource = ColorSource.custom;
    final initial = slot == 0 ? _settings.customA : _settings.customB;
    await showColorPicker(
      context,
      title: slot == 0 ? Texts.pickStartTitle : Texts.pickEndTitle,
      initial: initial,
      onChanged: (c) {
        if (slot == 0) {
          _settings.customA = c;
        } else {
          _settings.customB = c;
        }
      },
    );
  }
}
