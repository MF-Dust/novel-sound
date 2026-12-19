part of 'library_store.dart';

const _legacyTimeKey = '_legacy_media_time_v1';
const _allocatedTimeKey = '_allocated_media_time_v1';
const _newTimeKey = '_new_media_time_v1';
const _kindKey = '_media_kind_v1';
const _touchedKey = '_last_touched_v1';

bool _hasReadTimeData(dynamic raw) {
  if (raw is! Map) return false;
  if (_readTimeRecord(raw).isNotEmpty) return true;
  final newDays = raw[_newTimeKey];
  if (newDays is Map && _readTimeRecord(newDays).isNotEmpty) return true;
  final legacy = raw[_legacyTimeKey];
  if (legacy is Map && _visibleLegacyDays(raw).isNotEmpty) {
    return true;
  }
  return false;
}

bool _readTimeNeedsPrune(Map<dynamic, dynamic> raw) {
  final own = _datedCount(raw);
  if (own > LibraryStore.readTimeRetentionDays) return true;
  final newDays = raw[_newTimeKey];
  if (newDays is Map &&
      _datedCount(newDays) > LibraryStore.readTimeRetentionDays) {
    return true;
  }
  final allocated = raw[_allocatedTimeKey];
  if (allocated is Map &&
      _datedCount(allocated) > LibraryStore.readTimeRetentionDays) {
    return true;
  }
  final legacy = raw[_legacyTimeKey];
  if (legacy is Map) {
    final days = legacy['days'];
    if (days is Map && _datedCount(days) > LibraryStore.readTimeRetentionDays) {
      return true;
    }
    final discarded = legacy['discardedDays'];
    if (discarded is Map &&
        _datedCount(discarded) > LibraryStore.readTimeRetentionDays) {
      return true;
    }
  }
  return false;
}

int _datedCount(dynamic raw) {
  if (raw is! Map || raw.length <= LibraryStore.readTimeRetentionDays) return 0;
  var count = 0;
  for (final entry in _readTimeRecord(raw).entries) {
    if (_parseDayKey(entry.key) != null) count++;
  }
  return count;
}

Map<String, double> _keepNewestDays(Map<String, double> days) {
  if (days.length <= LibraryStore.readTimeRetentionDays) return days;
  final dated = <String, DateTime>{};
  final undated = <String>[];
  for (final key in days.keys) {
    final date = _parseDayKey(key);
    if (date == null) {
      undated.add(key);
    } else {
      dated[key] = date;
    }
  }
  if (dated.length <= LibraryStore.readTimeRetentionDays) return days;
  final keys = dated.keys.toList()
    ..sort((a, b) => dated[a]!.compareTo(dated[b]!));
  final kept = keys.sublist(keys.length - LibraryStore.readTimeRetentionDays);
  return {
    for (final key in kept) key: days[key]!,
    for (final key in undated) key: days[key]!,
  };
}

String? _legacyMediaKey(Map<dynamic, dynamic> record, {String? id}) {
  final kind = record['kind'];
  if (record['contentId'] != null || (kind != 'audio' && kind != 'manga')) {
    return null;
  }
  return '$kind:${id ?? record['id']}';
}

(String, Map<String, double>)? _legacyTimeAllocation(dynamic raw) {
  if (raw is! Map) return null;
  final value = raw[_legacyTimeKey];
  if (value is! Map || value['sourceId'] is! String || value['days'] is! Map) {
    return null;
  }
  final id = value['sourceId'] as String;
  return id.isEmpty ? null : (id, _readTimeRecord(value['days']));
}

Map<String, double> _discardedLegacyDays(dynamic raw) {
  final legacy = raw is Map ? raw[_legacyTimeKey] : null;
  return legacy is Map ? _readTimeRecord(legacy['discardedDays']) : {};
}

Map<String, double> _visibleLegacyDays(dynamic raw) {
  final days = _legacyTimeAllocation(raw)?.$2 ?? <String, double>{};
  _subtractDays(days, _discardedLegacyDays(raw));
  return days;
}

Map<String, double> _allocatedReadTime(dynamic raw) =>
    raw is Map ? _readTimeRecord(raw[_allocatedTimeKey]) : {};

void _mergeMaxDays(Map<String, double> target, Map<String, double> days) {
  for (final day in days.entries) {
    if (day.value > (target[day.key] ?? 0)) target[day.key] = day.value;
  }
}

