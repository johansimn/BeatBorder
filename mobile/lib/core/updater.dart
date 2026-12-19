// Port of Sources/Updater.swift's logic: GitHub's latest release, semantic version compare, the
// download asset for this platform, the SHA-256 checksum check and the 24-hour auto-check. The
// network goes through an injected fetch function; installing an APK (and showing the dialogs) is
// the platform layer's job. iOS can't install from GitHub, so there the result links to the release.

import 'dart:convert';
import 'dart:typed_data';

import 'settings.dart';

/// One asset of a GitHub release.
class GitHubAsset {
  const GitHubAsset({required this.name, required this.browserDownloadUrl, required this.size});

  final String name;
  final Uri browserDownloadUrl;
  final int size;
}

/// One release from GitHub's releases API.
class GitHubRelease {
  const GitHubRelease({required this.tagName, this.name, this.body, required this.htmlUrl, required this.assets});

  final String tagName;
  final String? name;
  final String? body;
  final Uri htmlUrl;
  final List<GitHubAsset> assets;

  /// Decodes GitHub's JSON as strictly as the Mac's Decodable: tag_name, html_url and assets (each
  /// with name, browser_download_url and size) are required. Throws [UpdateError].
  static GitHubRelease parse(String text) {
    const unreadable = UpdateError('The release information from GitHub could not be read.');
    Object? root;
    try {
      root = jsonDecode(text);
    } on FormatException {
      throw unreadable;
    }
    if (root is! Map<String, dynamic>) throw unreadable;
    Uri url(Object? v) {
      if (v is! String) throw unreadable;
      final u = Uri.tryParse(v);
      if (u == null || v.isEmpty) throw unreadable;
      return u;
    }

    String? optString(Object? v) {
      if (v == null) return null;
      if (v is! String) throw unreadable;
      return v;
    }

    final tag = root['tag_name'];
    final assets = root['assets'];
    if (tag is! String || assets is! List) throw unreadable;
    return GitHubRelease(
      tagName: tag,
      name: optString(root['name']),
      body: optString(root['body']),
      htmlUrl: url(root['html_url']),
      assets: [
        for (final a in assets)
          if (a is Map<String, dynamic> && a['name'] is String && a['size'] is int)
            GitHubAsset(name: a['name'] as String, browserDownloadUrl: url(a['browser_download_url']), size: a['size'] as int)
          else
            throw unreadable,
      ],
    );
  }
}

/// A failed check or download, with the message the Mac shows.
class UpdateError implements Exception {
  const UpdateError(this.message);

  final String message;

  @override
  String toString() => message;
}

/// What an HTTP request returned.
class UpdateHttpResponse {
  const UpdateHttpResponse(this.statusCode, this.body);

  final int statusCode;
  final Uint8List body;
}

/// Performs a GET with these headers (the platform layer implements it; throw on network errors).
typedef UpdateFetch = Future<UpdateHttpResponse> Function(Uri url, Map<String, String> headers, Duration timeout);

/// Which download a platform installs.
enum UpdatePlatform { android, ios }

enum UpdateStatus { upToDate, available, noDownload }

/// The outcome of a check, with the texts the Mac's alerts use.
class UpdateCheckResult {
  const UpdateCheckResult(this.status, {required this.localVersion, this.release, this.asset});

  final UpdateStatus status;
  final String localVersion;
  final GitHubRelease? release;

  /// The download for this platform (null on iOS, which links to the release page instead).
  final GitHubAsset? asset;

  /// "BeatBorder 1.4 is available" / "BeatBorder is up to date" / "This release has no ... download".
  String get title => switch (status) {
        UpdateStatus.available => 'BeatBorder ${Updater.displayVersion(release!.tagName)} is available',
        UpdateStatus.upToDate => 'BeatBorder is up to date',
        UpdateStatus.noDownload => 'This release has no download for this device',
      };

