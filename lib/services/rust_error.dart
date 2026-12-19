/// Strips flutter_rust_bridge's `AnyhowException(...)` wrapper for display.
String unwrapRustError(Object error) {
  final msg = '$error';
  const prefix = 'AnyhowException(';
  if (msg.startsWith(prefix) && msg.endsWith(')')) {
    return msg.substring(prefix.length, msg.length - 1);
  }
  return msg;
}
