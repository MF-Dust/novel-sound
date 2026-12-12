import 'dart:convert';

import 'package:flutter/foundation.dart';

part 'models/ai_enums.dart';
part 'models/ai_edits.dart';
part 'models/ai_settings_models.dart';
part 'models/ai_feedback_models.dart';
part 'models/ai_run_models.dart';
part 'models/ai_trial_models.dart';

/// Wire and storage models for the AI reading layer.
///
/// Everything in this file is plain Dart. The stores keep JSON maps so the
/// schema can evolve without Hive adapters; the reader never sees these
/// objects directly except through [AiEditSpan] and [AiDisplayResult].

/// Sentinel for copyWith methods that need to clear nullable fields.
const Object _unset = Object();

Map<String, dynamic>? _mapOrNull(Object? raw) {
  if (raw is Map<String, dynamic>) return raw;
  if (raw is Map) return raw.map((key, value) => MapEntry('$key', value));
  return null;
}

List<String> _stringList(Object? raw) => [
  if (raw is List)
    for (final value in raw)
      if (value is String) value,
];

Map<String, String> _stringMap(Object? raw) {
  final map = _mapOrNull(raw);
  if (map == null) return const {};
  return {
    for (final entry in map.entries)
      if (entry.value is String) entry.key.toString(): entry.value as String,
  };
}

int? _intOrNull(Object? value) => switch (value) {
  int v => v,
  num v when v.isFinite => v.toInt(),
  _ => null,
};

int _int(Object? value, int fallback, int min, int max) {
  final v = _intOrNull(value) ?? fallback;
  return v.clamp(min, max);
}

double? _doubleOrNull(Object? value) => switch (value) {
  num v when v.isFinite => v.toDouble(),
  _ => null,
};

double _double(Object? value, double fallback, double min, double max) {
  final v = _doubleOrNull(value) ?? fallback;
  return v.clamp(min, max);
}

DateTime? _date(Object? value) {
  final millis = _intOrNull(value);
  if (millis == null || millis <= 0) return null;
  return DateTime.fromMillisecondsSinceEpoch(millis);
}
