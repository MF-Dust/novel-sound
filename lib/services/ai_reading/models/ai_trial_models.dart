part of '../ai_models.dart';

@immutable
class AiPromptRecord {
  const AiPromptRecord({
    required this.promptId,
    required this.revision,
    required this.source,
    required this.text,
    required this.hash,
    required this.createdAt,
    this.bookId,
    this.parentId,
    this.active = true,
  });

  final String promptId;
  final String? bookId;
  final int revision;
  final String source;
  final String text;
  final String hash;
  final String? parentId;
  final DateTime createdAt;
  final bool active;

  AiPromptRecord copyWith({int? revision, bool? active, String? parentId}) =>
      AiPromptRecord(
        promptId: promptId,
        revision: revision ?? this.revision,
        source: source,
        text: text,
        hash: hash,
        createdAt: createdAt,
        bookId: bookId,
        parentId: parentId ?? this.parentId,
        active: active ?? this.active,
      );

  Map<String, dynamic> toJson() => {
    'promptId': promptId,
    if (bookId != null) 'bookId': bookId,
    'revision': revision,
    'source': source,
    'text': text,
    'hash': hash,
    if (parentId != null) 'parentId': parentId,
    'createdAt': createdAt.millisecondsSinceEpoch,
    'active': active,
  };

  static AiPromptRecord? fromJson(Object? raw) {
    final map = _mapOrNull(raw);
    if (map == null) return null;
    final id = map['promptId'];
    final text = map['text'];
    if (id is! String || text is! String) return null;
    return AiPromptRecord(
      promptId: id,
      bookId: map['bookId'] is String ? map['bookId'] as String : null,
      revision: _intOrNull(map['revision']) ?? 1,
      source: map['source'] is String ? map['source'] as String : 'manual',
      text: text,
      hash: map['hash'] is String ? map['hash'] as String : '',
      parentId: map['parentId'] is String ? map['parentId'] as String : null,
      createdAt: _date(map['createdAt']) ?? DateTime.now(),
      active: map['active'] != false,
    );
  }
}

@immutable
class AiPromptCandidate {
  const AiPromptCandidate({
    required this.candidateId,
    required this.bookId,
    required this.basePromptId,
    required this.body,
    required this.draftState,
    required this.feedbackCaseRevisions,
    required this.createdAt,
    this.adoptedAt,
  });

  final String candidateId;
  final String bookId;
  final String basePromptId;
  final String body;
  final String draftState;
  final Map<String, int> feedbackCaseRevisions;
  final DateTime createdAt;
  final DateTime? adoptedAt;

  Map<String, dynamic> toJson() => {
    'candidateId': candidateId,
    'bookId': bookId,
    'basePromptId': basePromptId,
    'body': body,
    'draftState': draftState,
    'feedbackCaseRevisions': feedbackCaseRevisions,
    'createdAt': createdAt.millisecondsSinceEpoch,
    if (adoptedAt != null) 'adoptedAt': adoptedAt!.millisecondsSinceEpoch,
  };

  static AiPromptCandidate? fromJson(Object? raw) {
    final map = _mapOrNull(raw);
    if (map == null) return null;
    final id = map['candidateId'];
    final bookId = map['bookId'];
    final body = map['body'];
    if (id is! String || bookId is! String || body is! String) return null;
    final revisions = <String, int>{};
    final rawRevisions = _mapOrNull(map['feedbackCaseRevisions']);
    rawRevisions?.forEach((key, value) {
      final v = _intOrNull(value);
      if (v != null) revisions[key] = v;
    });
    return AiPromptCandidate(
      candidateId: id,
      bookId: bookId,
      basePromptId: map['basePromptId'] is String
          ? map['basePromptId'] as String
          : '',
      body: body,
      draftState: map['draftState'] is String
          ? map['draftState'] as String
          : 'draft',
      feedbackCaseRevisions: revisions,
      createdAt: _date(map['createdAt']) ?? DateTime.now(),
      adoptedAt: _date(map['adoptedAt']),
    );
  }
}

@immutable
class AiTrialRecord {
  const AiTrialRecord({
    required this.trialId,
    required this.bookId,
    required this.candidateHash,
    required this.configSnapshotHash,
    required this.feedbackSnapshotHash,
    required this.feedbackCaseRevisions,
    required this.chapterHashes,
    required this.startedAt,
    required this.state,
  });

  final String trialId;
  final String bookId;
  final String candidateHash;
  final String configSnapshotHash;
  final String feedbackSnapshotHash;
  final Map<String, int> feedbackCaseRevisions;
  final List<String> chapterHashes;
  final DateTime startedAt;
  final String state;

  Map<String, dynamic> toJson() => {
    'trialId': trialId,
    'bookId': bookId,
    'candidateHash': candidateHash,
    'configSnapshotHash': configSnapshotHash,
    'feedbackSnapshotHash': feedbackSnapshotHash,
    'feedbackCaseRevisions': feedbackCaseRevisions,
    'chapterHashes': chapterHashes,
    'startedAt': startedAt.millisecondsSinceEpoch,
    'state': state,
  };

  static AiTrialRecord? fromJson(Object? raw) {
    final map = _mapOrNull(raw);
    if (map == null) return null;
    final id = map['trialId'];
    final bookId = map['bookId'];
    if (id is! String || bookId is! String) return null;
    final revisions = <String, int>{};
    final rawRevisions = _mapOrNull(map['feedbackCaseRevisions']);
    rawRevisions?.forEach((key, value) {
      final v = _intOrNull(value);
      if (v != null) revisions[key] = v;
    });
    return AiTrialRecord(
      trialId: id,
      bookId: bookId,
      candidateHash: map['candidateHash'] is String
          ? map['candidateHash'] as String
          : '',
      configSnapshotHash: map['configSnapshotHash'] is String
          ? map['configSnapshotHash'] as String
          : '',
      feedbackSnapshotHash: map['feedbackSnapshotHash'] is String
          ? map['feedbackSnapshotHash'] as String
          : '',
      feedbackCaseRevisions: revisions,
      chapterHashes: _stringList(map['chapterHashes']),
      startedAt: _date(map['startedAt']) ?? DateTime.now(),
      state: map['state'] is String ? map['state'] as String : 'running',
    );
  }
}

