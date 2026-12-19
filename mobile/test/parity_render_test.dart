// Renders the parity frame specs (tools/parity/frames.py) with glow.frag through the app's own
// GlowRenderer into premultiplied RGBA PNGs laid out like tools/parity/macrender, for
// tools/parity/compare.py to diff against the Mac's Metal shader. Run by tools/parity/run.sh:
//   flutter test test/parity_render_test.dart --dart-define=PARITY_FRAMES=<frames.json> \
//     --dart-define=PARITY_OUT=<dir>
// Skipped without those defines.

import 'dart:convert';
import 'dart:io';

import 'package:beatborder_mobile/render/glow_renderer.dart';
import 'package:beatborder_mobile/render/glow_textures.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/glow_specs.dart';
import 'support/png.dart';

const framesPath = String.fromEnvironment('PARITY_FRAMES');
const outPath = String.fromEnvironment('PARITY_OUT');

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('renders the parity frames', () async {
    final specs = (jsonDecode(File(framesPath).readAsStringSync()) as Map<String, dynamic>)['frames'] as List;
    Directory(outPath).createSync(recursive: true);
    // The specs' rings are the Mac LUT's values as they are (no colour conversion).
    final renderer = await GlowRenderer.load(colorSpace: GlowColorSpace.displayP3);
    for (var i = 0; i < specs.length; i++) {
      final spec = specs[i] as Map<String, dynamic>;
      // Each spec brings its own ring: a new LUT version makes the renderer upload it.
      final rgba = await renderSpec(renderer, spec, lutVersion: i + 1);
      File('$outPath/${spec['name']}.png')
          .writeAsBytesSync(encodePng(rgba, spec['width'] as int, spec['height'] as int));
    }
    renderer.dispose();
    // ignore: avoid_print
    print('parity_render_test: wrote ${specs.length} frames to $outPath');
  }, skip: framesPath.isEmpty || outPath.isEmpty ? 'needs --dart-define=PARITY_FRAMES=... and PARITY_OUT=...' : false,
      timeout: const Timeout(Duration(minutes: 10)));
}