  /// The alert's message (release notes clipped to 3500 characters, like the Mac).
  String get message {
    switch (status) {
      case UpdateStatus.upToDate:
        return 'You have the latest version ($localVersion).';
      case UpdateStatus.noDownload:
        return 'The latest release (${release!.tagName}) does not include a download for this device.';
      case UpdateStatus.available:
        final notes = (release!.body ?? '').trim();
        final runes = notes.runes.toList();
        final clipped = runes.length > 3500 ? '${String.fromCharCodes(runes.take(3500))}\u2026' : notes;
        return 'You have $localVersion.${clipped.isEmpty ? '' : '\n\n$clipped'}';
    }
  }
}

/// Checks GitHub releases for a newer BeatBorder. Automatic checks run at most once per 24 hours.
class Updater {
  Updater({
    required this.fetch,
    required this.localVersion,
    required this.platform,
    required this.store,
    this.owner = 'johansimn',
    this.repo = 'BeatBorder',
    DateTime Function()? clock,
  }) : _clock = clock ?? DateTime.now;

  final UpdateFetch fetch;

  /// This build's version (CFBundleShortVersionString / versionName).
  final String localVersion;
  final UpdatePlatform platform;
  final KeyValueStore store;
  final String owner;
  final String repo;
  final DateTime Function() _clock;

  static const autoKey = 'autoCheckUpdates';
  static const lastCheckKey = 'lastUpdateCheck';
  bool _checking = false;

  bool get autoCheckEnabled {
    final v = store.read(autoKey);
    return v == null ? true : v == true;
  }

  set autoCheckEnabled(bool value) => store.write(autoKey, value);

  double get _now => _clock().millisecondsSinceEpoch / 1000;

  /// Whether an automatic check is due (on, and none in the last 24 hours).
  bool get autoCheckDue {
    if (!autoCheckEnabled || _checking) return false;
    final last = store.read(lastCheckKey);
    final l = last is num ? last.toDouble() : 0.0;
    return l <= 0 || _now - l >= 24 * 60 * 60;
  }

  Map<String, String> get _headers => {'User-Agent': 'BeatBorder/$localVersion'};

  /// Asks GitHub for the latest release. Throws [UpdateError] with the Mac's messages.
  Future<UpdateCheckResult> check() async {
    if (_checking) throw const UpdateError('An update check is already running.');
    _checking = true;
    try {
      final release = await fetchLatest();
      store.write(lastCheckKey, _now);
      if (!isNewer(release.tagName, localVersion)) {
        return UpdateCheckResult(UpdateStatus.upToDate, localVersion: localVersion, release: release);
      }
      if (platform == UpdatePlatform.ios) {
        return UpdateCheckResult(UpdateStatus.available, localVersion: localVersion, release: release);
      }
      final asset = pickAsset(release, platform);
      if (asset == null) {
        return UpdateCheckResult(UpdateStatus.noDownload, localVersion: localVersion, release: release);
      }
      return UpdateCheckResult(UpdateStatus.available, localVersion: localVersion, release: release, asset: asset);
    } finally {
      _checking = false;
    }
  }

  Future<GitHubRelease> fetchLatest() async {
    final url = Uri.parse('https://api.github.com/repos/$owner/$repo/releases/latest');
    final response = await fetch(url, {..._headers, 'Accept': 'application/vnd.github+json'}, const Duration(seconds: 20));
    if (response.statusCode == 404) throw const UpdateError('No BeatBorder release was found on GitHub.');
    if (response.statusCode == 403 || response.statusCode == 429) {
      throw const UpdateError("GitHub's request limit was reached. Try again later.");
    }
    if (response.statusCode != 200) throw UpdateError('GitHub returned HTTP ${response.statusCode}.');
    final String text;
    try {
      text = utf8.decode(response.body);
    } on FormatException {
      throw const UpdateError('The release information from GitHub could not be read.');
    }
    return GitHubRelease.parse(text);
  }

