import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:shared_preferences/shared_preferences.dart';

class PdfRangeBookmark {
  const PdfRangeBookmark({
    required this.key,
    required this.mediaId,
    required this.folder,
    required this.sourceTitle,
    required this.title,
    required this.firstPage,
    required this.lastPage,
    this.sourcePath,
    this.hasCopy = false,
    this.sourceAvailable = true,
  });

  final String key;
  final String mediaId;
  final String folder;
  final String sourceTitle;
  final String title;
  final int firstPage;
  final int lastPage;
  final String? sourcePath;
  final bool hasCopy;
  final bool sourceAvailable;

  String get pageLabel =>
      firstPage == lastPage ? '$firstPageページ' : '$firstPage〜$lastPageページ';
}

abstract interface class PdfRangeBookmarkStore {
  Future<List<PdfRangeBookmark>> list();

  Future<void> save({
    required String mediaId,
    required String folder,
    required String sourceTitle,
    required String title,
    required int firstPage,
    required int lastPage,
    Future<Uint8List> Function()? readSource,
  });

  Future<Uint8List> readPdf(
    PdfRangeBookmark bookmark, {
    Future<Uint8List> Function()? readSource,
  });

  Future<Uint8List?> readThumbnail(PdfRangeBookmark bookmark);

  Future<void> remove(PdfRangeBookmark bookmark);
}

abstract interface class LocalBookmarkFiles {
  Future<Uint8List?> read(String key);
  Future<Uint8List> copy(String key, Uint8List source, int first, int last);
  Future<void> remove(String key);
}

class LocalPdfRangeBookmarkStore implements PdfRangeBookmarkStore {
  const LocalPdfRangeBookmarkStore(this.files);

  final LocalBookmarkFiles files;

  static const _prefix = 'pdfRangeBookmarks.v1.local.';

  @override
  Future<List<PdfRangeBookmark>> list() async {
    final prefs = await SharedPreferences.getInstance();
    final keys =
        prefs.getKeys().where((key) => key.startsWith(_prefix)).toList()
          ..sort((left, right) => right.compareTo(left));
    return [for (final key in keys) ?_decode(key, prefs.get(key))];
  }

  PdfRangeBookmark? _decode(String key, Object? value) {
    if (value is! String) return null;
    try {
      final data = jsonDecode(value);
      if (data
          case {
            'mediaId': final String mediaId,
            'folder': final String folder,
            'sourceTitle': final String sourceTitle,
            'title': final String title,
            'firstPage': final int firstPage,
            'lastPage': final int lastPage,
          }
          when mediaId.isNotEmpty &&
              title.isNotEmpty &&
              firstPage > 0 &&
              lastPage >= firstPage) {
        return PdfRangeBookmark(
          key: key,
          mediaId: mediaId,
          folder: folder,
          sourceTitle: sourceTitle,
          title: title,
          firstPage: firstPage,
          lastPage: lastPage,
          hasCopy: data['hasCopy'] == true,
        );
      }
    } on FormatException {
      return null;
    }
    return null;
  }

  @override
  Future<void> save({
    required String mediaId,
    required String folder,
    required String sourceTitle,
    required String title,
    required int firstPage,
    required int lastPage,
    Future<Uint8List> Function()? readSource,
  }) async {
    final trimmedTitle = title.trim();
    if (trimmedTitle.isEmpty ||
        mediaId.isEmpty ||
        firstPage < 1 ||
        lastPage < firstPage) {
      throw ArgumentError('Invalid PDF range bookmark');
    }
    final key =
        '$_prefix${DateTime.now().microsecondsSinceEpoch}.'
        '${Random.secure().nextInt(1 << 30)}';
    if (readSource == null) throw StateError('Source PDF is missing');
    await files.copy(key, await readSource(), firstPage, lastPage);
    final prefs = await SharedPreferences.getInstance();
    try {
      final saved = await prefs.setString(
        key,
        jsonEncode({
          'mediaId': mediaId,
          'folder': folder,
          'sourceTitle': sourceTitle,
          'title': trimmedTitle,
          'firstPage': firstPage,
          'lastPage': lastPage,
          'hasCopy': true,
        }),
      );
      if (!saved) throw StateError('Bookmark save failed');
    } catch (_) {
      await files.remove(key);
      rethrow;
    }
  }

