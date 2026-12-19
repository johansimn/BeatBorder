// Update checks: version comparison against the Mac's Updater.swift (test/fixtures/theme.json
// holds Swift's isNewer results), GitHub release parsing, the asset choice per platform, the
// SHA-256 checksum check and the 24-hour auto-check, with an injected fake network.

import 'dart:convert';
import 'dart:typed_data';

import 'package:beatborder_mobile/core/settings.dart';
import 'package:beatborder_mobile/core/updater.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fixtures.dart';

const releaseJson = '''
{"tag_name":"v1.4.0","name":"BeatBorder 1.4","body":"Faster beats.","html_url":"https://github.com/johansimn/BeatBorder/releases/tag/v1.4.0",
 "assets":[
  {"name":"BeatBorder.zip","browser_download_url":"https://example.invalid/BeatBorder.zip","size":10},
  {"name":"BeatBorder-windows.zip","browser_download_url":"https://example.invalid/w.zip","size":10},
  {"name":"BeatBorder.apk","browser_download_url":"https://example.invalid/BeatBorder.apk","size":5},
  {"name":"BeatBorder.apk.sha256","browser_download_url":"https://example.invalid/BeatBorder.apk.sha256","size":64}
 ]}''';

void main() {
  test('isNewer matches the Mac', () {
    final fx = loadFixture('theme.json') as Map<String, dynamic>;
    for (final row in fx['isNewer'] as List) {
      expect(Updater.isNewer(row[0] as String, row[1] as String), row[2], reason: '${row[0]} vs ${row[1]}');
    }
    expect(Updater.displayVersion(' v1.4.0 '), '1.4.0');
  });

  test('SHA-256', () {
    expect(sha256Hex(Uint8List(0)), 'e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855');
    expect(sha256Hex(Uint8List.fromList(utf8.encode('abc'))),
        'ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad');
    expect(sha256Hex(Uint8List.fromList(utf8.encode('abcdbcdecdefdefgefghfghighijhijkijkljklmklmnlmnomnopnopq'))),
        '248d6a61d20638b8e5c026930c3e6039a33ce45964ff2167f6ecedd419db06c1');
    expect(sha256Hex(Uint8List.fromList(List.filled(1000, 0x61))),
        '41edece42d63e8d9bf515a9ba6932e1c20cbc9f5a5d134645adb5db1b9737ea3');
  });

  test('release parsing and asset choice', () {
    final r = GitHubRelease.parse(releaseJson);
    expect(r.tagName, 'v1.4.0');
    expect(Updater.pickAsset(r, UpdatePlatform.android)!.name, 'BeatBorder.apk');
    expect(Updater.pickAsset(r, UpdatePlatform.ios), isNull);
    expect(() => GitHubRelease.parse('{"tag_name":"v1"}'), throwsA(isA<UpdateError>()));
    expect(() => GitHubRelease.parse('nope'), throwsA(isA<UpdateError>()));
  });

  test('check, download and verify through an injected fetch', () async {
    final apk = Uint8List.fromList(utf8.encode('APK!'));
    var checksum = '${sha256Hex(apk)}  BeatBorder.apk\n';
    final requests = <Uri>[];
    Future<UpdateHttpResponse> fetch(Uri url, Map<String, String> headers, Duration timeout) async {
      requests.add(url);
      expect(headers['User-Agent'], startsWith('BeatBorder/'));
      final path = url.path;
      if (path.endsWith('/releases/latest')) return UpdateHttpResponse(200, Uint8List.fromList(utf8.encode(releaseJson)));
      if (path.endsWith('.sha256')) return UpdateHttpResponse(200, Uint8List.fromList(utf8.encode(checksum)));
      if (path.endsWith('.apk')) return UpdateHttpResponse(200, apk);
      return UpdateHttpResponse(404, Uint8List(0));
    }

    var now = DateTime.utc(2026, 1, 1);
    final store = MemoryKeyValueStore();
    final u = Updater(fetch: fetch, localVersion: '1.3.0', platform: UpdatePlatform.android, store: store, clock: () => now);
    expect(u.autoCheckDue, isTrue);
    final result = await u.check();
    expect(result.status, UpdateStatus.available);
    expect(result.title, 'BeatBorder 1.4.0 is available');
    expect(result.message, 'You have 1.3.0.\n\nFaster beats.');
    expect(requests.first.toString(), 'https://api.github.com/repos/johansimn/BeatBorder/releases/latest');
    expect(u.autoCheckDue, isFalse);
    now = now.add(const Duration(hours: 25));
    expect(u.autoCheckDue, isTrue);
    u.autoCheckEnabled = false;
    expect(u.autoCheckDue, isFalse);

    expect(await u.download(result.release!, result.asset!), apk);
    checksum = '${'0' * 64}  BeatBorder.apk';
    await expectLater(u.download(result.release!, result.asset!), throwsA(isA<UpdateError>()));

    final ios = Updater(fetch: fetch, localVersion: '1.3.0', platform: UpdatePlatform.ios, store: store);
    final r2 = await ios.check();
    expect(r2.status, UpdateStatus.available);
    expect(r2.asset, isNull);
    final same = Updater(fetch: fetch, localVersion: '1.4', platform: UpdatePlatform.android, store: store);
    expect((await same.check()).status, UpdateStatus.upToDate);
  });
}
