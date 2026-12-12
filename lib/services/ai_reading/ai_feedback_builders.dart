part of 'ai_feedback.dart';

AiFeedbackProtection? _protectionFor({
  required AiFeedbackCase feedback,
  required AiEditSpan span,
  required AiChapterSnapshot snapshot,
  required DateTime now,
}) {
  if (feedback.kind == AiFeedbackKind.good) {
    return AiFeedbackProtection(
      protectionId: _newId('pr'),
      sourceFeedbackId: feedback.feedbackId,
      sourceFeedbackRevision: feedback.caseRevision,
      bookId: feedback.bookId,
      chapterId: feedback.chapterId,
      canonicalVersion: snapshot.canonicalVersion,
      canonicalHash: snapshot.canonicalHash,
      sourceStart: span.sourceStart,
      sourceEnd: span.sourceEnd,
      sourceText: span.original,
      paragraphIndex: span.paragraphIndex,
      policy: AiProtectionPolicy.keepApprovedEdit,
      status: AiProtectionStatus.active,
      approvedEdit: AiApprovedEdit(
        original: span.original,
        replacement: span.replacement,
        sourceStart: span.sourceStart,
        sourceEnd: span.sourceEnd,
        paragraphIndex: span.paragraphIndex,
        category: span.category,
        reason: span.reason,
        sourceEditIndex: span.editIndex,
      ),
      createdAt: now,
      updatedAt: now,
    );
  }
  if (feedback.kind == AiFeedbackKind.shouldNotChange) {
    return AiFeedbackProtection(
      protectionId: _newId('pr'),
      sourceFeedbackId: feedback.feedbackId,
      sourceFeedbackRevision: feedback.caseRevision,
      bookId: feedback.bookId,
      chapterId: feedback.chapterId,
      canonicalVersion: snapshot.canonicalVersion,
      canonicalHash: snapshot.canonicalHash,
      sourceStart: span.sourceStart,
      sourceEnd: span.sourceEnd,
      sourceText: span.original,
      paragraphIndex: span.paragraphIndex,
      policy: AiProtectionPolicy.keepOriginal,
      status: AiProtectionStatus.active,
      createdAt: now,
      updatedAt: now,
    );
  }
  return null;
}

AiFeedbackProtection? _protectionFromExisting({
  required AiFeedbackCase feedback,
  required DateTime now,
}) {
  if (feedback.kind == AiFeedbackKind.shouldNotChange) {
    return AiFeedbackProtection(
      protectionId: _newId('pr'),
      sourceFeedbackId: feedback.feedbackId,
      sourceFeedbackRevision: feedback.caseRevision,
      bookId: feedback.bookId,
      chapterId: feedback.chapterId,
      canonicalVersion: feedback.canonicalVersion,
      canonicalHash: feedback.canonicalHash,
      sourceStart: feedback.anchor.sourceStart,
      sourceEnd: feedback.anchor.sourceEnd,
      sourceText: feedback.anchor.sourceText,
      paragraphIndex: feedback.anchor.paragraphIndex,
      policy: AiProtectionPolicy.keepOriginal,
      status: AiProtectionStatus.active,
      createdAt: now,
      updatedAt: now,
    );
  }
  if (feedback.kind != AiFeedbackKind.good) return null;
  final observation = feedback.originalObservation;
  if (observation == null) return null;
  final original = observation['original'];
  final replacement = observation['replacement'];
  if (original is! String || replacement is! String) return null;
  return AiFeedbackProtection(
    protectionId: _newId('pr'),
    sourceFeedbackId: feedback.feedbackId,
    sourceFeedbackRevision: feedback.caseRevision,
    bookId: feedback.bookId,
    chapterId: feedback.chapterId,
    canonicalVersion: feedback.canonicalVersion,
    canonicalHash: feedback.canonicalHash,
    sourceStart: feedback.anchor.sourceStart,
    sourceEnd: feedback.anchor.sourceEnd,
    sourceText: feedback.anchor.sourceText,
    paragraphIndex: feedback.anchor.paragraphIndex,
    policy: AiProtectionPolicy.keepApprovedEdit,
    status: AiProtectionStatus.active,
    approvedEdit: AiApprovedEdit(
      original: original,
      replacement: replacement,
      sourceStart: feedback.anchor.sourceStart,
      sourceEnd: feedback.anchor.sourceEnd,
      paragraphIndex: feedback.anchor.paragraphIndex,
      category: observation['category'] is String
          ? observation['category'] as String
          : null,
      reason: observation['reason'] is String
          ? observation['reason'] as String
          : null,
      sourceEditIndex: observation['sourceEditIndex'] is int
          ? observation['sourceEditIndex'] as int
          : null,
    ),
    createdAt: now,
    updatedAt: now,
  );
}

