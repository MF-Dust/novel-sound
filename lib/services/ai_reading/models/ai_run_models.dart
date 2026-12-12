part of '../ai_models.dart';

/// Stable fingerprint for the formal edit payload. It detects cache damage;
/// it is not a security signature.
String aiIntegrityHash(String value) {
  var hash = 2166136261;
  for (final code in value.codeUnits) {
    hash ^= code;
    hash = (hash * 16777619) & 0x7fffffff;
  }
  return hash.toRadixString(16);
}

@immutable
class AiFormalCacheEntry {
  const AiFormalCacheEntry({
    required this.bookId,
    required this.canonicalHash,
    required this.canonicalVersion,
    required this.activeRunId,
    required this.edits,
    required this.status,
    required this.generation,
    required this.updatedAt,
    required this.sourceUtf16Length,
    required this.paragraphBoundaryFingerprint,
    required this.integrityHash,
    this.model,
    this.promptHash,
    this.errorCodes = const [],
    this.cacheEpoch = 0,
    this.bookEpoch = 0,
    this.hashEpoch = 0,
  });

  final String bookId;
  final String canonicalHash;
  final int canonicalVersion;
  final String activeRunId;
  final List<AiRawEdit> edits;
  final String status; // success | success_empty
  final int generation;
  final DateTime updatedAt;
  final int sourceUtf16Length;
  final String paragraphBoundaryFingerprint;
  final String integrityHash;
  final String? model;
  final String? promptHash;
  final List<String> errorCodes;
  final int cacheEpoch;
  final int bookEpoch;
  final int hashEpoch;

  String get key => jsonEncode([bookId, canonicalHash]);

  bool get isEmpty => edits.isEmpty;

  Map<String, dynamic> toJson() => {
    'bookId': bookId,
    'canonicalHash': canonicalHash,
    'canonicalVersion': canonicalVersion,
    'activeRunId': activeRunId,
    'edits': edits.map((e) => e.toJson()).toList(),
    'status': status,
    'generation': generation,
    'updatedAt': updatedAt.millisecondsSinceEpoch,
    'sourceUtf16Length': sourceUtf16Length,
    'paragraphBoundaryFingerprint': paragraphBoundaryFingerprint,
    'integrityHash': integrityHash,
    if (model != null) 'model': model,
    if (promptHash != null) 'promptHash': promptHash,
    if (errorCodes.isNotEmpty) 'errorCodes': errorCodes,
    if (cacheEpoch != 0) 'cacheEpoch': cacheEpoch,
    if (bookEpoch != 0) 'bookEpoch': bookEpoch,
    if (hashEpoch != 0) 'hashEpoch': hashEpoch,
  };

  static AiFormalCacheEntry? fromJson(Object? raw) {
    final map = _mapOrNull(raw);
    if (map == null) return null;
    final bookId = map['bookId'];
    final hash = map['canonicalHash'];
    if (bookId is! String || hash is! String) return null;
    return AiFormalCacheEntry(
      bookId: bookId,
      canonicalHash: hash,
      canonicalVersion: _intOrNull(map['canonicalVersion']) ?? 1,
      activeRunId: map['activeRunId'] is String
          ? map['activeRunId'] as String
          : '',
      edits: [
        for (final entry in (map['edits'] as List? ?? const []))
          ?_rawEditFromJson(entry),
      ],
      status: map['status'] is String ? map['status'] as String : 'success',
      generation: _intOrNull(map['generation']) ?? 0,
      updatedAt: _date(map['updatedAt']) ?? DateTime.now(),
      sourceUtf16Length: _intOrNull(map['sourceUtf16Length']) ?? 0,
      paragraphBoundaryFingerprint:
          map['paragraphBoundaryFingerprint'] is String
          ? map['paragraphBoundaryFingerprint'] as String
          : '',
      integrityHash: map['integrityHash'] is String
          ? map['integrityHash'] as String
          : '',
      model: map['model'] is String ? map['model'] as String : null,
      promptHash: map['promptHash'] is String
          ? map['promptHash'] as String
          : null,
      errorCodes: _stringList(map['errorCodes']),
      cacheEpoch: _intOrNull(map['cacheEpoch']) ?? 0,
      bookEpoch: _intOrNull(map['bookEpoch']) ?? 0,
      hashEpoch: _intOrNull(map['hashEpoch']) ?? 0,
    );
  }
}

