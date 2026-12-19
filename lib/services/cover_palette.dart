import 'dart:typed_data';

import '../src/rust/api.dart' as rust;
import '../src/rust/frb_generated.dart';

/// Rust-offloaded cover hue extraction (`fqapi-reader::palette`).
Future<double?> coverPaletteHueFromRgbaAsync(Uint8List rgba, {int stride = 1}) {
  if (rgba.isEmpty || !RustLib.instance.initialized) {
    return Future.value(null);
  }
  return rust.extractCoverPaletteHueNative(
    rgba: rgba,
    stride: stride < 1 ? 1 : stride,
  );
}