Map<String, dynamic> _readTimeStorage(dynamic raw) {
  final out = <String, dynamic>{..._readTimeRecord(raw)};
  if (raw is Map) {
    final legacy = raw[_legacyTimeKey];
    if (legacy is Map) {
      out[_legacyTimeKey] = {
        ...legacy,
        'days': _readTimeRecord(legacy['days']),
        if (legacy['discardedDays'] is Map)
          'discardedDays': _readTimeRecord(legacy['discardedDays']),
      };
    }
    if (raw[_newTimeKey] is Map) out[_newTimeKey] = _newReadTime(raw);
    if (raw[_allocatedTimeKey] is Map) {
      out[_allocatedTimeKey] = _allocatedReadTime(raw);
    }
    if (raw[_kindKey] is String) out[_kindKey] = raw[_kindKey];
    final touched = _finiteNumber(raw[_touchedKey]);
    if (touched != null) out[_touchedKey] = touched;
  }
  return out;
}

/// Keeps only the most recent [LibraryStore.readTimeRetentionDays] day buckets, including
/// the nested legacy/new-media day maps, so every record stays bounded.
void _pruneRecordDays(Map<String, dynamic> record) {
  _pruneDayMap(record);
  final newDays = record[_newTimeKey];
  if (newDays is Map) _pruneDayMap(newDays);
  final allocated = record[_allocatedTimeKey];
  if (allocated is Map) _pruneDayMap(allocated);
  final legacy = record[_legacyTimeKey];
  if (legacy is Map && legacy['days'] is Map) {
    // Each stored map is bounded independently. The merged window is capped
    // in readTimeSnapshot(), which avoids dropping overlapping seconds.
    _pruneDayMap(legacy['days'] as Map);
    final discarded = legacy['discardedDays'];
    if (discarded is Map) {
      // Discarded seconds are part of the same allocation, not another
      // independent window that may outlive its high-water day buckets.
      final days = legacy['days'] as Map;
      discarded.removeWhere((key, _) => !days.containsKey(key));
    }
  }
}

void _pruneDayMap(Map<dynamic, dynamic> days) {
  final keep = LibraryStore.readTimeRetentionDays;
  if (days.length <= keep) return;
  final dated = <dynamic, DateTime>{};
  for (final key in days.keys) {
    final date = key is String ? _parseDayKey(key) : null;
    if (date != null) dated[key] = date;
  }
  if (dated.length <= keep) return;
  final keys = dated.keys.toList()
    ..sort((a, b) => dated[a]!.compareTo(dated[b]!));
  for (final key in keys.take(keys.length - keep)) {
    days.remove(key);
  }
}

DateTime? _parseDayKey(String key) {
  final parts = key.split('-');
  if (parts.length != 3) return null;
  final year = int.tryParse(parts[0]);
  final month = int.tryParse(parts[1]);
  final day = int.tryParse(parts[2]);
  if (year == null || month == null || day == null) return null;
  if (year < 1 || year > 9999) return null;
  if (month < 1 || month > 12 || day < 1 || day > 31) return null;
  return DateTime(year, month, day);
}

Map<String, double> _newReadTime(dynamic raw) =>
    raw is Map ? _readTimeRecord(raw[_newTimeKey]) : {};

void _addDays(
  Map<String, Map<String, double>> totals,
  String id,
  Map<String, double> days,
) {
  if (days.isEmpty) return;
  final target = totals.putIfAbsent(id, () => <String, double>{});
  for (final day in days.entries) {
    target[day.key] = (target[day.key] ?? 0) + day.value;
  }
}

void _subtractDays(Map<String, double>? target, Map<String, double> days) {
  if (target == null) return;
  for (final day in days.entries) {
    final remaining = (target[day.key] ?? 0) - day.value;
    if (remaining > 0) {
      target[day.key] = remaining;
    } else {
      target.remove(day.key);
    }
  }
}

String _dayKey(DateTime d) => '${d.year}-${d.month}-${d.day}';

num? _finiteNumber(dynamic value) {
  final number = value is num
      ? value
      : value is String
      ? num.tryParse(value)
      : null;
  return number != null && number.isFinite ? number : null;
}

