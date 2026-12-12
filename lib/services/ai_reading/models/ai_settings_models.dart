part of '../ai_models.dart';

@immutable
class AiProviderProfile {
  const AiProviderProfile({
    required this.id,
    required this.label,
    required this.baseUrl,
    required this.credentialRef,
    required this.outputMode,
    this.temperature = 0.2,
    this.reasoningEffort = AiReasoningEffort.auto,
    this.models = const [],
    required this.createdAt,
    required this.updatedAt,
  });

  final String id;
  final String label;
  final String baseUrl;
  final String credentialRef;
  final AiOutputMode outputMode;
  final double temperature;
  final AiReasoningEffort reasoningEffort;
  final List<String> models;
  final DateTime createdAt;
  final DateTime updatedAt;

  String get host {
    final uri = Uri.tryParse(baseUrl);
    return uri?.host ?? baseUrl;
  }

  bool get isDeepSeek =>
      id == 'deepseek' || host.toLowerCase().endsWith('deepseek.com');

  AiProviderProfile copyWith({
    String? label,
    String? baseUrl,
    String? credentialRef,
    AiOutputMode? outputMode,
    double? temperature,
    AiReasoningEffort? reasoningEffort,
    List<String>? models,
    DateTime? updatedAt,
  }) => AiProviderProfile(
    id: id,
    label: label ?? this.label,
    baseUrl: baseUrl ?? this.baseUrl,
    credentialRef: credentialRef ?? this.credentialRef,
    outputMode: outputMode ?? this.outputMode,
    temperature: temperature ?? this.temperature,
    reasoningEffort: reasoningEffort ?? this.reasoningEffort,
    models: models ?? this.models,
    createdAt: createdAt,
    updatedAt: updatedAt ?? this.updatedAt,
  );

  Map<String, dynamic> toJson() => {
    'id': id,
    'label': label,
    'baseUrl': baseUrl,
    'credentialRef': credentialRef,
    'outputMode': outputMode.wire,
    'temperature': temperature,
    'reasoningEffort': reasoningEffort.name,
    'models': models,
    'createdAt': createdAt.millisecondsSinceEpoch,
    'updatedAt': updatedAt.millisecondsSinceEpoch,
  };

  static AiProviderProfile? fromJson(Object? raw) {
    final map = _mapOrNull(raw);
    if (map == null) return null;
    final id = map['id'];
    final baseUrl = map['baseUrl'];
    final credentialRef = map['credentialRef'];
    if (id is! String || baseUrl is! String || credentialRef is! String) {
      return null;
    }
    return AiProviderProfile(
      id: id,
      label: map['label'] is String ? map['label'] as String : '自定义提供商',
      baseUrl: baseUrl,
      credentialRef: credentialRef,
      outputMode: AiOutputMode.parse(map['outputMode']),
      temperature: _double(map['temperature'], 0.2, 0, 2),
      reasoningEffort: AiReasoningEffort.parse(map['reasoningEffort']),
      models: _stringList(map['models']),
      createdAt: _date(map['createdAt']) ?? DateTime.now(),
      updatedAt: _date(map['updatedAt']) ?? DateTime.now(),
    );
  }
}

@immutable
class AiModelCapability {
  const AiModelCapability({
    required this.key,
    required this.providerId,
    required this.endpoint,
    required this.apiFamily,
    required this.modelId,
    required this.outputMode,
    required this.schemaStrict,
    required this.schemaProjectionHash,
    required this.verifiedAt,
    required this.ok,
    this.detail,
  });

  final String key;
  final String providerId;
  final String endpoint;
  final String apiFamily;
  final String modelId;
  final AiOutputMode outputMode;
  final bool schemaStrict;
  final String schemaProjectionHash;
  final DateTime verifiedAt;
  final bool ok;
  final String? detail;

