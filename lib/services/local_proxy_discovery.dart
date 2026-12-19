import '../src/rust/api.dart' as rust;
import '../src/rust/frb_generated.dart';

class LocalProxyCandidate {
  const LocalProxyCandidate({required this.url, required this.label});

  final String url;
  final String label;
}

/// Thin wrapper around Rust loopback proxy discovery (`fqapi-upstream::proxy_discovery`).
class LocalProxyDiscovery {
  LocalProxyDiscovery({
    this.explicitEndpoints,
    this.maxConcurrent = 8,
    this.timeout = const Duration(milliseconds: 750),
  }) {
    if (maxConcurrent < 1 || maxConcurrent > 32) {
      throw ArgumentError.value(maxConcurrent, 'maxConcurrent', 'Must be 1–32');
    }
    if (timeout <= Duration.zero) {
      throw ArgumentError.value(timeout, 'timeout', 'Must be positive');
    }
  }

  final List<String>? explicitEndpoints;
  final int maxConcurrent;
  final Duration timeout;

  Future<List<LocalProxyCandidate>> discover() async {
    if (!RustLib.instance.initialized) return const [];
    final found = await rust.discoverLocalProxiesNative(
      explicitEndpoints: explicitEndpoints,
      maxConcurrent: maxConcurrent,
      timeoutMs: BigInt.from(timeout.inMilliseconds),
    );
    return [
      for (final c in found) LocalProxyCandidate(url: c.url, label: c.label),
    ];
  }
}