AiRawEdit? _rawEditFromJson(Object? raw) {
  final map = _mapOrNull(raw);
  if (map == null) return null;
  final original = map['original'];
  final replacement = map['replacement'];
  if (original is! String || replacement is! String) return null;
  return AiRawEdit(
    original: original,
    replacement: replacement,
    category: map['category'] is String ? map['category'] as String : '其他',
    reason: map['reason'] is String ? map['reason'] as String : '',
  );
}

@immutable
class AiRunRecord {
  const AiRunRecord({
    required this.runId,
    required this.kind,
    required this.bookId,
    required this.chapterId,
    required this.canonicalHash,
    required this.configSnapshotHash,
    required this.state,
    required this.attemptCount,
    required this.formalEligible,
    required this.startedAt,
    this.finishedAt,
    this.errorCodes = const [],
    this.detail,
  });

  final String runId;
  final AiRunKind kind;
  final String bookId;
  final String chapterId;
  final String canonicalHash;
  final String configSnapshotHash;
  final AiRunState state;
  final int attemptCount;
  final bool formalEligible;
  final DateTime startedAt;
  final DateTime? finishedAt;
  final List<String> errorCodes;
  final String? detail;

  AiRunRecord copyWith({
    AiRunState? state,
    int? attemptCount,
    DateTime? finishedAt,
    List<String>? errorCodes,
    String? detail,
  }) => AiRunRecord(
    runId: runId,
    kind: kind,
    bookId: bookId,
    chapterId: chapterId,
    canonicalHash: canonicalHash,
    configSnapshotHash: configSnapshotHash,
    state: state ?? this.state,
    attemptCount: attemptCount ?? this.attemptCount,
    formalEligible: formalEligible,
    startedAt: startedAt,
    finishedAt: finishedAt ?? this.finishedAt,
    errorCodes: errorCodes ?? this.errorCodes,
    detail: detail ?? this.detail,
  );

  Map<String, dynamic> toJson() => {
    'runId': runId,
    'kind': kind.wire,
    'bookId': bookId,
    'chapterId': chapterId,
    'canonicalHash': canonicalHash,
    'configSnapshotHash': configSnapshotHash,
    'state': state.name,
    'attemptCount': attemptCount,
    'formalEligible': formalEligible,
    'startedAt': startedAt.millisecondsSinceEpoch,
    if (finishedAt != null) 'finishedAt': finishedAt!.millisecondsSinceEpoch,
    if (errorCodes.isNotEmpty) 'errorCodes': errorCodes,
    if (detail != null) 'detail': detail,
  };

  static AiRunRecord? fromJson(Object? raw) {
    final map = _mapOrNull(raw);
    if (map == null) return null;
    final runId = map['runId'];
    final bookId = map['bookId'];
    if (runId is! String || bookId is! String) return null;
    return AiRunRecord(
      runId: runId,
      kind: AiRunKind.parse(map['kind']),
      bookId: bookId,
      chapterId: map['chapterId'] is String ? map['chapterId'] as String : '',
      canonicalHash: map['canonicalHash'] is String
          ? map['canonicalHash'] as String
          : '',
      configSnapshotHash: map['configSnapshotHash'] is String
          ? map['configSnapshotHash'] as String
          : '',
      state: AiRunState.parse(map['state']),
      attemptCount: _intOrNull(map['attemptCount']) ?? 0,
      formalEligible: map['formalEligible'] != false,
      startedAt: _date(map['startedAt']) ?? DateTime.now(),
      finishedAt: _date(map['finishedAt']),
      errorCodes: _stringList(map['errorCodes']),
      detail: map['detail'] is String ? map['detail'] as String : null,
    );
  }
}