  Map<String, dynamic> toJson() => {
    'key': key,
    'providerId': providerId,
    'endpoint': endpoint,
    'apiFamily': apiFamily,
    'modelId': modelId,
    'outputMode': outputMode.wire,
    'schemaStrict': schemaStrict,
    'schemaProjectionHash': schemaProjectionHash,
    'verifiedAt': verifiedAt.millisecondsSinceEpoch,
    'ok': ok,
    if (detail != null) 'detail': detail,
  };

  static AiModelCapability? fromJson(Object? raw) {
    final map = _mapOrNull(raw);
    if (map == null) return null;
    final key = map['key'];
    if (key is! String) return null;
    return AiModelCapability(
      key: key,
      providerId: map['providerId'] is String
          ? map['providerId'] as String
          : '',
      endpoint: map['endpoint'] is String ? map['endpoint'] as String : '',
      apiFamily: map['apiFamily'] is String
          ? map['apiFamily'] as String
          : 'chat.completions',
      modelId: map['modelId'] is String ? map['modelId'] as String : '',
      outputMode: AiOutputMode.parse(map['outputMode']),
      schemaStrict: map['schemaStrict'] == true,
      schemaProjectionHash: map['schemaProjectionHash'] is String
          ? map['schemaProjectionHash'] as String
          : '',
      verifiedAt: _date(map['verifiedAt']) ?? DateTime.now(),
      ok: map['ok'] == true,
      detail: map['detail'] is String ? map['detail'] as String : null,
    );
  }
}

@immutable
class AiDeviceSettings {
  const AiDeviceSettings({
    this.cloudConsent = false,
    this.deviceDisabled = false,
  });

  final bool cloudConsent;
  final bool deviceDisabled;

  Map<String, dynamic> toJson() => {
    'cloudConsent': cloudConsent,
    'deviceDisabled': deviceDisabled,
  };

  AiDeviceSettings copyWith({bool? cloudConsent, bool? deviceDisabled}) =>
      AiDeviceSettings(
        cloudConsent: cloudConsent ?? this.cloudConsent,
        deviceDisabled: deviceDisabled ?? this.deviceDisabled,
      );

  static AiDeviceSettings fromJson(Object? raw) {
    final map = _mapOrNull(raw);
    return AiDeviceSettings(
      cloudConsent: map?['cloudConsent'] == true,
      deviceDisabled: map?['deviceDisabled'] == true,
    );
  }
}

@immutable
class AiGlobalSettings {
  const AiGlobalSettings({
    this.enabled = false,
    this.providerId,
    this.modelId,
    this.displayMode = AiDisplayMode.aiOptimized,
    this.behaviorPrompt,
    this.restoreCensoredWords = false,
    this.requestTimeoutSeconds = 120,
    this.contentRepairLimit = 2,
    this.transportRetryLimit = 1,
    this.prefetchEnabled = true,
    this.prefetchTriggerRatio = 0.5,
    this.maxPrefetchChapters = 1,
    this.prefetchConcurrency = 1,
    this.dailyTokenLimit = 1000000,
    this.bookTokenLimit = 200000,
    this.dailyRequestLimit = 200,
    this.bookRequestLimit = 60,
    this.dailyCostLimit,
    this.bookCostLimit,
    this.costCurrency = 'CNY',
    this.markStyle = 'dotted',
    this.usagePriceProfile,
  });

  final bool enabled;
  final String? providerId;
  final String? modelId;
  final AiDisplayMode displayMode;
  final String? behaviorPrompt;
  final bool restoreCensoredWords;
  final int requestTimeoutSeconds;
  final int contentRepairLimit;
  final int transportRetryLimit;
  final bool prefetchEnabled;
  final double prefetchTriggerRatio;
  final int maxPrefetchChapters;
  final int prefetchConcurrency;
  final int dailyTokenLimit;
  final int bookTokenLimit;
  final int dailyRequestLimit;
  final int bookRequestLimit;
  final double? dailyCostLimit;
  final double? bookCostLimit;
  final String costCurrency;
  final String markStyle;
  final String? usagePriceProfile;

