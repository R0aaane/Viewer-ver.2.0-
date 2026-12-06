import 'dart:convert';
import 'dart:math';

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
  });

  final String key;
  final String mediaId;
  final String folder;
  final String sourceTitle;
  final String title;
  final int firstPage;
  final int lastPage;
  final String? sourcePath;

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
  });

  Future<void> remove(PdfRangeBookmark bookmark);
}

class LocalPdfRangeBookmarkStore implements PdfRangeBookmarkStore {
  const LocalPdfRangeBookmarkStore();

  static const _prefix = 'pdfRangeBookmarks.v1.local.';

  @override
  Future<List<PdfRangeBookmark>> list() async {
    final prefs = await SharedPreferences.getInstance();
    final keys =
        prefs.getKeys().where((key) => key.startsWith(_prefix)).toList()
          ..sort((left, right) => right.compareTo(left));
    return [
      for (final key in keys)
        ?_decode(key, prefs.get(key)),
    ];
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
    final prefs = await SharedPreferences.getInstance();
    final saved = await prefs.setString(
      key,
      jsonEncode({
        'mediaId': mediaId,
        'folder': folder,
        'sourceTitle': sourceTitle,
        'title': trimmedTitle,
        'firstPage': firstPage,
        'lastPage': lastPage,
      }),
    );
    if (!saved) throw StateError('Bookmark save failed');
  }

  @override
  Future<void> remove(PdfRangeBookmark bookmark) async {
    final prefs = await SharedPreferences.getInstance();
    if (!await prefs.remove(bookmark.key)) {
      throw StateError('Bookmark removal failed');
    }
  }
}

class RemotePdfRangeBookmarkStore implements PdfRangeBookmarkStore {
  const RemotePdfRangeBookmarkStore({
    required this.getJson,
    required this.postJson,
    required this.deleteJson,
  });

  final Future<dynamic> Function(String path) getJson;
  final Future<dynamic> Function(String path, Map<String, dynamic> data)
  postJson;
  final Future<dynamic> Function(String path) deleteJson;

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
            'media': {
              'mediaId': final String mediaId,
              'folderRaw': final String folder,
              'displayName': final String sourceTitle,
              'fullPath': final String sourcePath,
            },
          })
            PdfRangeBookmark(
              key: key,
              mediaId: mediaId,
              folder: folder,
              sourceTitle: sourceTitle,
              firstPage: firstPage,
              lastPage: lastPage,
              title: title,
              sourcePath: sourcePath,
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
  Future<void> remove(PdfRangeBookmark bookmark) async {
    await deleteJson('$_path/${Uri.encodeComponent(bookmark.key)}');
  }
}