@immutable
class AiUsage {
  const AiUsage({
    this.promptTokens,
    this.completionTokens,
    this.totalTokens,
    this.cachedTokens,
    this.reasoningTokens,
    this.status = AiUsageStatus.unknown,
  });

  final int? promptTokens;
  final int? completionTokens;
  final int? totalTokens;
  final int? cachedTokens;
  final int? reasoningTokens;
  final AiUsageStatus status;

  bool get hasAnyKnown =>
      promptTokens != null ||
      completionTokens != null ||
      totalTokens != null ||
      cachedTokens != null ||
      reasoningTokens != null;

  int get knownTokenSum {
    final total = totalTokens;
    if (total != null) return total;
    return (promptTokens ?? 0) + (completionTokens ?? 0);
  }

  Map<String, dynamic> toJson() => {
    if (promptTokens != null) 'promptTokens': promptTokens,
    if (completionTokens != null) 'completionTokens': completionTokens,
    if (totalTokens != null) 'totalTokens': totalTokens,
    if (cachedTokens != null) 'cachedTokens': cachedTokens,
    if (reasoningTokens != null) 'reasoningTokens': reasoningTokens,
    'status': status.name,
  };

  static AiUsage fromJson(Object? raw) {
    final map = _mapOrNull(raw) ?? const {};
    return AiUsage(
      promptTokens: _intOrNull(map['promptTokens']),
      completionTokens: _intOrNull(map['completionTokens']),
      totalTokens: _intOrNull(map['totalTokens']),
      cachedTokens: _intOrNull(map['cachedTokens']),
      reasoningTokens: _intOrNull(map['reasoningTokens']),
      status: AiUsageStatus.parse(map['status']),
    );
  }
}

@immutable
class AiRateSnapshot {
  const AiRateSnapshot({
    required this.currency,
    required this.inputPerMillionMicros,
    required this.outputPerMillionMicros,
    required this.cachePerMillionMicros,
    required this.reasoningPerMillionMicros,
    required this.effectiveAt,
    this.source = 'user',
  });

  final String currency;
  final int inputPerMillionMicros;
  final int outputPerMillionMicros;
  final int cachePerMillionMicros;
  final int reasoningPerMillionMicros;
  final DateTime effectiveAt;
  final String source;

  Map<String, dynamic> toJson() => {
    'currency': currency,
    'inputPerMillionMicros': inputPerMillionMicros,
    'outputPerMillionMicros': outputPerMillionMicros,
    'cachePerMillionMicros': cachePerMillionMicros,
    'reasoningPerMillionMicros': reasoningPerMillionMicros,
    'effectiveAt': effectiveAt.millisecondsSinceEpoch,
    'source': source,
  };

  static AiRateSnapshot? fromJson(Object? raw) {
    final map = _mapOrNull(raw);
    if (map == null) return null;
    final currency = map['currency'];
    if (currency is! String) return null;
    return AiRateSnapshot(
      currency: currency,
      inputPerMillionMicros: _intOrNull(map['inputPerMillionMicros']) ?? 0,
      outputPerMillionMicros: _intOrNull(map['outputPerMillionMicros']) ?? 0,
      cachePerMillionMicros: _intOrNull(map['cachePerMillionMicros']) ?? 0,
      reasoningPerMillionMicros:
          _intOrNull(map['reasoningPerMillionMicros']) ?? 0,
      effectiveAt: _date(map['effectiveAt']) ?? DateTime.now(),
      source: map['source'] is String ? map['source'] as String : 'user',
    );
  }
}

@immutable
class AiRateProfile {
  const AiRateProfile({
    required this.id,
    required this.label,
    required this.currency,
    required this.inputPerMillionMicros,
    required this.outputPerMillionMicros,
    required this.cachePerMillionMicros,
    required this.reasoningPerMillionMicros,
    required this.updatedAt,
    this.providerId,
    this.modelId,
  });

