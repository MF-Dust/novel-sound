/// Sentence-level 句高亮 ranges for the system TTS reader wash.
/// UTF-16 boundary scanning runs synchronously in Rust (`fqapi-reader::narration`).
library;

import '../src/rust/api.dart' as rust;
import '../src/rust/frb_generated.dart';

/// The range the reader paints for the 句高亮.
({int start, int end})? sentenceHighlightRange(
  String text, {
  required int offset,
  required int pieceStart,
  required int pieceEnd,
  required bool precise,
}) {
  if (pieceEnd <= pieceStart) return null;
  final piece = (start: pieceStart, end: pieceEnd);
  if (!precise) return piece;
  return sentenceRangeAt(text, offset, lower: pieceStart, upper: pieceEnd) ??
      piece;
}

/// The next utterance UTF-16 slice starting at [cursor] (surrogate-safe).
({int start, int end})? nextSentenceRange(
  String text,
  int cursor, {
  required int maxLength,
}) {
  if (!RustLib.instance.initialized) {
    throw StateError('Rust 核心尚未初始化，无法切分朗读句子');
  }
  final range = rust.nextSentenceRangeSync(
    text: text,
    cursor: cursor,
    maxLength: maxLength,
  );
  return range == null ? null : (start: range.start, end: range.end);
}

/// The sentence UTF-16 range around [offset], clamped to `[lower, upper)`.
({int start, int end})? sentenceRangeAt(
  String text,
  int offset, {
  required int lower,
  required int upper,
}) {
  if (!RustLib.instance.initialized) {
    throw StateError('Rust 核心尚未初始化，无法定位朗读句子');
  }
  final range = rust.sentenceRangeAtSync(
    text: text,
    offset: offset,
    lower: lower,
    upper: upper,
  );
  return range == null ? null : (start: range.start, end: range.end);
}
