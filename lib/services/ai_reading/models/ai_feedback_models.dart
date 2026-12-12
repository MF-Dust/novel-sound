part of '../ai_models.dart';

@immutable
class AiSourceAnchor {
  const AiSourceAnchor({
    required this.sourceStart,
    required this.sourceEnd,
    required this.paragraphIndex,
    required this.sourceText,
    this.contextBefore = '',
    this.contextAfter = '',
  });

  final int sourceStart;
  final int sourceEnd;
  final int paragraphIndex;
  final String sourceText;
  final String contextBefore;
  final String contextAfter;

  int get length => sourceEnd - sourceStart;

  Map<String, dynamic> toJson() => {
    'sourceStart': sourceStart,
    'sourceEnd': sourceEnd,
    'paragraphIndex': paragraphIndex,
    'sourceText': sourceText,
    if (contextBefore.isNotEmpty) 'contextBefore': contextBefore,
    if (contextAfter.isNotEmpty) 'contextAfter': contextAfter,
  };

  static AiSourceAnchor? fromJson(Object? raw) {
    final map = _mapOrNull(raw);
    if (map == null) return null;
    final start = _intOrNull(map['sourceStart']);
    final end = _intOrNull(map['sourceEnd']);
    final sourceText = map['sourceText'];
    if (start == null || end == null || end < start || sourceText is! String) {
      return null;
    }
    return AiSourceAnchor(
      sourceStart: start,
      sourceEnd: end,
      paragraphIndex: _intOrNull(map['paragraphIndex']) ?? 0,
      sourceText: sourceText,
      contextBefore: map['contextBefore'] is String
          ? map['contextBefore'] as String
          : '',
      contextAfter: map['contextAfter'] is String
          ? map['contextAfter'] as String
          : '',
    );
  }
}

@immutable
class AiFeedbackAssertion {
  const AiFeedbackAssertion({
    required this.type,
    this.expectedText,
    this.forbiddenReplacement,
    this.assertionAnchorStart,
    this.assertionAnchorEnd,
  });

  final String type;
  final String? expectedText;
  final String? forbiddenReplacement;
  final int? assertionAnchorStart;
  final int? assertionAnchorEnd;

  Map<String, dynamic> toJson() => {
    'type': type,
    if (expectedText != null) 'expectedText': expectedText,
    if (forbiddenReplacement != null)
      'forbiddenReplacement': forbiddenReplacement,
    if (assertionAnchorStart != null)
      'assertionAnchorStart': assertionAnchorStart,
    if (assertionAnchorEnd != null) 'assertionAnchorEnd': assertionAnchorEnd,
  };

  static AiFeedbackAssertion fromJson(Object? raw) {
    final map = _mapOrNull(raw) ?? const {};
    return AiFeedbackAssertion(
      type: map['type'] is String ? map['type'] as String : 'manual_review',
      expectedText: map['expectedText'] is String
          ? map['expectedText'] as String
          : null,
      forbiddenReplacement: map['forbiddenReplacement'] is String
          ? map['forbiddenReplacement'] as String
          : null,
      assertionAnchorStart: _intOrNull(map['assertionAnchorStart']),
      assertionAnchorEnd: _intOrNull(map['assertionAnchorEnd']),
    );
  }
}

@immutable
class AiFeedbackHistoryEntry {
  const AiFeedbackHistoryEntry({
    required this.revision,
    required this.kind,
    required this.assertion,
    required this.comment,
    required this.status,
    required this.changedAt,
  });

  final int revision;
  final AiFeedbackKind kind;
  final AiFeedbackAssertion assertion;
  final String comment;
  final AiFeedbackStatus status;
  final DateTime changedAt;

  Map<String, dynamic> toJson() => {
    'revision': revision,
    'kind': kind.name,
    'assertion': assertion.toJson(),
    'comment': comment,
    'status': status.name,
    'changedAt': changedAt.millisecondsSinceEpoch,
  };

  static AiFeedbackHistoryEntry? fromJson(Object? raw) {
    final map = _mapOrNull(raw);
    if (map == null) return null;
    return AiFeedbackHistoryEntry(
      revision: _intOrNull(map['revision']) ?? 1,
      kind: AiFeedbackKind.parse(map['kind']),
      assertion: AiFeedbackAssertion.fromJson(map['assertion']),
      comment: map['comment'] is String ? map['comment'] as String : '',
      status: AiFeedbackStatus.parse(map['status']),
      changedAt: _date(map['changedAt']) ?? DateTime.now(),
    );
  }
}