double? _daySeconds(dynamic key, dynamic value) {
  // Numeric metadata is not a day counter.
  if (key == _kindKey || key == _touchedKey) return null;
  final seconds = _finiteNumber(value);
  return seconds != null && seconds >= 0 ? seconds.toDouble() : null;
}

Map<String, double> _readTimeRecord(dynamic raw) {
  if (raw is! Map) return {};
  final days = <String, double>{};
  raw.forEach((key, value) {
    final seconds = _daySeconds(key, value);
    if (seconds != null) days[key.toString()] = seconds;
  });
  return days;
}

bool _hasAllocation(Map<dynamic, dynamic> raw) =>
    raw[_legacyTimeKey] is Map || raw[_allocatedTimeKey] is Map;

/// Aggregates used by the statistics screens. No per-book day maps are retained.
class ReadTimeSummary {
  final dayMinutes = <String, double>{};
  final secondsById = <String, double>{};
  final Map<String, String> kinds;
  double listeningSeconds = 0;

  ReadTimeSummary._(this.kinds);

  ReadTimeSummary.fromSnapshot(
    Map<String, Map<String, double>> times,
    this.kinds,
  ) {
    times.forEach((id, days) {
      final audio = id.startsWith('audio:') || kinds[id] == 'audio';
      var total = 0.0;
      days.forEach((day, seconds) {
        _addDay(day, seconds, audio);
        total += seconds;
      });
      secondsById[id] = total;
    });
  }

  void _addDay(String day, double seconds, bool audio) {
    dayMinutes[day] = (dayMinutes[day] ?? 0) + seconds / 60;
    if (audio) listeningSeconds += seconds;
  }

  // An explicitly recorded zero suppresses flat estimates; metadata alone
  // must not. Non-string keys need the snapshot's key collision handling.
  bool _addStored(String id, Map<dynamic, dynamic> raw) {
    final kind = raw[_kindKey];
    if (kind is String && kind.trim().isNotEmpty) kinds[id] = kind.trim();
    final audio = id.startsWith('audio:') || kinds[id] == 'audio';
    var validKeys = true;
    double? total;
    raw.forEach((key, value) {
      if (key is! String) {
        validKeys = false;
        return;
      }
      final seconds = _daySeconds(key, value);
      if (seconds == null) return;
      _addDay(key, seconds, audio);
      total = (total ?? 0) + seconds;
    });
    if (total != null) secondsById[id] = total!;
    return validKeys;
  }
}

extension _LibraryReadTime on LibraryStore {
  // Only unscoped audio/manga rows need a migration. Avoid copying and
  // sanitizing every history row just to check the kind and identity.
  Iterable<(String, String)> get _legacyHistoryRecords sync* {
    for (final key in _rawHistoryKeys) {
      final raw = _rawHistoryGet(key);
      if (raw is! Map) continue;
      final id = key.toString();
      final target = _legacyMediaKey(raw, id: id);
      if (id.isNotEmpty && target != null) yield (id, target);
    }
  }

  Future<void> _pruneReadTimeChunk(Iterable<dynamic> keys) async {
    final generation = _generation;
    if (_nativeReady) {
      final puts = <String, Map<String, dynamic>>{};
      final deletes = <String>[];
      for (final key in keys) {
        final raw = _readTimeCache[key];
        if (raw == null || !_hasReadTimeData(raw)) {
          if (_readTimeCache.containsKey(key)) deletes.add(key.toString());
          continue;
        }
        if (!_readTimeNeedsPrune(raw)) continue;
        final record = _readTimeStorage(raw);
        _pruneRecordDays(record);
        puts[key.toString()] = record;
      }
      await _applyReadTimeBatchNative(
        puts: puts,
        deletes: deletes,
        generation: generation,
      );
      return;
    }
    final updated = <dynamic, dynamic>{};
    final empty = <dynamic>[];
    for (final key in keys) {
      final raw = _readTimeBox!.get(key);
      if (raw is! Map || !_hasReadTimeData(raw)) {
        empty.add(key);
        continue;
      }
      if (!_readTimeNeedsPrune(raw)) continue;
      final record = _readTimeStorage(raw);
      _pruneRecordDays(record);
      updated[key] = record;
    }
    if (updated.isNotEmpty) await _readTimeBox!.putAll(updated);
    if (empty.isNotEmpty) await _readTimeBox!.deleteAll(empty);
  }