@immutable
class AiTrialFeedbackVerdict {
  const AiTrialFeedbackVerdict({
    required this.feedbackId,
    required this.revision,
    required this.verdict,
    required this.reasonCodes,
    this.manualDecision,
  });

  final String feedbackId;
  final int revision;
  final AiTrialVerdict verdict;
  final List<String> reasonCodes;
  final String? manualDecision;

  Map<String, dynamic> toJson() => {
    'feedbackId': feedbackId,
    'revision': revision,
    'verdict': verdict.name,
    'reasonCodes': reasonCodes,
    if (manualDecision != null) 'manualDecision': manualDecision,
  };

  static AiTrialFeedbackVerdict? fromJson(Object? raw) {
    final map = _mapOrNull(raw);
    if (map == null) return null;
    final id = map['feedbackId'];
    if (id is! String) return null;
    return AiTrialFeedbackVerdict(
      feedbackId: id,
      revision: _intOrNull(map['revision']) ?? 1,
      verdict: AiTrialVerdict.parse(map['verdict']),
      reasonCodes: _stringList(map['reasonCodes']),
      manualDecision: map['manualDecision'] is String
          ? map['manualDecision'] as String
          : null,
    );
  }
}

@immutable
class AiTrialResultRecord {
  const AiTrialResultRecord({
    required this.trialId,
    required this.chapterId,
    required this.canonicalHash,
    required this.runId,
    required this.rawValidatedEdits,
    required this.validationStatus,
    required this.perFeedback,
    required this.createdAt,
  });

  final String trialId;
  final String chapterId;
  final String canonicalHash;
  final String runId;
  final List<AiRawEdit>? rawValidatedEdits;
  final String validationStatus;
  final List<AiTrialFeedbackVerdict> perFeedback;
  final DateTime createdAt;

  Map<String, dynamic> toJson() => {
    'trialId': trialId,
    'chapterId': chapterId,
    'canonicalHash': canonicalHash,
    'runId': runId,
    if (rawValidatedEdits != null)
      'rawValidatedEdits': rawValidatedEdits!.map((e) => e.toJson()).toList(),
    'validationStatus': validationStatus,
    'perFeedback': perFeedback.map((e) => e.toJson()).toList(),
    'createdAt': createdAt.millisecondsSinceEpoch,
  };

  static AiTrialResultRecord? fromJson(Object? raw) {
    final map = _mapOrNull(raw);
    if (map == null) return null;
    final trialId = map['trialId'];
    if (trialId is! String) return null;
    final rawEdits = map['rawValidatedEdits'];
    return AiTrialResultRecord(
      trialId: trialId,
      chapterId: map['chapterId'] is String ? map['chapterId'] as String : '',
      canonicalHash: map['canonicalHash'] is String
          ? map['canonicalHash'] as String
          : '',
      runId: map['runId'] is String ? map['runId'] as String : '',
      rawValidatedEdits: rawEdits is List
          ? [for (final entry in rawEdits) ?_rawEditFromJson(entry)]
          : null,
      validationStatus: map['validationStatus'] is String
          ? map['validationStatus'] as String
          : 'unknown',
      perFeedback: [
        for (final entry in (map['perFeedback'] as List? ?? const []))
          ?AiTrialFeedbackVerdict.fromJson(entry),
      ],
      createdAt: _date(map['createdAt']) ?? DateTime.now(),
    );
  }
}

@immutable
class AiPendingBinding {
  const AiPendingBinding({
    required this.id,
    required this.sourceBookId,
    required this.sourceChapterId,
    required this.title,
    required this.canonicalHash,
    required this.canonicalVersion,
    required this.aggregate,
    required this.createdAt,
  });

  final String id;
  final String sourceBookId;
  final String sourceChapterId;
  final String title;
  final String canonicalHash;
  final int canonicalVersion;
  final AiFeedbackAggregate aggregate;
  final DateTime createdAt;

  Map<String, dynamic> toJson() => {
    'id': id,
    'sourceBookId': sourceBookId,
    'sourceChapterId': sourceChapterId,
    'title': title,
    'canonicalHash': canonicalHash,
    'canonicalVersion': canonicalVersion,
    'aggregate': aggregate.toJson(),
    'createdAt': createdAt.millisecondsSinceEpoch,
  };

  static AiPendingBinding? fromJson(Object? raw) {
    final map = _mapOrNull(raw);
    if (map == null) return null;
    final id = map['id'];
    final aggregate = AiFeedbackAggregate.fromJson(map['aggregate']);
    if (id is! String || aggregate == null) return null;
    return AiPendingBinding(
      id: id,
      sourceBookId: map['sourceBookId'] is String
          ? map['sourceBookId'] as String
          : '',
      sourceChapterId: map['sourceChapterId'] is String
          ? map['sourceChapterId'] as String
          : '',
      title: map['title'] is String ? map['title'] as String : '',
      canonicalHash: map['canonicalHash'] is String
          ? map['canonicalHash'] as String
          : '',
      canonicalVersion: _intOrNull(map['canonicalVersion']) ?? 1,
      aggregate: aggregate,
      createdAt: _date(map['createdAt']) ?? DateTime.now(),
    );
  }
}