  AiGlobalSettings copyWith({
    bool? enabled,
    Object? providerId = _unset,
    Object? modelId = _unset,
    AiDisplayMode? displayMode,
    Object? behaviorPrompt = _unset,
    bool? restoreCensoredWords,
    int? requestTimeoutSeconds,
    int? contentRepairLimit,
    int? transportRetryLimit,
    bool? prefetchEnabled,
    double? prefetchTriggerRatio,
    int? maxPrefetchChapters,
    int? prefetchConcurrency,
    int? dailyTokenLimit,
    int? bookTokenLimit,
    int? dailyRequestLimit,
    int? bookRequestLimit,
    Object? dailyCostLimit = _unset,
    Object? bookCostLimit = _unset,
    String? costCurrency,
    String? markStyle,
    Object? usagePriceProfile = _unset,
  }) => AiGlobalSettings(
    enabled: enabled ?? this.enabled,
    restoreCensoredWords: restoreCensoredWords ?? this.restoreCensoredWords,
    providerId: identical(providerId, _unset)
        ? this.providerId
        : providerId as String?,
    modelId: identical(modelId, _unset) ? this.modelId : modelId as String?,
    displayMode: displayMode ?? this.displayMode,
    behaviorPrompt: identical(behaviorPrompt, _unset)
        ? this.behaviorPrompt
        : behaviorPrompt as String?,
    requestTimeoutSeconds: requestTimeoutSeconds ?? this.requestTimeoutSeconds,
    contentRepairLimit: contentRepairLimit ?? this.contentRepairLimit,
    transportRetryLimit: transportRetryLimit ?? this.transportRetryLimit,
    prefetchEnabled: prefetchEnabled ?? this.prefetchEnabled,
    prefetchTriggerRatio: prefetchTriggerRatio ?? this.prefetchTriggerRatio,
    maxPrefetchChapters: maxPrefetchChapters ?? this.maxPrefetchChapters,
    prefetchConcurrency: prefetchConcurrency ?? this.prefetchConcurrency,
    dailyTokenLimit: dailyTokenLimit ?? this.dailyTokenLimit,
    bookTokenLimit: bookTokenLimit ?? this.bookTokenLimit,
    dailyRequestLimit: dailyRequestLimit ?? this.dailyRequestLimit,
    bookRequestLimit: bookRequestLimit ?? this.bookRequestLimit,
    dailyCostLimit: identical(dailyCostLimit, _unset)
        ? this.dailyCostLimit
        : dailyCostLimit as double?,
    bookCostLimit: identical(bookCostLimit, _unset)
        ? this.bookCostLimit
        : bookCostLimit as double?,
    costCurrency: costCurrency ?? this.costCurrency,
    markStyle: markStyle ?? this.markStyle,
    usagePriceProfile: identical(usagePriceProfile, _unset)
        ? this.usagePriceProfile
        : usagePriceProfile as String?,
  );

  Map<String, dynamic> toJson() => {
    'enabled': enabled,
    'providerId': providerId,
    'modelId': modelId,
    'displayMode': displayMode.name,
    'behaviorPrompt': behaviorPrompt,
    'restoreCensoredWords': restoreCensoredWords,
    'requestTimeoutSeconds': requestTimeoutSeconds,
    'contentRepairLimit': contentRepairLimit,
    'transportRetryLimit': transportRetryLimit,
    'prefetchEnabled': prefetchEnabled,
    'prefetchTriggerRatio': prefetchTriggerRatio,
    'maxPrefetchChapters': maxPrefetchChapters,
    'prefetchConcurrency': prefetchConcurrency,
    'dailyTokenLimit': dailyTokenLimit,
    'bookTokenLimit': bookTokenLimit,
    'dailyRequestLimit': dailyRequestLimit,
    'bookRequestLimit': bookRequestLimit,
    'dailyCostLimit': dailyCostLimit,
    'bookCostLimit': bookCostLimit,
    'costCurrency': costCurrency,
    'markStyle': markStyle,
    'usagePriceProfile': usagePriceProfile,
  };