@immutable
class AiFeedbackCase {
  const AiFeedbackCase({
    required this.feedbackId,
    required this.bookId,
    required this.chapterId,
    required this.canonicalVersion,
    required this.canonicalHash,
    required this.anchor,
    required this.kind,
    required this.assertion,
    required this.comment,
    required this.caseRevision,
    required this.history,
    required this.status,
    required this.protectionEnabled,
    required this.createdAt,
    required this.updatedAt,
    this.originalObservation,
  });

  final String feedbackId;
  final String bookId;
  final String chapterId;
  final int canonicalVersion;
  final String canonicalHash;
  final AiSourceAnchor anchor;
  final AiFeedbackKind kind;
  final AiFeedbackAssertion assertion;
  final String comment;
  final int caseRevision;
  final List<AiFeedbackHistoryEntry> history;
  final AiFeedbackStatus status;
  final bool protectionEnabled;
  final DateTime createdAt;
  final DateTime updatedAt;
  final Map<String, dynamic>? originalObservation;

  bool get isActive => status == AiFeedbackStatus.active;

  AiFeedbackCase copyWith({
    AiFeedbackKind? kind,
    AiFeedbackAssertion? assertion,
    String? comment,
    int? caseRevision,
    List<AiFeedbackHistoryEntry>? history,
    AiFeedbackStatus? status,
    bool? protectionEnabled,
    DateTime? updatedAt,
    Map<String, dynamic>? originalObservation,
  }) => AiFeedbackCase(
    feedbackId: feedbackId,
    bookId: bookId,
    chapterId: chapterId,
    canonicalVersion: canonicalVersion,
    canonicalHash: canonicalHash,
    anchor: anchor,
    kind: kind ?? this.kind,
    assertion: assertion ?? this.assertion,
    comment: comment ?? this.comment,
    caseRevision: caseRevision ?? this.caseRevision,
    history: history ?? this.history,
    status: status ?? this.status,
    protectionEnabled: protectionEnabled ?? this.protectionEnabled,
    createdAt: createdAt,
    updatedAt: updatedAt ?? this.updatedAt,
    originalObservation: originalObservation ?? this.originalObservation,
  );

  Map<String, dynamic> toJson() => {
    'feedbackId': feedbackId,
    'bookId': bookId,
    'chapterId': chapterId,
    'canonicalVersion': canonicalVersion,
    'canonicalHash': canonicalHash,
    'anchor': anchor.toJson(),
    'kind': kind.name,
    'assertion': assertion.toJson(),
    'comment': comment,
    'caseRevision': caseRevision,
    'history': history.map((e) => e.toJson()).toList(),
    'status': status.name,
    'protectionEnabled': protectionEnabled,
    'createdAt': createdAt.millisecondsSinceEpoch,
    'updatedAt': updatedAt.millisecondsSinceEpoch,
    if (originalObservation != null) 'originalObservation': originalObservation,
  };

  static AiFeedbackCase? fromJson(Object? raw) {
    final map = _mapOrNull(raw);
    if (map == null) return null;
    final feedbackId = map['feedbackId'];
    final bookId = map['bookId'];
    final chapterId = map['chapterId'];
    final anchor = AiSourceAnchor.fromJson(map['anchor']);
    if (feedbackId is! String ||
        bookId is! String ||
        chapterId is! String ||
        anchor == null) {
      return null;
    }
    return AiFeedbackCase(
      feedbackId: feedbackId,
      bookId: bookId,
      chapterId: chapterId,
      canonicalVersion: _intOrNull(map['canonicalVersion']) ?? 1,
      canonicalHash: map['canonicalHash'] is String
          ? map['canonicalHash'] as String
          : '',
      anchor: anchor,
      kind: AiFeedbackKind.parse(map['kind']),
      assertion: AiFeedbackAssertion.fromJson(map['assertion']),
      comment: map['comment'] is String ? map['comment'] as String : '',
      caseRevision: _intOrNull(map['caseRevision']) ?? 1,
      history: [
        for (final entry in (map['history'] as List? ?? const []))
          ?AiFeedbackHistoryEntry.fromJson(entry),
      ],
      status: AiFeedbackStatus.parse(map['status']),
      protectionEnabled: map['protectionEnabled'] != false,
      createdAt: _date(map['createdAt']) ?? DateTime.now(),
      updatedAt: _date(map['updatedAt']) ?? DateTime.now(),
      originalObservation: _mapOrNull(map['originalObservation']),
    );
  }
}

@immutable
class AiApprovedEdit {
  const AiApprovedEdit({
    required this.original,
    required this.replacement,
    required this.sourceStart,
    required this.sourceEnd,
    required this.paragraphIndex,
    this.category,
    this.reason,
    this.sourceRunId,
    this.sourceEditIndex,
  });

