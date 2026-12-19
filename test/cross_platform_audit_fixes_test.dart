import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/services/audio_download_store.dart';
import 'package:fqapp/services/backend_service.dart';

void main() {
  group('CachedAudioChapter.toSource', () {
    test('produces a valid file URI on the current platform', () {
      final path = Platform.isWindows
          ? r'C:\Users\tester\AppData\Local\fqapp\audio\chapter 1.m4a'
          : '/tmp/fqapp/audio/chapter 1.m4a';
      final chapter = CachedAudioChapter(
        bookId: 'book-1',
        itemId: 'item-1',
        toneId: 'tone-1',
        title: 'Chapter 1',
        index: 0,
        keyHex: 'aa',
        bytes: 1024,
        filePath: path,
        cachedAt: 1,
      );
      final source = chapter.toSource();
      final uri = Uri.parse(source.url);
      expect(uri.scheme, 'file');
      expect(uri.toFilePath(), path);
      expect(source.itemId, 'item-1');
      expect(source.toneId, 'tone-1');
      expect(source.keyHex, 'aa');
    });

    test('encodes Windows drive paths instead of using an authority', () {
      expect(
        cachedAudioFileUrl(
          r'C:\Users\tester\AppData\Local\fqapp\audio\chapter 1.m4a',
          onWindows: true,
        ),
        'file:///C:/Users/tester/AppData/Local/fqapp/audio/chapter%201.m4a',
      );
    });

    test('keeps POSIX paths on the existing file URL form', () {
      expect(
        cachedAudioFileUrl('/tmp/fqapp/audio/chapter 1.m4a', onWindows: false),
        'file:///tmp/fqapp/audio/chapter 1.m4a',
      );
    });
  });

  group('loadsNetworkProxyPreferences', () {
    test('loads persisted proxy routing on every desktop platform', () {
      expect(
        loadsNetworkProxyPreferences(
          isWindows: true,
          isLinux: false,
          isMacOS: false,
        ),
        isTrue,
      );
      expect(
        loadsNetworkProxyPreferences(
          isWindows: false,
          isLinux: true,
          isMacOS: false,
        ),
        isTrue,
      );
      expect(
        loadsNetworkProxyPreferences(
          isWindows: false,
          isLinux: false,
          isMacOS: true,
        ),
        isTrue,
      );
    });

    test('leaves mobile and other platforms on the default route', () {
      expect(
        loadsNetworkProxyPreferences(
          isWindows: false,
          isLinux: false,
          isMacOS: false,
        ),
        isFalse,
      );
    });
  });
}
