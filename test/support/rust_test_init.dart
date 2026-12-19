import 'dart:io';

import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated_io.dart';
import 'package:fqapp/src/rust/frb_generated.dart';

/// Initializes `RustLib` for host unit tests using the compiled workspace cdylib.
Future<void> initRustForTest() async {
  if (RustLib.instance.initialized) return;
  final candidates = [
    'rust/target/release/libfqapi_core.so',
    'rust/target/x86_64-unknown-linux-gnu/release/libfqapi_core.so',
    'rust/target/debug/libfqapi_core.so',
    'build/linux/x64/release/bundle/lib/libfqapi_core.so',
    'build/linux/x64/debug/bundle/lib/libfqapi_core.so',
  ];
  for (final path in candidates) {
    final file = File(path);
    if (file.existsSync()) {
      await RustLib.init(
        externalLibrary: ExternalLibrary.open(file.absolute.path),
      );
      return;
    }
  }
  throw StateError('找不到 libfqapi_core.so，请先运行 cargo build --release');
}