  Future<void> _preserveLegacyMedia(Map<String, dynamic> record) {
    if (_legacyMediaKey(record) == null) return Future<void>.value();
    final isNative = _nativeReady;
    final generation = _generation;
    return _serialize(() async {
      if (isNative && (generation != _generation || !_nativeReady)) return;
      await _preserveLegacyMediaInWrite(record);
    });
  }

  Future<void> _preserveLegacyMediaInWrite(Map<String, dynamic> record) async {
    final target = _legacyMediaKey(record);
    if (target == null) return;
    final id = record['id'] as String;
    final generation = _generation;
    final shouldPutHistory = !_rawHistoryContainsKey(target);
    final historyRecord = shouldPutHistory
        ? <String, dynamic>{...record, 'id': target, 'contentId': id}
        : null;

    final current = _rawReadTimeGet(target);
    final previous = _legacyTimeAllocation(current);
    final source = _rawReadTimeGet(id);
    final days = _readTimeRecord(source);
    _subtractDays(days, _newReadTime(source));
    // A retry can find both an existing allocation and newly migrated days.
    // Add only old seconds that have not already been assigned to any media.
    final live = _liveAllocationBaselines()[id] ?? <String, double>{};
    final assigned = Map<String, double>.from(live);
    _mergeMaxDays(assigned, _allocatedReadTime(source));
    _subtractDays(days, assigned);
    final allocated = previous?.$1 == id ? previous!.$2 : <String, double>{};
    final discarded = previous?.$1 == id && current is Map
        ? _discardedLegacyDays(current)
        : <String, double>{};
    if (days.isNotEmpty) {
      // A retired allocation can be followed by an SP migration backfill.
      // Carry its high-water mark into the new allocation, without displaying
      // the retired seconds again. The target write alone is retry-safe.
      final carry = _allocatedReadTime(source);
      _subtractDays(carry, live);
      for (final day in carry.entries) {
        allocated[day.key] = (allocated[day.key] ?? 0) + day.value;
        discarded[day.key] = (discarded[day.key] ?? 0) + day.value;
      }
    }
    for (final day in days.entries) {
      allocated[day.key] = (allocated[day.key] ?? 0) + day.value;
    }
    final nextRecord = <String, dynamic>{
      ..._readTimeStorage(current),
      _legacyTimeKey: {
        'sourceId': id,
        'days': allocated,
        if (discarded.isNotEmpty) 'discardedDays': discarded,
      },
      _touchedKey: DateTime.now().millisecondsSinceEpoch,
    };
    _pruneRecordDays(nextRecord);
    Map<String, dynamic>? sourceRecord;
    if (source is Map) {
      // The source keeps its own copy of the days; prune it too so the
      // allocation above does not re-credit an over-window bucket.
      sourceRecord = _readTimeStorage(source);
      _pruneRecordDays(sourceRecord);
      final touched = _finiteNumber(source[_touchedKey]);
      if (touched != null) sourceRecord[_touchedKey] = touched;
    }

    if (_nativeReady) {
      final readTimePuts = <String, Map<String, dynamic>>{};
      final readTimeDeletes = <String>[];
      if (_hasReadTimeData(nextRecord)) {
        readTimePuts[target] = LibraryStore._cloneJsonMap(nextRecord);
      } else if (_readTimeCache.containsKey(target)) {
        readTimeDeletes.add(target);
      }
      if (sourceRecord != null) {
        if (_hasReadTimeData(sourceRecord)) {
          readTimePuts[id] = LibraryStore._cloneJsonMap(sourceRecord);
        } else if (_readTimeCache.containsKey(id)) {
          readTimeDeletes.add(id);
        }
      }
      final historyPut = historyRecord == null
          ? null
          : LibraryStore._cloneJsonMap(historyRecord);
      final ops = <StoreTableBatchDto>[
        if (historyPut != null)
          StoreTableBatchDto(
            table: LibraryStore._histTable,
            puts: [LibraryStore._encodeEntry(target, historyPut)],
            deletes: const <String>[],
            clearFirst: false,
          ),
        if (readTimePuts.isNotEmpty || readTimeDeletes.isNotEmpty)
          StoreTableBatchDto(
            table: LibraryStore._readTimeTable,
            puts: [
              for (final entry in readTimePuts.entries)
                LibraryStore._encodeEntry(entry.key, entry.value),
            ],
            deletes: readTimeDeletes,
            clearFirst: false,
          ),
      ];
      if (ops.isNotEmpty) {
        await RustStorageBridge.applyMultiBatch(ops: ops);
        if (generation != _generation || !_nativeReady) return;
        if (historyPut != null) {
          _historyCache[target] = historyPut;
          _localHistoryCount = null;
          _historyRevision.value++;
        }
        if (readTimePuts.isNotEmpty || readTimeDeletes.isNotEmpty) {
          for (final key in readTimeDeletes) {
            _readTimeCache.remove(key);
          }
          _readTimeCache.addAll(readTimePuts);
          _readTimeRevision.value++;
        }
      }
      await _trimReadTimeIdentities();
      return;
    }

    if (historyRecord != null) {
      await _histBox!.put(target, historyRecord);
      _localHistoryCount = null;
    }
    if (_hasReadTimeData(nextRecord)) {
      await _readTimeBox!.put(target, nextRecord);
    } else if (_readTimeBox!.containsKey(target)) {
      // Never keep an empty preservation artifact: it would count against the
      // identity cap and could evict a record that holds real seconds.
      await _readTimeBox!.delete(target);
    }
    if (sourceRecord != null) {
      if (_hasReadTimeData(sourceRecord)) {
        await _readTimeBox!.put(id, sourceRecord);
      } else if (_readTimeBox!.containsKey(id)) {
        await _readTimeBox!.delete(id);
      }
    }
    await _trimReadTimeIdentities();
  }