  /// Downloads [asset] and, when the release has a matching `.sha256` asset, verifies it.
  Future<Uint8List> download(GitHubRelease release, GitHubAsset asset) async {
    final response = await fetch(asset.browserDownloadUrl, _headers, const Duration(seconds: 120));
    if (response.statusCode != 200) throw const UpdateError('The update download failed.');
    final checksum = release.assets.where((a) => a.name == '${asset.name}.sha256').firstOrNull;
    if (checksum != null) await _verify(response.body, checksum);
    return response.body;
  }

  Future<void> _verify(Uint8List data, GitHubAsset checksumAsset) async {
    const unreadable = UpdateError('The update checksum could not be read. Try again.');
    final response = await fetch(checksumAsset.browserDownloadUrl, _headers, const Duration(seconds: 20));
    if (response.statusCode != 200) throw unreadable;
    final String text;
    try {
      text = utf8.decode(response.body);
    } on FormatException {
      throw unreadable;
    }
    final parts = text.split(RegExp(r'\s+')).where((p) => p.isNotEmpty);
    if (parts.isEmpty) throw unreadable;
    final expected = parts.first.toLowerCase();
    if (expected.length != 64) throw unreadable;
    if (sha256Hex(data) != expected) throw const UpdateError('The downloaded update failed its checksum. Try again.');
  }

  /// The version without a leading "v".
  static String displayVersion(String tag) {
    final trimmed = tag.trim();
    if (trimmed.startsWith('v') || trimmed.startsWith('V')) return trimmed.substring(1);
    return trimmed;
  }

  static List<int> versionComponents(String version) {
    final trimmed = version.trim();
    final noV = (trimmed.startsWith('v') || trimmed.startsWith('V')) ? trimmed.substring(1) : trimmed;
    final dash = noV.split('-').where((p) => p.isNotEmpty);
    final core = dash.isEmpty ? noV : dash.first;
    return [for (final p in core.split('.').where((p) => p.isNotEmpty)) _swiftInt(p) ?? 0];
  }

  /// Swift's `Int(String)`: optional sign and decimal digits only.
  static int? _swiftInt(String s) => RegExp(r'^[+-]?\d+$').hasMatch(s) ? int.tryParse(s) : null;

  /// True when [remote] is a newer semantic version than [local].
  static bool isNewer(String remote, String local) {
    final r = versionComponents(remote);
    final l = versionComponents(local);
    final count = r.length > l.length ? r.length : l.length;
    for (var i = 0; i < count; i++) {
      final a = i < r.length ? r[i] : 0;
      final b = i < l.length ? l[i] : 0;
      if (a != b) return a > b;
    }
    return false;
  }

  /// The download for [platform]: `BeatBorder.apk` (Android) or `BeatBorder.ipa` (iOS) exactly,
  /// else the first such file whose name mentions BeatBorder (the Mac's rule for BeatBorder.zip).
  static GitHubAsset? pickAsset(GitHubRelease release, UpdatePlatform platform) {
    final ext = platform == UpdatePlatform.android ? '.apk' : '.ipa';
    for (final a in release.assets) {
      if (a.name == 'BeatBorder$ext') return a;
    }
    for (final a in release.assets) {
      final name = a.name.toLowerCase();
      if (name.endsWith(ext) && name.contains('beatborder')) return a;
    }
    return null;
  }
}

