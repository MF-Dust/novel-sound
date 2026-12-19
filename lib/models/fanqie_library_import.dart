/// Credential-free projection shared by Android import and the local converter.
/// Novels support progress import; explicit listening rows enter the shelf only.
library;

import 'media_item.dart';
import 'value_guards.dart';

bool resolveFanqieChapter(Map<String, dynamic> record, List<Chapter> chapters) {
  final chapterId = record['chapterId'];
  if (chapterId == null) return false;
  final index = chapters.indexWhere((c) => c.itemId == chapterId);
  if (index < 0) return false;
  record['episode'] = index;
  record['progress'] = index / chapters.length;
  record['ep'] = '第 ${index + 1} 章';
  return true;
}

class FanqieLibraryImport {
  final Map<String, Map<String, dynamic>> _books = {};
  final Map<String, Map<String, dynamic>> _positions = {};
  final Set<String> _shelfIds = {};
  final Set<String> _deletedShelfIds = {};
  final Map<String, String> _groupNames = {};
  final Map<String, ({String? id, String? name, int modified})> _bookGroups =
      {};
  bool _hasShelfSource = false;
  bool _shelfSourceFailed = false;
  int _serverTime = 0;
  int received = 0;
  int failed = 0;
  int skipped = 0;

  static bool _isShelfResource(Object? resource) =>
      resource == 'shelf_list' ||
      resource == 'shelf_info' ||
      resource == 'folder_detail';

  static bool _isDeleted(Map raw) =>
      raw['is_delete'] == true || raw['is_delete'] == 1;

  void addSource(Map<String, dynamic> source) {
    final resource = source['resource'];
    if (source['status'] != 'received') {
      failed++;
      if (_isShelfResource(resource)) _shelfSourceFailed = true;
      return;
    }
    received++;
    final payload = source['payload'];
    if (payload is! Map || !const [0, '0'].contains(payload['code'])) {
      if (_isShelfResource(resource)) _shelfSourceFailed = true;
      return;
    }
    final data = payload['data'];
    if (resource == 'book_detail') {
      if (data is Map) _metadata(data);
      return;
    }
    if (resource == 'history' && data is Map) {
      for (final raw in data['data_list'] as List? ?? const []) {
        if (raw is! Map) continue;
        if (!_novel(raw) || _isDeleted(raw)) {
          skipped++;
          continue;
        }
        final record = _include(raw);
        if (record == null) continue;
        final time = _time(raw);
        if (time > (record['time'] as int)) record['time'] = time;
      }
    } else if (_isShelfResource(resource)) {
      _hasShelfSource = true;
      if (data is Map && resource != 'folder_detail') {
        _readShelfGroups(resource, data);
        if (resource == 'shelf_list') {
          final st = int.tryParse('${data['server_time'] ?? 0}') ?? 0;
          if (st > _serverTime) _serverTime = st;
          final update = data['book_shelf_info_update'];
          if (update is Map && update['del_book_data'] is List) {
            for (final raw in update['del_book_data'] as List) {
              if (raw is! Map) continue;
              final key = _shelfKey(raw);
              if (key != null) {
                _deletedShelfIds.add(key);
                _shelfIds.remove(key);
              }
            }
          }
        }
      }
      void visit(dynamic value) {
        if (value is List) {
          for (final item in value) {
            visit(item);
          }
        } else if (value is Map) {
          if (value.containsKey('book_type') && value['book_type'] != null) {
            final key = _shelfKey(value);
            if (key == null || _isDeleted(value)) {
              skipped++;
              if (key != null) {
                _deletedShelfIds.add(key);
                _shelfIds.remove(key);
              }
              return;
            }
            // A book record's nested maps/lists are its own fields
            // (author info, nested recommendations), not more shelf
            // entries. Recursing into them would import recommendations
            // and related books as if the user had shelved them.
            final record = _include(value);
            if (record != null) {
              if (!_deletedShelfIds.contains(key)) {
                _shelfIds.add(key);
              }
              final time = _time(value);
              if (time > (record['time'] as int)) record['time'] = time;
            }
            return;
          }
          for (final entry in value.entries) {
            final key = entry.key.toString().toLowerCase();
            if (key.contains('recommend') || key.contains('delete')) {
              continue;
            }
            final child = entry.value;
            if (child is Map || child is List) visit(child);
          }
        }
      }

      visit(data);
    } else if ((resource == 'progress_list' || resource == 'progress_batch') &&
        data is List) {
      for (final raw in data) {
        if (raw is! Map || !_novel(raw)) continue;
        final record = _include(raw);
        final chapter = _id(raw['item_id']);
        if (record == null || chapter == null) continue;
        final id = record['id'] as String;
        final time = _time(raw);
        final previous = _positions[id];
        if (previous != null && time < (previous['time'] as int)) continue;
        _positions[id] = {
          'time': time,
          'chapterId': chapter,
          // Preserve evidence, never reinterpret paragraph offsets as UTF-16.
          'officialAnchor': {
            for (final key in [
              'order',
              'real_chapter_order',
              'paragraph_id',
              'paragraph_offset',
              'item_progress_rate',
              'progress_rate',
            ])
              if (raw[key] is num || raw[key] is String) key: raw[key],
          },
        };
      }
    }
  }

