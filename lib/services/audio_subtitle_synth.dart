import '../models/audio_extra.dart';
import '../models/audio_time_track.dart';
import '../src/rust/api.dart' as rust;
import '../src/rust/frb_generated.dart';
import '../src/rust/reader.dart' as rust_reader;

/// Synthesizes an approximate subtitle track in Rust (`fqapi-reader::subtitle`).
class SubtitleSynthesis {
  const SubtitleSynthesis._();

  static Future<SubtitleTrack> buildAsync({
    required String text,
    required Duration duration,
    AudioTimeTrack? anchors,
  }) async {
    if (text.isEmpty || duration <= Duration.zero) {
      return SubtitleTrack.empty;
    }
    if (!RustLib.instance.initialized) {
      throw StateError('Rust 核心尚未初始化，无法合成字幕');
    }
    final cues = await rust.synthesizeSubtitlesNative(
      text: text,
      durationMs: duration.inMilliseconds,
      anchors: [
        if (anchors != null)
          for (final p in anchors.points)
            rust_reader.SubtitleAnchorInput(
              startPara: p.startPara,
              startParaOff: p.startParaOff,
              startTimeMs: p.startTime,
              isTitle: p.isTitle,
            ),
      ],
    );
    if (cues.isEmpty) return SubtitleTrack.empty;
    return SubtitleTrack(List.unmodifiable(cues));
  }

  static Future<List<String>> splitSentencesAsync(String text) {
    if (text.isEmpty) return Future.value(const []);
    if (!RustLib.instance.initialized) {
      throw StateError('Rust 核心尚未初始化，无法切句');
    }
    return rust.splitSentencesNative(text: text);
  }
}
