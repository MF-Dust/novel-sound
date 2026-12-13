import '../models/text_replacement_rule.dart';
import '../src/rust/api.dart';
import '../src/rust/frb_generated.dart';
import '../src/rust/reader.dart';
import 'ai_reading/ai_models.dart';
import 'chapter_text_formatter.dart';
import 'text_replacement_engine.dart';

/// Outcome of validating replacement rules in the Rust reader core.
class RuleValidationResult {
  const RuleValidationResult({
    required this.ok,
    required this.fallbackToDart,
    this.error,
  });

  final bool ok;
  final bool fallbackToDart;
  final String? error;
}

/// Decoded chapter content plus optional Rust-accelerated replacement, AI
/// canonical snapshot, and dialogue ranges.
class PreparedChapterBundle {
  const PreparedChapterBundle({
    required this.source,
    this.replacement,
    this.aiSnapshot,
    this.aiSnapshotError,
    this.dialogueRanges,
  });

  final ChapterContent source;

  /// Null when Rust signalled `replacementFallbackToDart`.
  final TextReplacementResult? replacement;
  final AiChapterSnapshot? aiSnapshot;
  final String? aiSnapshotError;

  /// Keyed by 0-based `sourceIndex` into `source.blocks`; null when not
  /// requested or when replacement fell back to Dart.
  final Map<int, List<(int, int)>>? dialogueRanges;
}

/// Bridge to Rust off-isolate chapter parsing, replacement, AI canonical hashing,
/// and dialogue range scanning.
class RustReaderBridge {
  RustReaderBridge._();

  static bool get isReady => RustLib.instance.initialized;

  static ChapterContent toChapterContent(ParsedChapter parsed) =>
      ChapterContent(
        blocks: [
          for (final block in parsed.blocks)
            block.isImage
                ? ChapterImage(
                    url: block.url,
                    alt: block.alt,
                    width: block.width,
                    height: block.height,
                  )
                : ChapterParagraph(
                    block.text,
                    paraIndex: block.paraIndex,
                    startMs: block.startMs,
                    isImageCaption: block.isImageCaption,
                    blkSpans: [
                      for (final span in block.blkSpans)
                        ChapterBlkSpan(
                          elementIndex: span.elementIndex,
                          start: span.start,
                          length: span.length,
                          startOffsetInPara: span.startOffsetInPara,
                        ),
                    ],
                  ),
        ],
        legacyText: parsed.legacyText,
        illustrationsChecked: parsed.illustrationsChecked,
        paragraphIdsChecked: parsed.paragraphIdsChecked,
        timelineChecked: parsed.timelineChecked,
      );

  static Future<ChapterContent?> parseChapterHtml(
    String source, {
    String? baseUrl,
  }) async {
    if (!isReady) return null;
    final parsed = await _wrapNativeError(
      () => parseChapterHtmlNative(source: source, baseUrl: baseUrl),
    );
    return toChapterContent(parsed);
  }

  static Future<ChapterContent?> parseChapterCache(String cacheText) async {
    if (!isReady) return null;
    final parsed = await _wrapNativeError(
      () => parseChapterCacheNative(cacheText: cacheText),
    );
    return toChapterContent(parsed);
  }

  static Future<PreparedChapterBundle?> prepareChapter({
    required String cacheText,
    required String chapterTitle,
    required TextReplacementSnapshot customSnapshot,
    required bool computeAiSnapshot,
    required bool computeDialogueRanges,
  }) async {
    if (!isReady) return null;
    final res = await _wrapNativeError(
      () => prepareChapterNative(
        cacheText: cacheText,
        chapterTitle: chapterTitle,
        replacementEnabled: customSnapshot.enabled,
        replacementRules: _toRuleInputs(customSnapshot.rules),
        computeAiSnapshot: computeAiSnapshot,
        computeDialogueRanges: computeDialogueRanges,
      ),
    );
    final source = toChapterContent(res.chapter);
    final replacement = _buildReplacementResult(source, res, customSnapshot);
    final aiSnapshot = _toAiSnapshot(source, res.aiSnapshot);
    final dialogueRanges =
        computeDialogueRanges && !res.replacementFallbackToDart
        ? Map<int, List<(int, int)>>.unmodifiable({
            for (final dto in res.dialogueRanges)
              dto.blockIndex: List<(int, int)>.unmodifiable([
                for (final range in dto.ranges) (range.start, range.end),
              ]),
          })
        : null;
    return PreparedChapterBundle(
      source: source,
      replacement: replacement,
      aiSnapshot: aiSnapshot,
      aiSnapshotError: res.aiSnapshotError,
      dialogueRanges: dialogueRanges,
    );
  }

  /// Runs Rust replacement on an already-parsed [source] while preserving exact
  /// object identity for `result.source` and unchanged blocks.
  static Future<TextReplacementResult?> replaceChapterContent({
    required ChapterContent source,
    required String chapterTitle,
    required TextReplacementSnapshot snapshot,
  }) async {
    if (!isReady) return null;
    if (!snapshot.active) {
      return TextReplacementResult(
        source: source,
        content: source,
        snapshotRevision: snapshot.revision,
      );
    }
    final res = await _wrapNativeError(
      () => prepareChapterNative(
        cacheText: source.toCacheText(),
        chapterTitle: chapterTitle,
        replacementEnabled: snapshot.enabled,
        replacementRules: _toRuleInputs(snapshot.rules),
        computeAiSnapshot: false,
        computeDialogueRanges: false,
      ),
    );
    return _buildReplacementResult(source, res, snapshot);
  }