AiFeedbackAssertion _assertionForEdit(
  AiFeedbackKind kind,
  AiEditSpan span,
  String? expectedText,
) {
  return switch (kind) {
    AiFeedbackKind.good => AiFeedbackAssertion(
      type: 'must_equal',
      expectedText: span.replacement,
      assertionAnchorStart: span.sourceStart,
      assertionAnchorEnd: span.sourceEnd,
    ),
    AiFeedbackKind.shouldNotChange => AiFeedbackAssertion(
      type: 'must_remain_original',
      assertionAnchorStart: span.sourceStart,
      assertionAnchorEnd: span.sourceEnd,
    ),
    AiFeedbackKind.wrongChange => AiFeedbackAssertion(
      type: expectedText == null || expectedText.trim().isEmpty
          ? 'must_not_equal'
          : 'must_equal',
      expectedText: expectedText,
      forbiddenReplacement: span.replacement,
      assertionAnchorStart: span.sourceStart,
      assertionAnchorEnd: span.sourceEnd,
    ),
    AiFeedbackKind.missedChange => AiFeedbackAssertion(
      type: expectedText == null || expectedText.trim().isEmpty
          ? 'manual_review'
          : 'must_equal',
      expectedText: expectedText,
      assertionAnchorStart: span.sourceStart,
      assertionAnchorEnd: span.sourceEnd,
    ),
  };
}

AiFeedbackAssertion _assertionForUpdate(
  AiFeedbackCase feedback,
  AiFeedbackKind kind, {
  String? expectedText,
}) {
  if (kind == AiFeedbackKind.shouldNotChange) {
    return AiFeedbackAssertion(
      type: 'must_remain_original',
      assertionAnchorStart: feedback.anchor.sourceStart,
      assertionAnchorEnd: feedback.anchor.sourceEnd,
    );
  }
  if (kind == AiFeedbackKind.good) {
    final observation = feedback.originalObservation;
    final replacement = observation?['replacement'];
    return AiFeedbackAssertion(
      type: 'must_equal',
      expectedText: replacement is String
          ? replacement
          : feedback.assertion.expectedText,
      assertionAnchorStart: feedback.anchor.sourceStart,
      assertionAnchorEnd: feedback.anchor.sourceEnd,
    );
  }
  return AiFeedbackAssertion(
    type: expectedText == null || expectedText.trim().isEmpty
        ? (kind == AiFeedbackKind.wrongChange
              ? 'must_not_equal'
              : 'manual_review')
        : 'must_equal',
    expectedText: expectedText ?? feedback.assertion.expectedText,
    forbiddenReplacement: feedback.assertion.forbiddenReplacement,
    assertionAnchorStart: feedback.anchor.sourceStart,
    assertionAnchorEnd: feedback.anchor.sourceEnd,
  );
}

AiFeedbackAggregate _aggregate(
  AiFeedbackAggregate? current, {
  required String bookId,
  required String chapterId,
  required int canonicalVersion,
  required String canonicalHash,
  required List<AiFeedbackCase> cases,
  required List<AiFeedbackProtection> protections,
}) => AiFeedbackAggregate(
  bookId: bookId,
  chapterId: chapterId,
  canonicalVersion: canonicalVersion,
  canonicalHash: canonicalHash,
  aggregateRevision: current?.aggregateRevision ?? 0,
  cases: cases,
  protections: protections,
  updatedAt: DateTime.now(),
);

String _newId(String prefix) {
  final random = Random.secure();
  final bytes = List<int>.generate(12, (_) => random.nextInt(256));
  return '${prefix}_${base64Url.encode(bytes).replaceAll('=', '')}';
}