/// SHA-256 of [data] as 64 lowercase hex digits.
String sha256Hex(Uint8List data) {
  const k = [
    0x428a2f98, 0x71374491, 0xb5c0fbcf, 0xe9b5dba5, 0x3956c25b, 0x59f111f1, 0x923f82a4, 0xab1c5ed5, //
    0xd807aa98, 0x12835b01, 0x243185be, 0x550c7dc3, 0x72be5d74, 0x80deb1fe, 0x9bdc06a7, 0xc19bf174,
    0xe49b69c1, 0xefbe4786, 0x0fc19dc6, 0x240ca1cc, 0x2de92c6f, 0x4a7484aa, 0x5cb0a9dc, 0x76f988da,
    0x983e5152, 0xa831c66d, 0xb00327c8, 0xbf597fc7, 0xc6e00bf3, 0xd5a79147, 0x06ca6351, 0x14292967,
    0x27b70a85, 0x2e1b2138, 0x4d2c6dfc, 0x53380d13, 0x650a7354, 0x766a0abb, 0x81c2c92e, 0x92722c85,
    0xa2bfe8a1, 0xa81a664b, 0xc24b8b70, 0xc76c51a3, 0xd192e819, 0xd6990624, 0xf40e3585, 0x106aa070,
    0x19a4c116, 0x1e376c08, 0x2748774c, 0x34b0bcb5, 0x391c0cb3, 0x4ed8aa4a, 0x5b9cca4f, 0x682e6ff3,
    0x748f82ee, 0x78a5636f, 0x84c87814, 0x8cc70208, 0x90befffa, 0xa4506ceb, 0xbef9a3f7, 0xc67178f2,
  ];
  final h = [0x6a09e667, 0xbb67ae85, 0x3c6ef372, 0xa54ff53a, 0x510e527f, 0x9b05688c, 0x1f83d9ab, 0x5be0cd19];
  final bitLength = data.length * 8;
  final padded = Uint8List(((data.length + 9 + 63) ~/ 64) * 64)..setRange(0, data.length, data);
  padded[data.length] = 0x80;
  final bd = ByteData.sublistView(padded);
  bd.setUint32(padded.length - 8, (bitLength ~/ 0x100000000) & 0xFFFFFFFF);
  bd.setUint32(padded.length - 4, bitLength & 0xFFFFFFFF);
  int rotr(int x, int n) => ((x >> n) | (x << (32 - n))) & 0xFFFFFFFF;
  final w = List<int>.filled(64, 0);
  for (var off = 0; off < padded.length; off += 64) {
    for (var i = 0; i < 16; i++) {
      w[i] = bd.getUint32(off + i * 4);
    }
    for (var i = 16; i < 64; i++) {
      final s0 = rotr(w[i - 15], 7) ^ rotr(w[i - 15], 18) ^ (w[i - 15] >> 3);
      final s1 = rotr(w[i - 2], 17) ^ rotr(w[i - 2], 19) ^ (w[i - 2] >> 10);
      w[i] = (w[i - 16] + s0 + w[i - 7] + s1) & 0xFFFFFFFF;
    }
    var a = h[0], b = h[1], c = h[2], d = h[3], e = h[4], f = h[5], g = h[6], hh = h[7];
    for (var i = 0; i < 64; i++) {
      final s1 = rotr(e, 6) ^ rotr(e, 11) ^ rotr(e, 25);
      final ch = (e & f) ^ (~e & 0xFFFFFFFF & g);
      final t1 = (hh + s1 + ch + k[i] + w[i]) & 0xFFFFFFFF;
      final s0 = rotr(a, 2) ^ rotr(a, 13) ^ rotr(a, 22);
      final maj = (a & b) ^ (a & c) ^ (b & c);
      final t2 = (s0 + maj) & 0xFFFFFFFF;
      hh = g;
      g = f;
      f = e;
      e = (d + t1) & 0xFFFFFFFF;
      d = c;
      c = b;
      b = a;
      a = (t1 + t2) & 0xFFFFFFFF;
    }
    h[0] = (h[0] + a) & 0xFFFFFFFF;
    h[1] = (h[1] + b) & 0xFFFFFFFF;
    h[2] = (h[2] + c) & 0xFFFFFFFF;
    h[3] = (h[3] + d) & 0xFFFFFFFF;
    h[4] = (h[4] + e) & 0xFFFFFFFF;
    h[5] = (h[5] + f) & 0xFFFFFFFF;
    h[6] = (h[6] + g) & 0xFFFFFFFF;
    h[7] = (h[7] + hh) & 0xFFFFFFFF;
  }
  return h.map((v) => v.toRadixString(16).padLeft(8, '0')).join();
}