  final String original;
  final String replacement;
  final int sourceStart;
  final int sourceEnd;
  final int paragraphIndex;
  final String? category;
  final String? reason;
  final String? sourceRunId;
  final int? sourceEditIndex;

  Map<String, dynamic> toJson() => {
    'original': original,
    'replacement': replacement,
    'sourceStart': sourceStart,
    'sourceEnd': sourceEnd,
    'paragraphIndex': paragraphIndex,
    if (category != null) 'category': category,
    if (reason != null) 'reason': reason,
    if (sourceRunId != null) 'sourceRunId': sourceRunId,
    if (sourceEditIndex != null) 'sourceEditIndex': sourceEditIndex,
  };

  static AiApprovedEdit? fromJson(Object? raw) {
    final map = _mapOrNull(raw);
    if (map == null) return null;
    final original = map['original'];
    final replacement = map['replacement'];
    final start = _intOrNull(map['sourceStart']);
    final end = _intOrNull(map['sourceEnd']);
    if (original is! String ||
        replacement is! String ||
        start == null ||
        end == null) {
      return null;
    }
    return AiApprovedEdit(
      original: original,
      replacement: replacement,
      sourceStart: start,
      sourceEnd: end,
      paragraphIndex: _intOrNull(map['paragraphIndex']) ?? 0,
      sourceRunId: map['sourceRunId'] is String
          ? map['sourceRunId'] as String
          : null,
      sourceEditIndex: _intOrNull(map['sourceEditIndex']),
    );
  }
}

@immutable
class AiFeedbackProtection {
  const AiFeedbackProtection({
    required this.protectionId,
    required this.sourceFeedbackId,
    required this.sourceFeedbackRevision,
    required this.bookId,
    required this.chapterId,
    required this.canonicalVersion,
    required this.canonicalHash,
    required this.sourceStart,
    required this.sourceEnd,
    required this.sourceText,
    required this.paragraphIndex,
    required this.policy,
    required this.status,
    required this.createdAt,
    required this.updatedAt,
    this.approvedEdit,
    this.supersededByFeedbackId,
  });

  final String protectionId;
  final String sourceFeedbackId;
  final int sourceFeedbackRevision;
  final String bookId;
  final String chapterId;
  final int canonicalVersion;
  final String canonicalHash;
  final int sourceStart;
  final int sourceEnd;
  final String sourceText;
  final int paragraphIndex;
  final AiProtectionPolicy policy;
  final AiProtectionStatus status;
  final DateTime createdAt;
  final DateTime updatedAt;
  final AiApprovedEdit? approvedEdit;
  final String? supersededByFeedbackId;

  bool get isActive => status == AiProtectionStatus.active;
  bool get isKeepOriginal => policy == AiProtectionPolicy.keepOriginal;
  bool get isKeepApproved => policy == AiProtectionPolicy.keepApprovedEdit;

  bool intersects(int start, int end) => sourceStart < end && start < sourceEnd;

  AiFeedbackProtection copyWith({
    AiProtectionStatus? status,
    String? supersededByFeedbackId,
    DateTime? updatedAt,
    AiApprovedEdit? approvedEdit,
  }) => AiFeedbackProtection(
    protectionId: protectionId,
    sourceFeedbackId: sourceFeedbackId,
    sourceFeedbackRevision: sourceFeedbackRevision,
    bookId: bookId,
    chapterId: chapterId,
    canonicalVersion: canonicalVersion,
    canonicalHash: canonicalHash,
    sourceStart: sourceStart,
    sourceEnd: sourceEnd,
    sourceText: sourceText,
    paragraphIndex: paragraphIndex,
    policy: policy,
    status: status ?? this.status,
    createdAt: createdAt,
    updatedAt: updatedAt ?? this.updatedAt,
    approvedEdit: approvedEdit ?? this.approvedEdit,
    supersededByFeedbackId:
        supersededByFeedbackId ?? this.supersededByFeedbackId,
  );

  Map<String, dynamic> toJson() => {
    'protectionId': protectionId,
    'sourceFeedbackId': sourceFeedbackId,
    'sourceFeedbackRevision': sourceFeedbackRevision,
    'bookId': bookId,
    'chapterId': chapterId,
    'canonicalVersion': canonicalVersion,
    'canonicalHash': canonicalHash,
    'sourceStart': sourceStart,
    'sourceEnd': sourceEnd,
    'sourceText': sourceText,
    'paragraphIndex': paragraphIndex,
    'policy': policy.wire,
    'status': status.name,
    'createdAt': createdAt.millisecondsSinceEpoch,
    'updatedAt': updatedAt.millisecondsSinceEpoch,
    if (approvedEdit != null) 'approvedEdit': approvedEdit!.toJson(),
    if (supersededByFeedbackId != null)
      'supersededByFeedbackId': supersededByFeedbackId,
  };

