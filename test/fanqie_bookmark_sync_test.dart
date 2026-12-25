import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/services/api_client.dart';
import 'package:fqapp/services/fanqie_account_service.dart';
import 'package:fqapp/services/fanqie_library_capture_service.dart';
import 'package:fqapp/services/reader_bookmark_store.dart';
import 'package:hive_ce/hive.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _Collector extends FanqieLibraryCaptureService {
  @override
  Future<String?> session() async => 'sessionid=test';
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final remote = <Map<String, dynamic>>[];
  final uploads = <List<dynamic>>[];
  int? failOffset;
  late Directory dir;

  Future<http.Response> handle(http.Request request) async {
    final body = jsonDecode(request.body) as Map<String, dynamic>;
    final offset = body['offset'] as int? ?? 0;
    var code = 0;
    Object? data;
    if (body['resource'] == 'bookmark_sync') {
      uploads.add(body['add_bookmark_data'] as List<dynamic>);
    } else if (offset == failOffset) {
      code = 1;
    } else {
      data = {'bookmark_data': remote.skip(offset).take(50).toList()};
    }
    return http.Response(
      jsonEncode({
        'code': 0,
        'upstream_status': 200,
        'payload': {'code': code, 'data': data},
      }),
      200,
      headers: {'content-type': 'application/json; charset=utf-8'},
    );
  }

  setUpAll(() {
    http.runWithClient(() => ApiClient.instance, () => MockClient(handle));
  });

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    dir = Directory.systemTemp.createTempSync('fqapp-bookmark-sync-');
    Hive.init(dir.path);
    ReaderBookmarkStore.hiveReady = true;
    await ReaderBookmarkStore.instance.warmUp();
    remote.clear();
    uploads.clear();
    failOffset = null;
  });

  tearDown(() async {
    ReaderBookmarkStore.hiveReady = false;
    await Hive.close();
    await dir.delete(recursive: true);
  });

  Future<void> addLocal(int offset) => ReaderBookmarkStore.instance.add(
    ReaderBookmark(
      bookId: '1',
      chapterId: '2',
      title: '书签',
      text: '正文',
      sourceOffset: offset,
      createdAt: 1,
    ),
  );

  FanqieAccountService service() =>
      FanqieAccountService(collector: _Collector(), availableOverride: true);

  test(
    'bookmarks beyond the first cloud page are not uploaded again',
    () async {
      for (var i = 0; i < 70; i++) {
        remote.add({'item_id': '2', 'line_pos': i, 'modify_time': 1});
      }
      await addLocal(60);

      expect(await service().syncBookBookmarks('1'), 69);
      expect(uploads, isEmpty);
    },
  );

  test('large uploads are split below the endpoint limit', () async {
    for (var i = 0; i < 55; i++) {
      await addLocal(i);
    }

    await service().syncBookBookmarks('1');

    expect(uploads.every((batch) => batch.length <= 50), isTrue);
    expect(uploads.expand((batch) => batch), hasLength(55));
  });

  test('a failed page uploads nothing', () async {
    for (var i = 0; i < 70; i++) {
      remote.add({'item_id': '2', 'line_pos': i, 'modify_time': 1});
    }
    failOffset = 50;
    await addLocal(60);

    await expectLater(service().syncBookBookmarks('1'), throwsStateError);
    expect(uploads, isEmpty);
  });
}