  Map<String, Map<String, double>> _liveAllocationBaselines() {
    final baselines = <String, Map<String, double>>{};
    for (final raw in _rawReadTimeValues) {
      final allocation = _legacyTimeAllocation(raw);
      if (allocation != null) _addDays(baselines, allocation.$1, allocation.$2);
    }
    return baselines;
  }

  Map<String, Map<String, double>> _allocationBaselines() {
    final baselines = _liveAllocationBaselines();
    for (final key in _rawReadTimeKeys) {
      final assigned = _allocatedReadTime(_rawReadTimeGet(key));
      if (assigned.isEmpty) continue;
      _mergeMaxDays(baselines.putIfAbsent(key.toString(), () => {}), assigned);
    }
    return baselines;
  }

  Future<void> _trimReadTimeIdentities() async {
    if (_rawReadTimeLength <= LibraryStore.maxReadTimeIdentities) return;
    final generation = _generation;
    final entries = <({dynamic key, num touched, bool hasData})>[];
    for (final key in _rawReadTimeKeys) {
      final raw = _rawReadTimeGet(key);
      entries.add((
        key: key,
        touched: raw is Map ? (_finiteNumber(raw[_touchedKey]) ?? 0) : 0,
        hasData: _hasReadTimeData(raw),
      ));
    }
    entries.sort((a, b) {
      if (a.hasData != b.hasData) return a.hasData ? 1 : -1;
      return a.touched.compareTo(b.touched);
    });
    final removeCount = entries.length - LibraryStore.maxReadTimeIdentities;
    if (removeCount <= 0) return;
    final doomed = entries.take(removeCount).map((entry) => entry.key).toSet();
    // Note: Allocation/source records can be evicted independently. See
    // .agents/notes/implemented/bug-fix/2026-09-17-reviewed-runtime-boundaries.md.
    // Keep the assigned baseline on surviving sources before removing a
    // target. A failed delete leaves both copies, combined by max, not sum.
    final baselines = _allocationBaselines();
    final sources = <String, Map<String, dynamic>>{};
    for (final key in doomed) {
      final allocation = _legacyTimeAllocation(_rawReadTimeGet(key));
      if (allocation == null || doomed.contains(allocation.$1)) continue;
      final sourceId = allocation.$1;
      final source = _rawReadTimeGet(sourceId);
      if (source is! Map) continue;
      final record = _readTimeStorage(source);
      record[_allocatedTimeKey] = baselines[sourceId]!;
      _pruneRecordDays(record);
      sources[sourceId] = record;
    }
    if (_nativeReady) {
      await _applyReadTimeBatchNative(
        puts: sources,
        deletes: [for (final key in doomed) key.toString()],
        generation: generation,
      );
      return;
    }
    if (sources.isNotEmpty) await _readTimeBox!.putAll(sources);
    await _readTimeBox!.deleteAll(doomed);
  }
}