  static Future<RuleValidationResult?> validateReplacementRules(
    List<TextReplacementRule> rules,
  ) async {
    if (!isReady) return null;
    final outcome = await _wrapNativeError(
      () => validateReplacementRulesNative(rules: _toRuleInputs(rules)),
    );
    return RuleValidationResult(
      ok: outcome.ok,
      fallbackToDart: outcome.fallbackToDart,
      error: outcome.error,
    );
  }

  static Future<T> _wrapNativeError<T>(Future<T> Function() call) async {
    try {
      return await call();
    } on Exception {
      rethrow;
    } catch (error) {
      throw FormatException('$error');
    }
  }

  static List<ReplacementRuleInput> _toRuleInputs(
    List<TextReplacementRule> rules,
  ) => [
    for (final rule in rules)
      ReplacementRuleInput(
        id: rule.id,
        pattern: rule.pattern,
        replacement: rule.replacement,
        isRegex: rule.isRegex,
        enabled: rule.enabled,
      ),
  ];

  static TextReplacementResult? _buildReplacementResult(
    ChapterContent source,
    PreparedChapterResult res,
    TextReplacementSnapshot snapshot,
  ) {
    if (res.replacementFallbackToDart) return null;
    if (res.replacementError != null) {
      return TextReplacementResult(
        source: source,
        content: source,
        snapshotRevision: snapshot.revision,
        error: res.replacementError,
      );
    }
    if (!snapshot.active || res.replacements.isEmpty) {
      return TextReplacementResult(
        source: source,
        content: source,
        snapshotRevision: snapshot.revision,
      );
    }
    final byBlock = <int, BlockReplacementDto>{};
    final paragraphMaps = <int, TextOffsetMap>{};
    for (final dto in res.replacements) {
      byBlock[dto.blockIndex] = dto;
      paragraphMaps[dto.blockIndex] = TextOffsetMap.fromRawStages(
        dto.sourceUtf16Len,
        dto.displayUtf16Len,
        [
          for (final stage in dto.stages)
            [
              for (final edit in stage.edits)
                (
                  start: edit.start,
                  end: edit.end,
                  outputStart: edit.outputStart,
                  outputEnd: edit.outputEnd,
                ),
            ],
        ],
      );
    }
    return TextReplacementResult(
      source: source,
      snapshotRevision: snapshot.revision,
      paragraphMaps: Map.unmodifiable(paragraphMaps),
      content: ChapterContent(
        blocks: [
          for (var i = 0; i < source.blocks.length; i++)
            if (byBlock[i] case final dto?
                when source.blocks[i] is ChapterParagraph)
              ChapterParagraph(
                dto.text,
                paraIndex: (source.blocks[i] as ChapterParagraph).paraIndex,
                startMs: (source.blocks[i] as ChapterParagraph).startMs,
                isImageCaption:
                    (source.blocks[i] as ChapterParagraph).isImageCaption,
              )
            else
              source.blocks[i],
        ],
        legacyText: source.legacyText,
        illustrationsChecked: source.illustrationsChecked,
        paragraphIdsChecked: source.paragraphIdsChecked,
        timelineChecked: source.timelineChecked,
      ),
    );
  }

  static AiChapterSnapshot? _toAiSnapshot(
    ChapterContent source,
    AiSnapshotDto? dto,
  ) {
    if (dto == null) return null;
    final paragraphs = List<String>.unmodifiable([
      for (final index in dto.paragraphBlockIndices)
        (source.blocks[index] as ChapterParagraph).text,
    ]);
    return AiChapterSnapshot(
      paragraphs: paragraphs,
      paragraphBlockIndices: List<int>.unmodifiable(dto.paragraphBlockIndices),
      paragraphStarts: List<int>.unmodifiable(dto.paragraphStarts),
      requestText: dto.requestText,
      canonicalHash: dto.canonicalHash,
      canonicalVersion: 1,
      sourceUtf16Length: dto.sourceUtf16Length,
      paragraphBoundaryFingerprint: dto.paragraphBoundaryFingerprint,
    );
  }

  /// Scans dialogue ranges for a display [ChapterContent] (e.g. post-AI) off
  /// the Dart UI thread. Returns null when Rust FFI isn't loaded.
  static Future<Map<int, List<(int, int)>>?> scanDialogueRanges(
    ChapterContent content, {
    required String chapterTitle,
  }) async {
    if (!isReady) return null;
    // The native scanner reads only text, image/caption flags and block order.
    // Keep image slots for offsets without serializing URLs or timing metadata.
    final blocks = <ParsedChapterBlock>[
      for (final block in content.blocks)
        if (block is ChapterImage)
          const ParsedChapterBlock(
            isImage: true,
            text: '',
            isImageCaption: false,
            blkSpans: [],
            url: '',
            alt: '',
          )
        else if (block is ChapterParagraph)
          ParsedChapterBlock(
            isImage: false,
            text: block.text,
            isImageCaption: block.isImageCaption,
            blkSpans: const [],
            url: '',
            alt: '',
          ),
    ];
    final rows = await aiScanDialogueRangesNative(
      blocks: blocks,
      chapterTitle: chapterTitle,
    );
    return {
      for (final entry in rows)
        entry.blockIndex: [
          for (final range in entry.ranges) (range.start, range.end),
        ],
    };
  }
}
