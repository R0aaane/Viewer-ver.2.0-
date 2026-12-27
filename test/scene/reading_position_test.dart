import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:pdf_viewer/app/app_theme.dart';
import 'package:pdf_viewer/database/tag_service.dart';
import 'package:pdf_viewer/models/folder.dart';
import 'package:pdf_viewer/models/mediaItem.dart';
import 'package:pdf_viewer/models/metadata_settings.dart';
import 'package:pdf_viewer/models/tag_with_id.dart';
import 'package:pdf_viewer/repository/mediaRepository.dart';
import 'package:pdf_viewer/scene/detailImage.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _item = MediaItem(
  id: 'sample',
  displayName: 'Sample.pdf',
  kind: MediaKind.pdf,
  folderRaw: 'test',
);

class _Repository extends Fake implements MediaRepository {
  _Repository(this.pageCount);

  final Future<int> Function() pageCount;
  final _picture = Uint8List.fromList(
    img.encodePng(img.Image(width: 12, height: 16)),
  );

  @override
  bool get isRemoteMode => false;
  @override
  RepositoryCapabilities get capabilities => const RepositoryCapabilities(
    canRename: false,
    canDelete: false,
    canUpload: false,
    canRecursiveSearch: false,
    canExportPdf: false,
    canOrganizeLibrary: false,
    canPickFolder: false,
    canAddLocalFolder: false,
    canImportToHost: false,
    canBatchUpload: false,
    canAssignImportTags: false,
  );
  @override
  Future<int> getPageCount(MediaItem item) => pageCount();
  @override
  Future<Uint8List> renderPageBytes(
    MediaItem item,
    int page, {
    int maxWidth = 1600,
  }) async => _picture;
  @override
  Future<Uint8List> renderStaticPageBytes(
    MediaItem item,
    int page, {
    int maxWidth = 1600,
  }) async => _picture;
  @override
  Future<ThumbPair> readThumbPair(MediaItem item, {int maxWidth = 360}) async =>
      ThumbPair(front: _picture);
  @override
  Future<FolderHandle> getAppLibraryFolder() async => FolderHandle('test');
}

class _Tags extends Fake implements TagService {
  @override
  MetadataSettings get settings => const MetadataSettings();
  @override
  bool get isRemoteMode => false;
  @override
  Future<Set<String>?> listRemoteFavoriteIds() async => null;
  @override
  Future<Map<String, int>?> listRemoteRatings() async => null;
  @override
  Future<Set<String>> favoriteLookupIdsForItem(MediaItem item) async => {
    item.id,
  };
  @override
  Future<List<TagWithId>> listTagsForItem(
    String itemId, {
    MediaItem? item,
  }) async => [];
}

class _Loopback extends HttpOverrides {
  _Loopback(this.port);
  final int port;
  @override
  HttpClient createHttpClient(SecurityContext? context) =>
      super.createHttpClient(context)
        ..connectionFactory = (_, _, _) =>
            Socket.startConnect('127.0.0.1', port);
}

/// Opens the reader on a host that remembers page 3 of 12, and returns what
/// the reader saved there.
Future<List<Map<String, dynamic>>> _saves(
  WidgetTester tester,
  Future<int> Function() pageCount, {
  bool bookmark = false,
}) async {
  SharedPreferences.setMockInitialValues({
    'prefs.app.mode': AppMode.client.index,
    'prefs.client.apiBaseUrl': 'http://fixture.invalid',
  });
  final saves = <Map<String, dynamic>>[];
  var reads = 0;
  final server = (await tester.runAsync(
    () => HttpServer.bind('127.0.0.1', 0),
  ))!;
  final previous = HttpOverrides.current;
  HttpOverrides.global = _Loopback(server.port);
  server.listen((request) async {
    final entry = <String, dynamic>{
      'mediaId': 'sample',
      'currentPage': 3,
      'totalPages': 12,
      'progress': 0.25,
    };
    if (request.uri.path.contains('/progress/')) {
      if (request.method == 'PUT') {
        final body =
            jsonDecode(await utf8.decoder.bind(request).join())
                as Map<String, dynamic>;
        saves.add(body);
        entry.addAll(body);
      } else {
        reads++;
      }
    } else {
      request.response.statusCode = 404;
    }
    request.response.headers.contentType = ContentType.json;
    request.response.write(jsonEncode(entry));
    await request.response.close();
  });
  Future<void> settle() async {
    for (var i = 0; i < 12; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 30)),
      );
      await tester.pump(const Duration(milliseconds: 100));
    }
  }

  await tester.pumpWidget(
    MaterialApp(
      theme: buildAppTheme(),
      home: ImageDetailPage(
        repo: _Repository(pageCount),
        tagService: _Tags(),
        items: const [_item],
        initialIndex: 0,
      ),
    ),
  );
  await settle();
  expect(reads, greaterThan(0), reason: 'the saved position must be read');
  if (bookmark) {
    await tester.tap(find.byTooltip('しおりを挟む'));
    await settle();
  }
  // Going to the background and closing both save the position.
  tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
  await settle();
  tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
  await tester.pumpWidget(const SizedBox());
  await settle();
  await tester.pump(const Duration(seconds: 30));
  HttpOverrides.global = previous;
  await tester.runAsync(() => server.close(force: true));
  return saves;
}

void main() {
  Future<int> failsAtOnce() async => throw StateError('no page count');
  Future<int> failsLater() => Future<int>.delayed(
    const Duration(milliseconds: 700),
    () => throw StateError('no page count'),
  );

  for (final (name, pageCount) in [
    ('before', failsAtOnce),
    ('after', failsLater),
  ]) {
    testWidgets('an unreadable page count, found $name the saved position, '
        'does not replace it', (tester) async {
      expect(await _saves(tester, pageCount), isEmpty);
    });

    testWidgets('a bookmark set then ($name) keeps the saved position', (
      tester,
    ) async {
      final saves = await _saves(tester, pageCount, bookmark: true);
      expect(saves, hasLength(1));
      expect(saves.single, containsPair('isBookmarked', true));
      expect(saves.single, containsPair('currentPage', 3));
      expect(saves.single, containsPair('totalPages', 12));
    });
  }

  testWidgets('the position is saved when the page count is known', (
    tester,
  ) async {
    final saves = await _saves(tester, () async => 12);
    expect(saves, isNotEmpty);
    for (final save in saves) {
      expect(save, containsPair('currentPage', 3));
      expect(save, containsPair('totalPages', 12));
    }
  });
}
