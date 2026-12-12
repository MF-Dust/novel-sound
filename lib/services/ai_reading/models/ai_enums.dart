part of '../ai_models.dart';

enum AiDisplayMode {
  original,
  customOnly,
  aiOptimized;

  static AiDisplayMode parse(Object? value, {AiDisplayMode? fallback}) {
    return switch (value) {
      'original' => AiDisplayMode.original,
      'customOnly' => AiDisplayMode.customOnly,
      'aiOptimized' => AiDisplayMode.aiOptimized,
      _ => fallback ?? AiDisplayMode.aiOptimized,
    };
  }
}

enum AiOutputMode {
  jsonObject,
  jsonSchema;

  static AiOutputMode parse(Object? value, {AiOutputMode? fallback}) {
    return switch (value) {
      'json_schema' || 'jsonSchema' => AiOutputMode.jsonSchema,
      'json_object' || 'jsonObject' => AiOutputMode.jsonObject,
      _ => fallback ?? AiOutputMode.jsonObject,
    };
  }

  String get wire =>
      this == AiOutputMode.jsonSchema ? 'json_schema' : 'json_object';
}

/// Reasoning budget forwarded to providers that support it. `auto` sends no
/// parameter at all, which keeps provider defaults untouched.
enum AiReasoningEffort {
  auto,
  off,
  low,
  medium,
  high,
  max;

  static AiReasoningEffort parse(Object? value, {AiReasoningEffort? fallback}) {
    return switch (value) {
      'auto' => AiReasoningEffort.auto,
      'off' || 'none' || 'disabled' => AiReasoningEffort.off,
      'low' => AiReasoningEffort.low,
      'medium' => AiReasoningEffort.medium,
      'high' => AiReasoningEffort.high,
      'max' || 'xhigh' => AiReasoningEffort.max,
      _ => fallback ?? AiReasoningEffort.auto,
    };
  }

  String get label => switch (this) {
    AiReasoningEffort.auto => '自动',
    AiReasoningEffort.off => '关闭',
    AiReasoningEffort.low => '低',
    AiReasoningEffort.medium => '中',
    AiReasoningEffort.high => '高',
    AiReasoningEffort.max => '最高',
  };

  String get wire => switch (this) {
    AiReasoningEffort.auto => 'auto',
    AiReasoningEffort.off => 'none',
    AiReasoningEffort.low => 'low',
    AiReasoningEffort.medium => 'medium',
    AiReasoningEffort.high => 'high',
    AiReasoningEffort.max => 'max',
  };
}

/// Live progress of one streamed Chat Completions response.
///
/// `estimatedTokens` counts reasoning and content characters with a cheap
/// heuristic until the provider returns the final `usage`; `exact` is true
/// only for that final value. It is display-only and never enters the ledger.
@immutable
class AiStreamProgress {
  const AiStreamProgress({
    this.reasoningChars = 0,
    this.contentChars = 0,
    this.estimatedTokens = 0,
    this.attempt = 1,
    this.exact = false,
    this.notice,
  });

  final int reasoningChars;
  final int contentChars;
  final int estimatedTokens;
  final int attempt;
  final bool exact;
  final String? notice;

  AiStreamProgress copyWith({
    int? reasoningChars,
    int? contentChars,
    int? estimatedTokens,
    int? attempt,
    bool? exact,
    Object? notice = _unset,
  }) => AiStreamProgress(
    reasoningChars: reasoningChars ?? this.reasoningChars,
    contentChars: contentChars ?? this.contentChars,
    estimatedTokens: estimatedTokens ?? this.estimatedTokens,
    attempt: attempt ?? this.attempt,
    exact: exact ?? this.exact,
    notice: identical(notice, _unset) ? this.notice : notice as String?,
  );
}

enum AiRunKind {
  formalFirst,
  formalRefresh,
  formalPrefetch,
  trial,
  promptOptimize,
  probe,
  recovered;

  static AiRunKind parse(Object? value) => switch (value) {
    'formalRefresh' => AiRunKind.formalRefresh,
    'formalPrefetch' => AiRunKind.formalPrefetch,
    'trial' => AiRunKind.trial,
    'promptOptimize' => AiRunKind.promptOptimize,
    'probe' => AiRunKind.probe,
    'recovered' => AiRunKind.recovered,
    _ => AiRunKind.formalFirst,
  };

  String get wire => name;
}

enum AiRunState {
  running,
  validating,
  repairing,
  success,
  failed,
  cancelled,
  storageFailed,
  interrupted;

  static AiRunState parse(Object? value) => values.firstWhere(
    (e) => e.name == value,
    orElse: () => AiRunState.failed,
  );
}

enum AiFeedbackKind {
  good,
  shouldNotChange,
  wrongChange,
  missedChange;

  static AiFeedbackKind parse(Object? value) => switch (value) {
    'good' => AiFeedbackKind.good,
    'shouldNotChange' => AiFeedbackKind.shouldNotChange,
    'wrongChange' => AiFeedbackKind.wrongChange,
    'missedChange' => AiFeedbackKind.missedChange,
    _ => AiFeedbackKind.missedChange,
  };

  String get label => switch (this) {
    AiFeedbackKind.good => '改得好',
    AiFeedbackKind.shouldNotChange => '不该改',
    AiFeedbackKind.wrongChange => '改错了',
    AiFeedbackKind.missedChange => '漏改了',
  };
}

enum AiFeedbackStatus {
  active,
  archived,
  superseded,
  deleted;

  static AiFeedbackStatus parse(Object? value) => values.firstWhere(
    (e) => e.name == value,
    orElse: () => AiFeedbackStatus.active,
  );
}

enum AiProtectionPolicy {
  keepOriginal,
  keepApprovedEdit;

  static AiProtectionPolicy parse(Object? value) => switch (value) {
    'keepApprovedEdit' => AiProtectionPolicy.keepApprovedEdit,
    'keep_original' => AiProtectionPolicy.keepOriginal,
    _ => AiProtectionPolicy.keepOriginal,
  };

  String get wire => this == AiProtectionPolicy.keepApprovedEdit
      ? 'keepApprovedEdit'
      : 'keep_original';
}

enum AiProtectionStatus {
  active,
  revoked,
  superseded;

  static AiProtectionStatus parse(Object? value) => values.firstWhere(
    (e) => e.name == value,
    orElse: () => AiProtectionStatus.revoked,
  );
}

enum AiTrialVerdict {
  passed,
  failed,
  needsReview,
  cannotJudge,
  runFailed;

  static AiTrialVerdict parse(Object? value) => values.firstWhere(
    (e) => e.name == value,
    orElse: () => AiTrialVerdict.cannotJudge,
  );

  String get label => switch (this) {
    AiTrialVerdict.passed => '符合',
    AiTrialVerdict.failed => '未符合',
    AiTrialVerdict.needsReview => '待人工确认',
    AiTrialVerdict.cannotJudge => '无法判断',
    AiTrialVerdict.runFailed => '运行失败',
  };
}

enum AiUsageStatus {
  known,
  partial,
  unknown;

  static AiUsageStatus parse(Object? value) => values.firstWhere(
    (e) => e.name == value,
    orElse: () => AiUsageStatus.unknown,
  );
}
