part of '../ai_models.dart';

/// One edit exactly as the model returned it. `category`/`reason` are display
/// metadata only and never participate in locating or composing an edit.
@immutable
class AiRawEdit {
  const AiRawEdit({
    required this.original,
    required this.replacement,
    required this.category,
    required this.reason,
  });

  final String original;
  final String replacement;
  final String category;
  final String reason;

  Map<String, dynamic> toJson() => {
    'original': original,
    'replacement': replacement,
    'category': category,
    'reason': reason,
  };

  AiRawEdit copyWith({
    String? original,
    String? replacement,
    String? category,
    String? reason,
  }) => AiRawEdit(
    original: original ?? this.original,
    replacement: replacement ?? this.replacement,
    category: category ?? this.category,
    reason: reason ?? this.reason,
  );
}

/// A validated, located edit. Source coordinates are half-open UTF-16 offsets
/// in the chapter's `requestText` (paragraphs joined by `\n`). Display
/// coordinates are half-open offsets in the composed body text, including the
/// structural newlines between paragraphs.
@immutable
class AiEditSpan {
  const AiEditSpan({
    required this.editIndex,
    required this.blockIndex,
    required this.paragraphIndex,
    required this.sourceStart,
    required this.sourceEnd,
    required this.displayStart,
    required this.displayEnd,
    required this.original,
    required this.replacement,
    required this.category,
    required this.reason,
    this.approved = false,
  });

  final int editIndex;
  final int blockIndex;
  final int paragraphIndex;
  final int sourceStart;
  final int sourceEnd;
  final int displayStart;
  final int displayEnd;
  final String original;
  final String replacement;
  final String category;
  final String reason;

  /// True when this span was replayed from a `keep_approved_edit` protection
  /// rather than returned by the current model run.
  final bool approved;

  int get sourceLength => sourceEnd - sourceStart;
  int get displayLength => displayEnd - displayStart;
  bool get isDeletion => replacement.isEmpty;

  Map<String, dynamic> toJson() => {
    'editIndex': editIndex,
    'blockIndex': blockIndex,
    'paragraphIndex': paragraphIndex,
    'sourceStart': sourceStart,
    'sourceEnd': sourceEnd,
    'displayStart': displayStart,
    'displayEnd': displayEnd,
    'original': original,
    'replacement': replacement,
    'category': category,
    'reason': reason,
    if (approved) 'approved': true,
  };

  static AiEditSpan? fromJson(Object? raw) {
    final map = _mapOrNull(raw);
    if (map == null) return null;
    final sourceStart = _intOrNull(map['sourceStart']);
    final sourceEnd = _intOrNull(map['sourceEnd']);
    final original = map['original'];
    final replacement = map['replacement'];
    if (sourceStart == null || sourceEnd == null || sourceEnd < sourceStart) {
      return null;
    }
    if (original is! String || replacement is! String) return null;
    return AiEditSpan(
      editIndex: _intOrNull(map['editIndex']) ?? 0,
      blockIndex: _intOrNull(map['blockIndex']) ?? 0,
      paragraphIndex: _intOrNull(map['paragraphIndex']) ?? 0,
      sourceStart: sourceStart,
      sourceEnd: sourceEnd,
      displayStart: _intOrNull(map['displayStart']) ?? sourceStart,
      displayEnd: _intOrNull(map['displayEnd']) ?? sourceEnd,
      original: original,
      replacement: replacement,
      category: map['category'] is String ? map['category'] as String : '其他',
      reason: map['reason'] is String ? map['reason'] as String : '',
      approved: map['approved'] == true,
    );
  }

  AiEditSpan copyWith({int? displayStart, int? displayEnd, bool? approved}) =>
      AiEditSpan(
        editIndex: editIndex,
        blockIndex: blockIndex,
        paragraphIndex: paragraphIndex,
        sourceStart: sourceStart,
        sourceEnd: sourceEnd,
        displayStart: displayStart ?? this.displayStart,
        displayEnd: displayEnd ?? this.displayEnd,
        original: original,
        replacement: replacement,
        category: category,
        reason: reason,
        approved: approved ?? this.approved,
      );
}

@immutable
class AiChapterSnapshot {
  const AiChapterSnapshot({
    required this.paragraphs,
    required this.paragraphBlockIndices,
    required this.paragraphStarts,
    required this.requestText,
    required this.canonicalHash,
    required this.canonicalVersion,
    required this.sourceUtf16Length,
    required this.paragraphBoundaryFingerprint,
  });

  final List<String> paragraphs;

  /// Index into the original [ChapterContent.blocks] for each paragraph.
  final List<int> paragraphBlockIndices;

  /// Start offset of each paragraph in [requestText].
  final List<int> paragraphStarts;

  final String requestText;
  final String canonicalHash;
  final int canonicalVersion;
  final int sourceUtf16Length;

  /// Stable digest of the paragraph count and per-paragraph UTF-16 lengths.
  /// It lets a reader reject a snapshot whose boundaries changed even if the
  /// hash unexpectedly collides.
  final String paragraphBoundaryFingerprint;

  int get paragraphCount => paragraphs.length;

  int? paragraphIndexAt(int offset, {bool endBias = false}) {
    if (paragraphs.isEmpty) return null;
    final target = offset.clamp(0, requestText.length);
    for (var i = 0; i < paragraphs.length; i++) {
      final start = paragraphStarts[i];
      final end = start + paragraphs[i].length;
      if (target >= start && (target < end || (endBias && target == end))) {
        return i;
      }
    }
    if (target == requestText.length && paragraphs.isNotEmpty) {
      return paragraphs.length - 1;
    }
    return null;
  }

  int paragraphStart(int index) => paragraphStarts[index];
  int paragraphEnd(int index) =>
      paragraphStarts[index] + paragraphs[index].length;

  int localOffset(int paragraphIndex, int absoluteOffset) =>
      absoluteOffset - paragraphStarts[paragraphIndex];
}

@immutable
class AiValidationIssue {
  const AiValidationIssue({
    required this.code,
    this.path,
    this.editIndex,
    this.editIndices = const [],
    this.start,
    this.end,
    this.occurrences,
    this.detailKey,
  });

  final String code;
  final String? path;
  final int? editIndex;
  final List<int> editIndices;
  final int? start;
  final int? end;
  final int? occurrences;
  final String? detailKey;

  Map<String, dynamic> toJson() => {
    'code': code,
    if (path != null) 'path': path,
    if (editIndex != null) 'editIndex': editIndex,
    if (editIndices.isNotEmpty) 'editIndices': editIndices,
    if (start != null) 'start': start,
    if (end != null) 'end': end,
    if (occurrences != null) 'occurrences': occurrences,
    if (detailKey != null) 'detailKey': detailKey,
  };
}

@immutable
class AiValidationResult {
  const AiValidationResult._({
    required this.valid,
    required this.edits,
    required this.spans,
    required this.errors,
  });

  factory AiValidationResult.success({
    required List<AiRawEdit> edits,
    required List<AiEditSpan> spans,
  }) => AiValidationResult._(
    valid: true,
    edits: List.unmodifiable(edits),
    spans: List.unmodifiable(spans),
    errors: const [],
  );

  factory AiValidationResult.failure(List<AiValidationIssue> errors) =>
      AiValidationResult._(
        valid: false,
        edits: const [],
        spans: const [],
        errors: List.unmodifiable(errors),
      );

  final bool valid;
  final List<AiRawEdit> edits;
  final List<AiEditSpan> spans;
  final List<AiValidationIssue> errors;

  bool get hasErrors => errors.isNotEmpty;
}