  @override
  Future<Uint8List> readPdf(
    PdfRangeBookmark bookmark, {
    Future<Uint8List> Function()? readSource,
  }) async {
    final existing = await files.read(bookmark.key);
    if (existing != null) return existing;
    if (bookmark.hasCopy || readSource == null) {
      throw StateError('Bookmark PDF is missing');
    }
    final copy = await files.copy(
      bookmark.key,
      await readSource(),
      bookmark.firstPage,
      bookmark.lastPage,
    );
    final prefs = await SharedPreferences.getInstance();
    final current = prefs.getString(bookmark.key);
    if (current != null) {
      final data = jsonDecode(current) as Map<String, dynamic>;
      await prefs.setString(
        bookmark.key,
        jsonEncode({...data, 'hasCopy': true}),
      );
    }
    return copy;
  }

  @override
  Future<Uint8List?> readThumbnail(PdfRangeBookmark bookmark) async => null;

  @override
  Future<void> remove(PdfRangeBookmark bookmark) async {
    final prefs = await SharedPreferences.getInstance();
    if (!await prefs.remove(bookmark.key)) {
      throw StateError('Bookmark removal failed');
    }
    await files.remove(bookmark.key);
  }
}

class RemotePdfRangeBookmarkStore implements PdfRangeBookmarkStore {
  const RemotePdfRangeBookmarkStore({
    required this.getJson,
    required this.postJson,
    required this.deleteJson,
    required this.getBytes,
  });

  final Future<dynamic> Function(String path) getJson;
  final Future<dynamic> Function(String path, Map<String, dynamic> data)
  postJson;
  final Future<dynamic> Function(String path) deleteJson;
  final Future<Uint8List> Function(String path) getBytes;

  static const _path = '/pdf-range-bookmarks';

  @override
  Future<List<PdfRangeBookmark>> list() async {
    final response = await getJson(_path);
    if (response case {'items': final List items}) {
      return [
        for (final item in items)
          if (item case {
            'id': final String key,
            'title': final String title,
            'firstPage': final int firstPage,
            'lastPage': final int lastPage,
          })
            PdfRangeBookmark(
              key: key,
              mediaId: item['media']?['mediaId'] as String? ?? '',
              folder: item['media']?['folderRaw'] as String? ?? '',
              sourceTitle:
                  item['media']?['displayName'] as String? ??
                  item['sourceTitle'] as String? ??
                  '',
              firstPage: firstPage,
              lastPage: lastPage,
              title: title,
              sourcePath: item['media']?['fullPath'] as String?,
              hasCopy: item['hasCopy'] == true,
              sourceAvailable: item['media'] != null,
            ),
      ];
    }
    throw const FormatException('Invalid PDF range bookmark list');
  }

  @override
  Future<void> save({
    required String mediaId,
    required String folder,
    required String sourceTitle,
    required String title,
    required int firstPage,
    required int lastPage,
    Future<Uint8List> Function()? readSource,
  }) async {
    await postJson(_path, {
      'mediaId': mediaId,
      'identity': {
        'aliases': [mediaId],
      },
      'title': title.trim(),
      'firstPage': firstPage,
      'lastPage': lastPage,
    });
  }

  @override
  Future<Uint8List> readPdf(
    PdfRangeBookmark bookmark, {
    Future<Uint8List> Function()? readSource,
  }) => getBytes('$_path/${Uri.encodeComponent(bookmark.key)}/pdf');

  @override
  Future<Uint8List?> readThumbnail(PdfRangeBookmark bookmark) async =>
      bookmark.hasCopy
      ? getBytes('$_path/${Uri.encodeComponent(bookmark.key)}/thumbnail')
      : null;

  @override
  Future<void> remove(PdfRangeBookmark bookmark) async {
    await deleteJson('$_path/${Uri.encodeComponent(bookmark.key)}');
  }
}