  // Ordinary bookshelf groups come from the shelf RPCs, not collections.
  void _readShelfGroups(Object? resource, Map data) {
    final definitions = data['group_data'];
    if (resource == 'shelf_info' && definitions is List) {
      for (final raw in definitions) {
        if (raw is! Map) continue;
        final id = _id(raw['group_id']);
        final name = _groupName(raw['group_name']);
        if (id != null && name != null) _groupNames[id] = name;
      }
    }
    final update = data['book_shelf_info_update'];
    for (final entries in [
      if (resource == 'shelf_info') data['book_shelf_info'],
      if (resource == 'shelf_list') ...[
        data['book_shelf_info_all'],
        if (update is Map) update['book_shelf_info'],
      ],
    ]) {
      if (entries is! List) continue;
      for (final raw in entries) {
        if (raw is! Map || _isDeleted(raw)) continue;
        final book = _shelfKey(raw);
        if (book == null ||
            !(raw.containsKey('group_id') || raw.containsKey('group_name'))) {
          continue;
        }
        final modified = int.tryParse('${raw['modify_time']}') ?? 0;
        final previous = _bookGroups[book];
        if (previous != null && modified < previous.modified) continue;
        _bookGroups[book] = (
          id: _id(raw['group_id']),
          name: _groupName(raw['group_name']),
          modified: modified,
        );
      }
    }
  }

  static String? _groupName(Object? raw) {
    if (raw is! String) return null;
    final name = raw.trim();
    return name.isNotEmpty && name.length <= 30 ? name : null;
  }

  Set<String> get shelfGroupNames => _groupNames.values.toSet();

  Map<String, String> get shelfBookGroups {
    final result = <String, String>{};
    for (final entry in _bookGroups.entries) {
      if (!_shelfIds.contains(entry.key)) continue;
      final name = _groupNames[entry.value.id] ?? entry.value.name;
      if (name != null) result[entry.key] = name;
    }
    return result;
  }

  bool _novel(Map raw) => raw['book_type']?.toString() == '0';

  static String? _shelfKey(Map raw) {
    final id = _id(raw['book_id_str']) ?? _id(raw['book_id']);
    if (id == null) return null;
    return switch (raw['book_type']?.toString()) {
      '0' => id,
      '1' => 'audio:$id',
      _ => null,
    };
  }

  static String shelfKeyOf(Map<String, dynamic> record) =>
      record['kind'] == 'audio' ? 'audio:${record['id']}' : '${record['id']}';

  Map<String, dynamic>? _include(Map raw) {
    final key = _shelfKey(raw);
    if (key == null) return null;
    final audio = key.startsWith('audio:');
    final id = audio ? key.substring('audio:'.length) : key;
    final record = _books.putIfAbsent(
      key,
      () => {
        'id': id,
        'bookId': id,
        'kind': audio ? 'audio' : 'book',
        'title': '',
        'cover': '',
        'author': '',
        'time': 0,
        'fanqieImported': true,
      },
    );
    _fill(record, raw);
    return record;
  }

  void _metadata(Map raw) {
    final id = _id(raw['book_id']);
    // Metadata alone is not proof of a shelf/history relationship.
    if (id == null) return;
    final record = _books[id];
    if (record != null) _fill(record, raw);
    final audio = _books['audio:$id'];
    if (audio != null) _fill(audio, raw, fillOnly: true);
  }

  void _fill(Map<String, dynamic> record, Map raw, {bool fillOnly = false}) {
    for (final field in {
      'title': 'book_name',
      'cover': 'thumb_url',
      'author': 'author',
    }.entries) {
      if (fillOnly && record[field.key] != '') continue;
      final value = raw[field.value];
      if (value is String && value.isNotEmpty && value.length <= 8192) {
        if (field.key == 'cover') {
          final uri = Uri.tryParse(value);
          if (uri == null ||
              !const ['http', 'https'].contains(uri.scheme) ||
              uri.host.isEmpty ||
              uri.userInfo.isNotEmpty) {
            continue;
          }
        }
        record[field.key] = value;
      }
    }
  }

  Set<String> get shelfIds => Set<String>.unmodifiable(_shelfIds);

  Set<String> get deletedShelfIds => Set<String>.unmodifiable(_deletedShelfIds);

  int get serverTime => _serverTime;

  bool get hasShelfSource => _hasShelfSource;

  bool get shelfSourceFailed => _shelfSourceFailed;

  List<Map<String, dynamic>> get shelfRecords => [
    for (final record in records)
      if (_shelfIds.contains(shelfKeyOf(record))) record,
  ];

  List<Map<String, dynamic>> get records => [
    for (final entry in _books.entries)
      if (entry.value['kind'] != 'audio' || _shelfIds.contains(entry.key))
        {
          ...entry.value,
          if (_positions[entry.key] case final position?) ...{
            'chapterId': position['chapterId'],
            'officialAnchor': position['officialAnchor'],
            'time': (entry.value['time'] as int) > (position['time'] as int)
                ? entry.value['time']
                : position['time'],
          },
        },
  ];

  static int _time(Map raw) {
    final ms = int.tryParse('${raw['read_timestamp_ms']}') ?? 0;
    final seconds = int.tryParse('${raw['read_timestamp']}') ?? 0;
    final time = ms > 0 ? ms : seconds * 1000;
    return time >= 0 && time <= kMaxJsDateMs ? time : 0;
  }

  static String? _id(dynamic value) {
    final text = value?.toString() ?? '';
    return RegExp(r'^[0-9]{1,20}$').hasMatch(text) &&
            !RegExp(r'^0+$').hasMatch(text)
        ? text
        : null;
  }
}