  static AiFeedbackProtection? fromJson(Object? raw) {
    final map = _mapOrNull(raw);
    if (map == null) return null;
    final id = map['protectionId'];
    final sourceFeedbackId = map['sourceFeedbackId'];
    final start = _intOrNull(map['sourceStart']);
    final end = _intOrNull(map['sourceEnd']);
    if (id is! String ||
        sourceFeedbackId is! String ||
        start == null ||
        end == null) {
      return null;
    }
    return AiFeedbackProtection(
      protectionId: id,
      sourceFeedbackId: sourceFeedbackId,
      sourceFeedbackRevision: _intOrNull(map['sourceFeedbackRevision']) ?? 1,
      bookId: map['bookId'] is String ? map['bookId'] as String : '',
      chapterId: map['chapterId'] is String ? map['chapterId'] as String : '',
      canonicalVersion: _intOrNull(map['canonicalVersion']) ?? 1,
      canonicalHash: map['canonicalHash'] is String
          ? map['canonicalHash'] as String
          : '',
      sourceStart: start,
      sourceEnd: end,
      sourceText: map['sourceText'] is String
          ? map['sourceText'] as String
          : '',
      paragraphIndex: _intOrNull(map['paragraphIndex']) ?? 0,
      policy: AiProtectionPolicy.parse(map['policy']),
      status: AiProtectionStatus.parse(map['status']),
      createdAt: _date(map['createdAt']) ?? DateTime.now(),
      updatedAt: _date(map['updatedAt']) ?? DateTime.now(),
      approvedEdit: AiApprovedEdit.fromJson(map['approvedEdit']),
      supersededByFeedbackId: map['supersededByFeedbackId'] is String
          ? map['supersededByFeedbackId'] as String
          : null,
    );
  }
}

@immutable
class AiRestoreConflict {
  const AiRestoreConflict({
    required this.kind,
    required this.itemId,
    required this.localJson,
    required this.incomingJson,
    required this.detectedAt,
  });

  /// `case` or `protection`.
  final String kind;
  final String itemId;
  final String localJson;
  final String incomingJson;
  final DateTime detectedAt;

  String get signature => jsonEncode([kind, itemId, localJson, incomingJson]);

  Map<String, dynamic> toJson() => {
    'kind': kind,
    'itemId': itemId,
    'localJson': localJson,
    'incomingJson': incomingJson,
    'detectedAt': detectedAt.millisecondsSinceEpoch,
  };

  static AiRestoreConflict? fromJson(Object? raw) {
    final map = _mapOrNull(raw);
    if (map == null) return null;
    final kind = map['kind'];
    final itemId = map['itemId'];
    if (kind is! String || itemId is! String) return null;
    return AiRestoreConflict(
      kind: kind,
      itemId: itemId,
      localJson: map['localJson'] is String ? map['localJson'] as String : '',
      incomingJson: map['incomingJson'] is String
          ? map['incomingJson'] as String
          : '',
      detectedAt: _date(map['detectedAt']) ?? DateTime.now(),
    );
  }
}

@immutable
class AiFeedbackAggregate {
  const AiFeedbackAggregate({
    required this.bookId,
    required this.chapterId,
    required this.canonicalVersion,
    required this.canonicalHash,
    required this.aggregateRevision,
    required this.cases,
    required this.protections,
    required this.updatedAt,
    this.conflicts = const [],
  });

  final String bookId;
  final String chapterId;
  final int canonicalVersion;
  final String canonicalHash;
  final int aggregateRevision;
  final List<AiFeedbackCase> cases;
  final List<AiFeedbackProtection> protections;
  final DateTime updatedAt;

  /// Parallel branches discovered while restoring a backup. They are kept
  /// intact instead of letting a clock decide which device wins.
  final List<AiRestoreConflict> conflicts;

  List<AiFeedbackProtection> get activeProtections =>
      protections.where((p) => p.isActive).toList(growable: false);

  List<AiFeedbackCase> get activeCases =>
      cases.where((c) => c.isActive).toList(growable: false);

  String get key =>
      jsonEncode([bookId, chapterId, canonicalVersion, canonicalHash]);