  factory AiGlobalSettings.fromJson(Object? raw) {
    final map = _mapOrNull(raw) ?? const {};
    return AiGlobalSettings(
      enabled: map['enabled'] == true,
      restoreCensoredWords: map['restoreCensoredWords'] == true,
      providerId: map['providerId'] is String
          ? map['providerId'] as String
          : null,
      modelId: map['modelId'] is String ? map['modelId'] as String : null,
      displayMode: AiDisplayMode.parse(map['displayMode']),
      behaviorPrompt: map['behaviorPrompt'] is String
          ? map['behaviorPrompt'] as String
          : null,
      requestTimeoutSeconds: _int(map['requestTimeoutSeconds'], 120, 10, 600),
      contentRepairLimit: _int(map['contentRepairLimit'], 2, 0, 3),
      transportRetryLimit: _int(map['transportRetryLimit'], 1, 0, 2),
      prefetchEnabled: map['prefetchEnabled'] != false,
      prefetchTriggerRatio: _double(map['prefetchTriggerRatio'], 0.5, 0, 0.9),
      maxPrefetchChapters: _int(map['maxPrefetchChapters'], 1, 1, 3),
      prefetchConcurrency: 1,
      dailyTokenLimit: _int(map['dailyTokenLimit'], 1000000, 1000, 100000000),
      bookTokenLimit: _int(map['bookTokenLimit'], 200000, 1000, 100000000),
      dailyRequestLimit: _int(map['dailyRequestLimit'], 200, 1, 100000),
      bookRequestLimit: _int(map['bookRequestLimit'], 60, 1, 100000),
      dailyCostLimit: _doubleOrNull(map['dailyCostLimit']),
      bookCostLimit: _doubleOrNull(map['bookCostLimit']),
      costCurrency: map['costCurrency'] is String
          ? map['costCurrency'] as String
          : 'CNY',
      markStyle: map['markStyle'] is String
          ? map['markStyle'] as String
          : 'dotted',
      usagePriceProfile: map['usagePriceProfile'] is String
          ? map['usagePriceProfile'] as String
          : null,
    );
  }
}

@immutable
class AiEffectiveValue<T> {
  const AiEffectiveValue(this.value, this.source);
  final T value;
  final String source;
}

@immutable
class AiEffectiveSettings {
  const AiEffectiveSettings({
    required this.global,
    required this.enabled,
    required this.displayMode,
    required this.providerId,
    required this.modelId,
    required this.behaviorPrompt,
    required this.prefetchEnabled,
    required this.prefetchTriggerRatio,
    required this.maxPrefetchChapters,
    required this.requestTimeoutSeconds,
    required this.contentRepairLimit,
    required this.transportRetryLimit,
    required this.dailyTokenLimit,
    required this.bookTokenLimit,
    required this.dailyRequestLimit,
    required this.bookRequestLimit,
    required this.dailyCostLimit,
    required this.bookCostLimit,
    required this.markStyle,
    required this.sources,
  });

  final AiGlobalSettings global;
  final bool enabled;
  final AiDisplayMode displayMode;
  final String? providerId;
  final String? modelId;
  final String? behaviorPrompt;
  final bool prefetchEnabled;
  final double prefetchTriggerRatio;
  final int maxPrefetchChapters;
  final int requestTimeoutSeconds;
  final int contentRepairLimit;
  final int transportRetryLimit;
  final int dailyTokenLimit;
  final int bookTokenLimit;
  final int dailyRequestLimit;
  final int bookRequestLimit;
  final double? dailyCostLimit;
  final double? bookCostLimit;
  final String markStyle;
  final Map<String, String> sources;
}