  final String id;
  final String label;
  final String currency;
  final int inputPerMillionMicros;
  final int outputPerMillionMicros;
  final int cachePerMillionMicros;
  final int reasoningPerMillionMicros;
  final DateTime updatedAt;
  final String? providerId;
  final String? modelId;

  bool matches(String provider, String model) {
    if (providerId != null && providerId != provider) return false;
    if (modelId != null && modelId != model) return false;
    return true;
  }

  AiRateSnapshot snapshot() => AiRateSnapshot(
    currency: currency,
    inputPerMillionMicros: inputPerMillionMicros,
    outputPerMillionMicros: outputPerMillionMicros,
    cachePerMillionMicros: cachePerMillionMicros,
    reasoningPerMillionMicros: reasoningPerMillionMicros,
    effectiveAt: updatedAt,
    source: 'user',
  );

  Map<String, dynamic> toJson() => {
    'id': id,
    'label': label,
    'currency': currency,
    'inputPerMillionMicros': inputPerMillionMicros,
    'outputPerMillionMicros': outputPerMillionMicros,
    'cachePerMillionMicros': cachePerMillionMicros,
    'reasoningPerMillionMicros': reasoningPerMillionMicros,
    'updatedAt': updatedAt.millisecondsSinceEpoch,
    if (providerId != null) 'providerId': providerId,
    if (modelId != null) 'modelId': modelId,
  };

  static AiRateProfile? fromJson(Object? raw) {
    final map = _mapOrNull(raw);
    if (map == null) return null;
    final id = map['id'];
    final label = map['label'];
    if (id is! String || label is! String) return null;
    return AiRateProfile(
      id: id,
      label: label,
      currency: map['currency'] is String ? map['currency'] as String : 'CNY',
      inputPerMillionMicros: _intOrNull(map['inputPerMillionMicros']) ?? 0,
      outputPerMillionMicros: _intOrNull(map['outputPerMillionMicros']) ?? 0,
      cachePerMillionMicros: _intOrNull(map['cachePerMillionMicros']) ?? 0,
      reasoningPerMillionMicros:
          _intOrNull(map['reasoningPerMillionMicros']) ?? 0,
      updatedAt: _date(map['updatedAt']) ?? DateTime.now(),
      providerId: map['providerId'] is String
          ? map['providerId'] as String
          : null,
      modelId: map['modelId'] is String ? map['modelId'] as String : null,
    );
  }
}

/// Converts token usage to integer micro-units of the billing currency.
/// Returns null when the provider did not report the token counts needed for a
/// deterministic estimate. Cache and reasoning tokens are priced separately
/// and are never charged twice.
int? aiEstimateCostMicros(AiUsage usage, AiRateSnapshot? rate) {
  if (rate == null) return null;
  final prompt = usage.promptTokens;
  final completion = usage.completionTokens;
  if (prompt == null || completion == null) return null;
  final cached = (usage.cachedTokens ?? 0).clamp(0, prompt);
  final reasoning = (usage.reasoningTokens ?? 0).clamp(0, completion);
  final inputTokens = prompt - cached;
  final outputTokens = completion - reasoning;
  final reasoningRate = rate.reasoningPerMillionMicros > 0
      ? rate.reasoningPerMillionMicros
      : rate.outputPerMillionMicros;
  final total =
      inputTokens * rate.inputPerMillionMicros +
      cached * rate.cachePerMillionMicros +
      outputTokens * rate.outputPerMillionMicros +
      reasoning * reasoningRate;
  return (total + 500000) ~/ 1000000;
}

@immutable
class AiRequestRecord {
  const AiRequestRecord({
    required this.requestId,
    required this.runId,
    required this.attemptNo,
    required this.providerId,
    required this.endpoint,
    required this.model,
    required this.mode,
    required this.usage,
    required this.startedAt,
    required this.latencyMs,
    this.rateSnapshot,
    this.costMicros,
    this.currency,
    this.errorCode,
    this.reason,
  });

  final String requestId;
  final String runId;
  final int attemptNo;
  final String providerId;
  final String endpoint;
  final String model;
  final AiOutputMode mode;
  final AiUsage usage;
  final DateTime startedAt;
  final int latencyMs;
  final AiRateSnapshot? rateSnapshot;
  final int? costMicros;
  final String? currency;
  final String? errorCode;
  final String? reason;

