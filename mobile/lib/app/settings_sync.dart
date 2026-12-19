// The core's Settings over the platform's shared settings store (UserDefaults / SharedPreferences
// on the native side, shared by both Android engines and the tile, notification and boot receiver).
//
// The core reads and writes synchronously; the platform is asynchronous. So the store keeps a copy
// of every value: reads come from the copy, writes update it at once and go to the platform in one
// batch per microtask, and changes made elsewhere (the other engine, the Quick Settings tile...)
// update the copy and notify the Settings' listeners, like the Mac's Settings.didChange.

import 'dart:async';

import '../core/settings.dart';
import '../platform/platform.dart';

class PlatformKeyValueStore implements KeyValueStore {
  PlatformKeyValueStore(this.platform, Map<String, Object?> values) : _values = {...values};

  final BeatBorderPlatform platform;
  final Map<String, Object?> _values;
  Map<String, Object?>? _pending;

  @override
  Object? read(String key) => _values[key];

  @override
  void write(String key, Object? value) {
    if (value == null) {
      _values.remove(key);
    } else {
      _values[key] = value;
    }
    final first = _pending == null;
    (_pending ??= {})[key] = value;
    if (first) scheduleMicrotask(flush);
  }

  @override
  Iterable<String> get keys => _values.keys;

  /// Sends the writes made since the last flush (normally done in a microtask).
  Future<void> flush() async {
    final batch = _pending;
    _pending = null;
    if (batch == null || batch.isEmpty) return;
    try {
      await platform.setSettings(batch);
    } catch (_) {
      // The native store refused a value (never expected): the copy keeps it for this session.
    }
  }

  /// Applies changes made elsewhere. Returns whether anything differed from the copy.
  bool applyExternal(Map<String, Object?> changes) {
    var changed = false;
    for (final e in changes.entries) {
      // A write of ours still waiting to be sent wins over an older value from elsewhere.
      if (_pending?.containsKey(e.key) ?? false) continue;
      if (_values[e.key] != e.value) {
        changed = true;
        if (e.value == null) {
          _values.remove(e.key);
        } else {
          _values[e.key] = e.value;
        }
      }
    }
    return changed;
  }
}

/// Keeps a [Settings] in step with the platform's store.
class SettingsSync {
  SettingsSync._(this.platform, this.store, this.settings, this.role);

  final BeatBorderPlatform platform;
  final PlatformKeyValueStore store;
  final Settings settings;

  /// This engine's role (`ui`, `overlay`, `app`): its own changes come back with this origin.
  final String role;
  StreamSubscription<SettingsChange>? _sub;

  /// Loads every setting and starts following changes made elsewhere.
  static Future<SettingsSync> connect(BeatBorderPlatform platform, {required String role}) async {
    final values = await platform.settings();
    final store = PlatformKeyValueStore(platform, values);
    final sync = SettingsSync._(platform, store, Settings(store, overrides: Settings.phoneDefaults), role);
    sync._sub = platform.settingsChanges.listen(sync._external);
    return sync;
  }

  void _external(SettingsChange change) {
    // Our own writes are already in the copy (and a newer value may be on its way).
    if (change.origin == role) return;
    if (store.applyExternal(change.changes)) settings.storeChanged();
  }

  /// A value outside the Mac's Settings (mobile keys, the updater's and the star prompt's).
  Object? value(String key) => store.read(key) ?? beatBorderSettingDefaults[key];

  bool boolValue(String key) => value(key) == true;

  void setValue(String key, Object? value) {
    store.write(key, value);
    settings.storeChanged();
  }

  Future<void> dispose() async {
    await _sub?.cancel();
    await store.flush();
  }
}
