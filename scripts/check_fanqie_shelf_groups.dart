import 'package:fqapp/models/fanqie_library_import.dart';

void main() {
  final parser = FanqieLibraryImport();
  void add(String resource, Map<String, Object?> data, {int code = 0}) =>
      parser.addSource({
        'resource': resource,
        'status': 'received',
        'payload': {'code': code, 'data': data},
      });

  add('shelf_info', {
    'group_data': [
      {'group_id': 7, 'group_name': '看完的'},
      {'group_id': 8, 'group_name': '空分组'},
    ],
    'book_shelf_info': [
      {'book_id': '101', 'book_type': 0, 'group_id': 7},
    ],
  });
  add('shelf_list', {
    'book_shelf_info_all': [
      {'book_id': '102', 'book_type': 0, 'group_name': '在读', 'modify_time': 10},
      {'book_id': '103', 'book_type': 0, 'group_name': '旧组', 'modify_time': 10},
      {'book_id': '104', 'book_type': 2, 'group_id': 7},
      {'book_id': '105', 'book_type': 0, 'group_id': 7, 'is_delete': true},
    ],
  });
  add('shelf_list', {
    'book_shelf_info_update': {
      'book_shelf_info': [
        {
          'book_id': '102',
          'book_type': 0,
          'group_name': '旧组',
          'modify_time': 9,
        },
        {'book_id': '103', 'book_type': 0, 'group_id': 0, 'modify_time': 11},
        {'book_id': '106', 'book_type': 0, 'group_id': '7'},
      ],
    },
  });
  add('folder_detail', {
    'items': [
      {'book_id': '107', 'book_type': 0, 'group_name': '收藏夹'},
    ],
  });
  add('shelf_list', {
    'book_shelf_info_all': [
      {'book_id': '108', 'book_type': 0, 'group_id': 7},
    ],
  }, code: 1);

  add('shelf_info', {
    'book_shelf_info': [
      {'book_id': '101', 'book_type': 1, 'group_id': 8, 'book_name': '听书版'},
      {'book_id': '109', 'book_type': 1, 'group_id': 7, 'is_delete': true},
    ],
  });
  parser.addSource({
    'resource': 'progress_list',
    'status': 'received',
    'payload': {
      'code': 0,
      'data': [
        {'book_id': '101', 'book_type': 0, 'item_id': '998'},
        {'book_id': '101', 'book_type': 1, 'item_id': '999'},
      ],
    },
  });
  final audio = parser.shelfRecords.singleWhere((r) => r['kind'] == 'audio');
  if (audio['id'] != '101' ||
      audio['chapterId'] != null ||
      !parser.shelfRecords.any(
        (r) => r['id'] == '101' && r['chapterId'] == '998',
      )) {
    throw StateError('Listening and reading shelf records collided');
  }
  final groups = parser.shelfBookGroups;
  if (groups.length != 4 ||
      groups['audio:101'] != '空分组' ||
      groups['101'] != '看完的' ||
      groups['102'] != '在读' ||
      groups['106'] != '看完的' ||
      !parser.shelfGroupNames.contains('空分组')) {
    throw StateError('Unexpected ordinary bookshelf groups: $groups');
  }
}