  Map<String, dynamic> toJson() => {
    'requestId': requestId,
    'runId': runId,
    'attemptNo': attemptNo,
    'providerId': providerId,
    'endpoint': endpoint,
    'model': model,
    'mode': mode.wire,
    'usage': usage.toJson(),
    'startedAt': startedAt.millisecondsSinceEpoch,
    'latencyMs': latencyMs,
    if (rateSnapshot != null) 'rateSnapshot': rateSnapshot!.toJson(),
    if (costMicros != null) 'costMicros': costMicros,
    if (currency != null) 'currency': currency,
    if (errorCode != null) 'errorCode': errorCode,
    if (reason != null) 'reason': reason,
  };

  static AiRequestRecord? fromJson(Object? raw) {
    final map = _mapOrNull(raw);
    if (map == null) return null;
    final id = map['requestId'];
    final runId = map['runId'];
    if (id is! String || runId is! String) return null;
    return AiRequestRecord(
      requestId: id,
      runId: runId,
      attemptNo: _intOrNull(map['attemptNo']) ?? 1,
      providerId: map['providerId'] is String
          ? map['providerId'] as String
          : '',
      endpoint: map['endpoint'] is String ? map['endpoint'] as String : '',
      model: map['model'] is String ? map['model'] as String : '',
      mode: AiOutputMode.parse(map['mode']),
      usage: AiUsage.fromJson(map['usage']),
      startedAt: _date(map['startedAt']) ?? DateTime.now(),
      latencyMs: _intOrNull(map['latencyMs']) ?? 0,
      rateSnapshot: AiRateSnapshot.fromJson(map['rateSnapshot']),
      costMicros: _intOrNull(map['costMicros']),
      currency: map['currency'] is String ? map['currency'] as String : null,
      errorCode: map['errorCode'] is String ? map['errorCode'] as String : null,
      reason: map['reason'] is String ? map['reason'] as String : null,
    );
  }
}

@immutable
class AiBudgetProjection {
  const AiBudgetProjection({
    required this.bucketDay,
    required this.bookId,
    required this.requestCount,
    required this.taskCount,
    required this.tokenSum,
    required this.unknownUsageCount,
    required this.costMicros,
    required this.currency,
    required this.updatedAt,
    this.costsByCurrency = const {},
    this.reservedRequestCount = 0,
    this.reservedTaskCount = 0,
    this.reservedRequestIds = const [],
    this.reservedTaskIds = const [],
    this.reservedRunIds = const {},
  });

  final String bucketDay;
  final String? bookId;

  /// Settled request/task counts. Reserved (in-flight) slots are tracked
  /// separately so restoring an older usage snapshot can never turn a real
  /// imported count back into "releasable" headroom.
  final int requestCount;
  final int taskCount;
  final int reservedRequestCount;
  final int reservedTaskCount;

  /// Request IDs behind the reserved counters. A record with a non-zero
  /// count and no ID is not a valid reservation in the current format.
  final List<String> reservedRequestIds;
  final List<String> reservedTaskIds;

  /// requestId -> the Run that was already persisted before the reservation.
  final Map<String, String> reservedRunIds;
  final int tokenSum;
  final int unknownUsageCount;
  final int costMicros;
  final String currency;
  final DateTime updatedAt;

  /// Costs are never summed across currencies. [costMicros]/[currency] mirror
  /// the display currency; the map keeps every provider currency separately.
  final Map<String, int> costsByCurrency;

  String get key => jsonEncode([bucketDay, bookId]);

  int get totalRequestCount => requestCount + reservedRequestCount;
  int get totalTaskCount => taskCount + reservedTaskCount;

  int costFor(String currency) =>
      costsByCurrency[currency] ??
      (costsByCurrency.isEmpty && this.currency == currency ? costMicros : 0);