  Map<String, dynamic> toJson() => {
    'bookId': bookId,
    'chapterId': chapterId,
    'canonicalVersion': canonicalVersion,
    'canonicalHash': canonicalHash,
    'aggregateRevision': aggregateRevision,
    'cases': cases.map((e) => e.toJson()).toList(),
    'protections': protections.map((e) => e.toJson()).toList(),
    'conflicts': conflicts.map((e) => e.toJson()).toList(),
    'updatedAt': updatedAt.millisecondsSinceEpoch,
  };

  static AiFeedbackAggregate? fromJson(Object? raw) {
    final map = _mapOrNull(raw);
    if (map == null) return null;
    final bookId = map['bookId'];
    final chapterId = map['chapterId'];
    if (bookId is! String || chapterId is! String) return null;
    return AiFeedbackAggregate(
      bookId: bookId,
      chapterId: chapterId,
      canonicalVersion: _intOrNull(map['canonicalVersion']) ?? 1,
      canonicalHash: map['canonicalHash'] is String
          ? map['canonicalHash'] as String
          : '',
      aggregateRevision: _intOrNull(map['aggregateRevision']) ?? 0,
      cases: [
        for (final entry in (map['cases'] as List? ?? const []))
          ?AiFeedbackCase.fromJson(entry),
      ],
      protections: [
        for (final entry in (map['protections'] as List? ?? const []))
          ?AiFeedbackProtection.fromJson(entry),
      ],
      conflicts: [
        for (final entry in (map['conflicts'] as List? ?? const []))
          ?AiRestoreConflict.fromJson(entry),
      ],
      updatedAt: _date(map['updatedAt']) ?? DateTime.now(),
    );
  }
}

enum AiChapterCheckState {
  unchecked,
  running,
  checked,
  failed;

  static AiChapterCheckState parse(Object? value) => switch (value) {
    'running' => AiChapterCheckState.running,
    'checked' => AiChapterCheckState.checked,
    'failed' => AiChapterCheckState.failed,
    _ => AiChapterCheckState.unchecked,
  };
}

/// Lightweight per-chapter status index for the reader directory.
///
/// The formal cache is keyed by content hash and cannot be queried by chapter
/// id, so this record remembers the last known state for each chapter. The
/// chapter version is a cheap stale check; opening the chapter still verifies
/// the real canonical hash before using a cached result.
@immutable
class AiChapterCheckStatus {
  const AiChapterCheckStatus({
    required this.bookId,
    required this.chapterId,
    required this.chapterVersion,
    required this.state,
    required this.updatedAt,
    this.canonicalHash,
    this.errorCode,
  });

  final String bookId;
  final String chapterId;
  final String chapterVersion;
  final AiChapterCheckState state;
  final DateTime updatedAt;
  final String? canonicalHash;
  final String? errorCode;

  AiChapterCheckStatus copyWith({
    String? chapterVersion,
    AiChapterCheckState? state,
    DateTime? updatedAt,
    Object? canonicalHash = _unset,
    Object? errorCode = _unset,
  }) => AiChapterCheckStatus(
    bookId: bookId,
    chapterId: chapterId,
    chapterVersion: chapterVersion ?? this.chapterVersion,
    state: state ?? this.state,
    updatedAt: updatedAt ?? this.updatedAt,
    canonicalHash: identical(canonicalHash, _unset)
        ? this.canonicalHash
        : canonicalHash as String?,
    errorCode: identical(errorCode, _unset)
        ? this.errorCode
        : errorCode as String?,
  );

  Map<String, dynamic> toJson() => {
    'bookId': bookId,
    'chapterId': chapterId,
    'chapterVersion': chapterVersion,
    'state': state.name,
    'updatedAt': updatedAt.millisecondsSinceEpoch,
    if (canonicalHash != null) 'canonicalHash': canonicalHash,
    if (errorCode != null) 'errorCode': errorCode,
  };

  static AiChapterCheckStatus? fromJson(Object? raw) {
    final map = _mapOrNull(raw);
    if (map == null) return null;
    final bookId = map['bookId'];
    final chapterId = map['chapterId'];
    if (bookId is! String || chapterId is! String) return null;
    return AiChapterCheckStatus(
      bookId: bookId,
      chapterId: chapterId,
      chapterVersion: map['chapterVersion'] is String
          ? map['chapterVersion'] as String
          : '',
      state: AiChapterCheckState.parse(map['state']),
      updatedAt: _date(map['updatedAt']) ?? DateTime.now(),
      canonicalHash: map['canonicalHash'] is String
          ? map['canonicalHash'] as String
          : null,
      errorCode: map['errorCode'] is String ? map['errorCode'] as String : null,
    );
  }
}