  AiBudgetProjection copyWith({
    int? requestCount,
    int? taskCount,
    int? reservedRequestCount,
    int? reservedTaskCount,
    List<String>? reservedRequestIds,
    List<String>? reservedTaskIds,
    Map<String, String>? reservedRunIds,
    int? tokenSum,
    int? unknownUsageCount,
    int? costMicros,
    String? currency,
    DateTime? updatedAt,
    Map<String, int>? costsByCurrency,
  }) => AiBudgetProjection(
    bucketDay: bucketDay,
    bookId: bookId,
    requestCount: requestCount ?? this.requestCount,
    taskCount: taskCount ?? this.taskCount,
    reservedRequestCount: reservedRequestCount ?? this.reservedRequestCount,
    reservedTaskCount: reservedTaskCount ?? this.reservedTaskCount,
    reservedRequestIds: reservedRequestIds ?? this.reservedRequestIds,
    reservedTaskIds: reservedTaskIds ?? this.reservedTaskIds,
    reservedRunIds: reservedRunIds ?? this.reservedRunIds,
    tokenSum: tokenSum ?? this.tokenSum,
    unknownUsageCount: unknownUsageCount ?? this.unknownUsageCount,
    costMicros: costMicros ?? this.costMicros,
    currency: currency ?? this.currency,
    updatedAt: updatedAt ?? this.updatedAt,
    costsByCurrency: costsByCurrency ?? this.costsByCurrency,
  );

  Map<String, dynamic> toJson() => {
    'bucketDay': bucketDay,
    'bookId': bookId,
    'requestCount': requestCount,
    'taskCount': taskCount,
    'reservedRequestCount': reservedRequestCount,
    'reservedTaskCount': reservedTaskCount,
    if (reservedRequestIds.isNotEmpty) 'reservedRequestIds': reservedRequestIds,
    if (reservedTaskIds.isNotEmpty) 'reservedTaskIds': reservedTaskIds,
    if (reservedRunIds.isNotEmpty) 'reservedRunIds': reservedRunIds,
    'tokenSum': tokenSum,
    'unknownUsageCount': unknownUsageCount,
    'costMicros': costMicros,
    'currency': currency,
    'costs': costsByCurrency.isEmpty ? {currency: costMicros} : costsByCurrency,
    'updatedAt': updatedAt.millisecondsSinceEpoch,
  };

  static AiBudgetProjection? fromJson(Object? raw) {
    final map = _mapOrNull(raw);
    if (map == null) return null;
    final day = map['bucketDay'];
    if (day is! String) return null;
    final currency = map['currency'] is String
        ? map['currency'] as String
        : 'CNY';
    final costMicros = _intOrNull(map['costMicros']) ?? 0;
    final costs = <String, int>{};
    final rawCosts = map['costs'];
    if (rawCosts is Map) {
      for (final entry in rawCosts.entries) {
        final value = _intOrNull(entry.value);
        if (value != null) costs['${entry.key}'] = value;
      }
    }
    if (costs.isEmpty && costMicros > 0) costs[currency] = costMicros;
    return AiBudgetProjection(
      bucketDay: day,
      bookId: map['bookId'] is String ? map['bookId'] as String : null,
      requestCount: _intOrNull(map['requestCount']) ?? 0,
      taskCount: _intOrNull(map['taskCount']) ?? 0,
      reservedRequestCount: _intOrNull(map['reservedRequestCount']) ?? 0,
      reservedTaskCount: _intOrNull(map['reservedTaskCount']) ?? 0,
      reservedRequestIds: _stringList(map['reservedRequestIds']),
      reservedTaskIds: _stringList(map['reservedTaskIds']),
      reservedRunIds: _stringMap(map['reservedRunIds']),
      tokenSum: _intOrNull(map['tokenSum']) ?? 0,
      unknownUsageCount: _intOrNull(map['unknownUsageCount']) ?? 0,
      costMicros: costMicros,
      currency: currency,
      updatedAt: _date(map['updatedAt']) ?? DateTime.now(),
      costsByCurrency: Map.unmodifiable(costs),
    );
  }
}
