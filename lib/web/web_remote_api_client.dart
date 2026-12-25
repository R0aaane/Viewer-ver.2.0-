// ignore_for_file: avoid_web_libraries_in_flutter

import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:html' as html;
import 'dart:js_interop';
import 'dart:typed_data';

import 'package:flutter/foundation.dart';

import 'package:pdfx/pdfx.dart';

import '../repository/mediaRepository.dart';
import '../models/tag.dart';
import '../models/reading_progress.dart';
import '../models/pdf_page_edit.dart';
import '../services/pdf_range_bookmark_store.dart';
import 'pdfjs_safety.dart';
import 'pdfjs_runtime_config.dart';
import 'web_url_import_tracker.dart';

const String _pdfJsScriptId = 'pdfjs-runtime-loader';

Future<void>? _pdfJsLoadFuture;

@JS('pdfjsLib')
external _PdfJsLib? get _pdfJsLib;
@JS('pdfjsLib')
external set _pdfJsLib(_PdfJsLib? value);

extension type _PdfJsLib(JSObject _) implements JSObject {
  @JS('getDocument')
  external JSAny? get getDocumentMethod;

  @JS('GlobalWorkerOptions')
  external _PdfJsGlobalWorkerOptions? get globalWorkerOptions;
}

extension type _PdfJsGlobalWorkerOptions(JSObject _) implements JSObject {
  external String? get workerSrc;
  external set workerSrc(String? value);
}

_PdfJsLib? _pdfJsLibObject() => _pdfJsLib;

bool _pdfJsHasGetDocument(_PdfJsLib? lib) => lib?.getDocumentMethod != null;

void _configurePdfJsWorkerSource(_PdfJsLib? lib) {
  if (lib != null && _pdfJsHasGetDocument(lib)) {
    _pdfJsLib = _PdfJsLib(securePdfJsLibrary(lib));
  }
  final options = lib?.globalWorkerOptions;
  if (options == null) {
    return;
  }

  final currentText = options.workerSrc?.trim() ?? '';
  if (currentText.isEmpty) {
    options.workerSrc = pdfJsWorkerUrl;
  }
}

Future<void> _ensurePdfJsReady() async {
  final existing = _pdfJsLibObject();
  if (_pdfJsHasGetDocument(existing)) {
    _configurePdfJsWorkerSource(existing);
    return;
  }

  final inFlight = _pdfJsLoadFuture;
  if (inFlight != null) {
    await inFlight;
    return;
  }

  final future = _loadPdfJsScript();
  _pdfJsLoadFuture = future;
  try {
    await future;
  } catch (_) {
    _pdfJsLoadFuture = null;
    rethrow;
  }
}

Future<void> _loadPdfJsScript() async {
  final alreadyLoaded = _pdfJsLibObject();
  if (_pdfJsHasGetDocument(alreadyLoaded)) {
    _configurePdfJsWorkerSource(alreadyLoaded);
    return;
  }

  final completer = Completer<void>();
  StreamSubscription<html.Event>? loadSubscription;
  StreamSubscription<html.Event>? errorSubscription;

  void finishSuccessfully() {
    if (completer.isCompleted) {
      return;
    }
    final lib = _pdfJsLibObject();
    if (!_pdfJsHasGetDocument(lib)) {
      completer.completeError(
        const WebRemoteException('PDF.js は読み込まれましたが初期化に失敗しました'),
      );
      return;
    }
    _configurePdfJsWorkerSource(lib);
    completer.complete();
  }

  void finishWithError(Object error) {
    if (completer.isCompleted) {
      return;
    }
    completer.completeError(error);
  }

  try {
    final existingElement = html.document.getElementById(_pdfJsScriptId);
    final script =
        existingElement is html.ScriptElement
              ? existingElement
              : html.ScriptElement()
          ..id = _pdfJsScriptId
          ..type = 'module'
          ..async = true
          ..defer = true
          ..crossOrigin = 'anonymous'
          ..src = pdfJsLibraryUrl;

    loadSubscription = script.onLoad.listen((_) {
      finishSuccessfully();
    });
    errorSubscription = script.onError.listen((_) {
      finishWithError(const WebRemoteException('PDF.js の読み込みに失敗しました'));
    });

    if (existingElement == null) {
      final root = html.document.head ?? html.document.body;
      if (root == null) {
        finishWithError(
          const WebRemoteException('PDF.js を追加する DOM を取得できませんでした'),
        );
      } else {
        root.append(script);
      }
    }

    // If another part of the page finished loading PDF.js before the listeners
    // were attached, complete immediately.
    if (_pdfJsHasGetDocument(_pdfJsLibObject())) {
      finishSuccessfully();
    }

    await completer.future.timeout(
      const Duration(seconds: 20),
      onTimeout: () =>
          throw const WebRemoteException('PDF.js の読み込みがタイムアウトしました'),
    );
  } finally {
    await loadSubscription?.cancel();
    await errorSubscription?.cancel();
  }
}

class WebRemoteException implements Exception {
  final String message;
  final int? statusCode;
  final bool isThumbnailPlaceholder;

  const WebRemoteException(
    this.message, {
    this.statusCode,
    this.isThumbnailPlaceholder = false,
  });

  @override
  String toString() => message;
}

class WebRemoteFolder {
  final String raw;
  final String displayName;
  final DateTime? lastScannedAt;

  const WebRemoteFolder({
    required this.raw,
    required this.displayName,
    this.lastScannedAt,
  });
}

class WebRemoteMediaStats {
  final DateTime addedAt;
  final DateTime? lastViewedAt;
  final int viewCount;

  const WebRemoteMediaStats({
    required this.addedAt,
    required this.lastViewedAt,
    required this.viewCount,
  });
}

class WebRemoteMediaActivityEntry {
  final String mediaId;
  final String folderRaw;
  final DateTime viewedAt;
  final int? lastPage;

  const WebRemoteMediaActivityEntry({
    required this.mediaId,
    required this.folderRaw,
    required this.viewedAt,
    required this.lastPage,
  });
}

class WebRemoteEntry {
  final String entryId;
  final String displayName;
  final String folderRaw;
  final String kind;
  final String? mediaId;
  final String? fullPath;
  final int? sizeBytes;
  final DateTime? modifiedAt;
  final WebRemoteMediaStats? stats;

  const WebRemoteEntry({
    required this.entryId,
    required this.displayName,
    required this.folderRaw,
    required this.kind,
    required this.mediaId,
    required this.fullPath,
    required this.sizeBytes,
    required this.modifiedAt,
    required this.stats,
  });

  bool get isFolder => kind == 'folder';
  bool get isPdf => kind == 'pdf';
  bool get isImage => kind == 'image';

  String? get resolvedMediaId {
    final value = mediaId?.trim();
    return value == null || value.isEmpty ? null : value;
  }

  bool get hasMediaId => resolvedMediaId != null;

  String get stableId {
    final path = fullPath?.trim();
    final mediaId = resolvedMediaId;
    if (mediaId != null) return mediaId;
    if (path != null && path.isNotEmpty) return path;
    return entryId.trim();
  }

  WebRemoteEntry copyWith({
    String? entryId,
    String? displayName,
    String? folderRaw,
    String? kind,
    String? mediaId,
    String? fullPath,
    int? sizeBytes,
    DateTime? modifiedAt,
    WebRemoteMediaStats? stats,
  }) {
    return WebRemoteEntry(
      entryId: entryId ?? this.entryId,
      displayName: displayName ?? this.displayName,
      folderRaw: folderRaw ?? this.folderRaw,
      kind: kind ?? this.kind,
      mediaId: mediaId ?? this.mediaId,
      fullPath: fullPath ?? this.fullPath,
      sizeBytes: sizeBytes ?? this.sizeBytes,
      modifiedAt: modifiedAt ?? this.modifiedAt,
      stats: stats ?? this.stats,
    );
  }
}

class WebRemoteTagRecord {
  final String tagId;
  final Tag tag;

  const WebRemoteTagRecord({required this.tagId, required this.tag});
}

class WebRemoteMediaMeta {
  final String mediaId;
  final String displayName;
  final String kind;
  final String? mimeType;
  final int? sizeBytes;
  final DateTime? modifiedAt;
  final String? etag;
  final bool supportsRange;
  final int? pageCount;
  final WebRemoteMediaStats? stats;

  const WebRemoteMediaMeta({
    required this.mediaId,
    required this.displayName,
    required this.kind,
    required this.mimeType,
    required this.sizeBytes,
    required this.modifiedAt,
    required this.etag,
    required this.supportsRange,
    required this.pageCount,
    required this.stats,
  });
}

class WebRemotePdfPageCountInfo {
  final int count;
  final bool isReliable;

  const WebRemotePdfPageCountInfo({
    required this.count,
    required this.isReliable,
  });
}

class WebRemoteOrganizeResult {
  final Map<String, String> moved;
  final int movedCount;
  final int rescannedCount;

  const WebRemoteOrganizeResult({
    required this.moved,
    required this.movedCount,
    required this.rescannedCount,
  });
}

class WebRemoteUrlImportResult {
  final int importedCount;
  final int skippedCount;
  final int failedCount;
  final int taggedCount;
  final int organizedCount;
  final int rescannedCount;
  final List<String> logLines;
  final String? targetCollection;

  const WebRemoteUrlImportResult({
    required this.importedCount,
    required this.skippedCount,
    required this.failedCount,
    this.taggedCount = 0,
    this.organizedCount = 0,
    this.rescannedCount = 0,
    this.logLines = const <String>[],
    this.targetCollection,
  });

  bool get hasChanges => importedCount > 0 || organizedCount > 0;

  String? get failureSummary {
    for (final line in logLines.reversed) {
      final lower = line.toLowerCase();
      if (lower.contains('kemono data servers are unreachable')) {
        return 'Kemono の画像配信サーバーに接続できませんでした。VPN / プロキシ / ネットワーク設定を確認してください。';
      }
      if (lower.contains('[error]') || lower.contains('[stderr]')) {
        return line;
      }
    }
    for (final line in logLines.reversed) {
      final trimmed = line.trim();
      if (trimmed.isNotEmpty) {
        return trimmed;
      }
    }
    return null;
  }
}

class WebHitomiSearchResult {
  final int galleryId;
  final String title;
  final String? type;
  final String? language;
  final String? date;
  final List<String> artists;
  final List<String> groups;
  final List<String> series;
  final List<String> characters;
  final List<String> tags;
  final String galleryUrl;
  final String? thumbnailUrl;
  final List<String> thumbnailUrls;

  const WebHitomiSearchResult({
    required this.galleryId,
    required this.title,
    this.type,
    this.language,
    this.date,
    this.artists = const <String>[],
    this.groups = const <String>[],
    this.series = const <String>[],
    this.characters = const <String>[],
    this.tags = const <String>[],
    required this.galleryUrl,
    this.thumbnailUrl,
    this.thumbnailUrls = const <String>[],
  });
}

/// One page of the PDF list, sorted and filtered by the host.
class WebLibraryPage {
  final List<WebRemoteEntry> entries;
  final int total;
  final int offset;

  /// The requested selection, as far as it is still anywhere in the list.
  final List<WebRemoteEntry> selected;
  final Set<String> seriesNames;

  const WebLibraryPage({
    required this.entries,
    required this.total,
    required this.offset,
    required this.selected,
    required this.seriesNames,
  });
}

/// Library totals and every PDF that can appear on a home shelf.
class WebLibraryHome {
  final List<WebRemoteEntry> entries;
  final int total;
  final int unreadCount;
  final int recentCount;
  final Set<String> seriesNames;

  const WebLibraryHome({
    required this.entries,
    required this.total,
    required this.unreadCount,
    required this.recentCount,
    required this.seriesNames,
  });
}

class WebSearchQuery {
  final String raw;
  final String? q;
  final String? artist;
  final String? series;
  final String? character;
  final String? mediaType;
  final String? name;
  final bool untagged;

  const WebSearchQuery({
    required this.raw,
    this.q,
    this.artist,
    this.series,
    this.character,
    this.mediaType,
    this.name,
    this.untagged = false,
  });
}

class WebSearchParser {
  static WebSearchQuery parse(String rawQuery) {
    final trimmed = rawQuery.trim();
    if (trimmed.isEmpty) {
      return const WebSearchQuery(raw: '');
    }

    String? q;
    String? artist;
    String? series;
    String? character;
    String? mediaType;
    String? name;
    var untagged = false;
    final freeTokens = <String>[];

    for (final token in _tokenize(trimmed)) {
      final colonIndex = token.indexOf(':');
      if (colonIndex <= 0) {
        final normalized = token.trim();
        if (normalized.toLowerCase() == 'untagged') {
          untagged = true;
        } else if (normalized.startsWith('#')) {
          final tagName = normalized.substring(1).trim();
          if (tagName.isNotEmpty) {
            freeTokens.add(tagName);
          }
        } else if (normalized.isNotEmpty) {
          freeTokens.add(_unquote(normalized));
        }
        continue;
      }

      final key = token.substring(0, colonIndex).trim().toLowerCase();
      final value = _unquote(token.substring(colonIndex + 1).trim());
      if (value.isEmpty) {
        continue;
      }

      switch (key) {
        case 'artist':
          artist = _appendValue(artist, value);
          break;
        case 'series':
          series = _appendValue(series, value);
          break;
        case 'character':
          character = _appendValue(character, value);
          break;
        case 'name':
          name = _appendValue(name, value);
          break;
        case 'type':
        case 'kind':
        case 'mediatype':
          mediaType = _normalizeMediaType(value);
          break;
        default:
          freeTokens.add(_unquote(token));
          break;
      }
    }

    if (freeTokens.isNotEmpty) {
      q = freeTokens.join(' ');
    }

    return WebSearchQuery(
      raw: trimmed,
      q: q,
      artist: artist,
      series: series,
      character: character,
      mediaType: mediaType,
      name: name,
      untagged: untagged,
    );
  }

  static String formatTagQuery(Tag tag) {
    final value = _quoteIfNeeded(tag.name.trim());
    switch (tag.category) {
      case TagCategory.artist:
        return 'artist:$value';
      case TagCategory.series:
        return 'series:$value';
      case TagCategory.mediaType:
        return 'type:$value';
      case TagCategory.character:
        return 'character:$value';
      case TagCategory.free:
        return '#${tag.name.trim()}';
    }
  }

  static String _appendValue(String? current, String value) {
    if (current == null || current.isEmpty) {
      return value;
    }
    return '$current $value';
  }

  static List<String> _tokenize(String input) {
    final tokens = <String>[];
    var buffer = StringBuffer();
    String? quote;

    for (final rune in input.runes) {
      final char = String.fromCharCode(rune);
      if (quote != null) {
        buffer.write(char);
        if (char == quote) {
          quote = null;
        }
        continue;
      }

      if (char == '"' || char == "'") {
        quote = char;
        buffer.write(char);
        continue;
      }

      if (char.trim().isEmpty) {
        if (buffer.isNotEmpty) {
          tokens.add(buffer.toString());
          buffer = StringBuffer();
        }
        continue;
      }

      buffer.write(char);
    }

    if (buffer.isNotEmpty) {
      tokens.add(buffer.toString());
    }

    return tokens;
  }

  static String _unquote(String value) {
    final trimmed = value.trim();
    if (trimmed.length >= 2 &&
        ((trimmed.startsWith('"') && trimmed.endsWith('"')) ||
            (trimmed.startsWith("'") && trimmed.endsWith("'")))) {
      return trimmed.substring(1, trimmed.length - 1).replaceAll(r'\"', '"');
    }
    return trimmed;
  }

  static String _quoteIfNeeded(String value) {
    final trimmed = value.trim();
    if (trimmed.isEmpty) {
      return '""';
    }
    if (!RegExp(r'[\s:#"]').hasMatch(trimmed)) {
      return trimmed;
    }
    return '"${trimmed.replaceAll('"', r'\"')}"';
  }

  static String? _normalizeMediaType(String raw) {
    switch (raw.trim().toLowerCase()) {
      case 'image':
      case 'images':
        return 'image';
      case 'pdf':
        return 'pdf';
      default:
        return null;
    }
  }
}

class WebRemoteApiClient implements PdfPageEditorClient {
  final ValueNotifier<int> pdfChanges = ValueNotifier(0);
  final Map<String, String> _pdfEditRevisions = {};

  String? pdfEditRevision(String mediaId) => _pdfEditRevisions[mediaId];

  Future<Map<String, dynamic>> fetchPdfEditInfo(String mediaId) async {
    final result = await _getJson('/media/${Uri.encodeComponent(mediaId)}/pdf-edit');
    if (result is! Map<String, dynamic>) {
      throw const WebRemoteException('PDF編集情報の形式が不正です');
    }
    return result;
  }

  Future<Map<String, dynamic>> savePdfPages(String mediaId, String revision, List<Map<String, int>> pages) async {
    return _changePdf(mediaId, '/pdf-edit', {'revision': revision, 'pages': pages});
  }

  Future<Map<String, dynamic>> restorePdfBackup(String mediaId, String revision, String backupId) async {
    return _changePdf(mediaId, '/pdf-edit/restore', {'revision': revision, 'backupId': backupId});
  }

  Future<Map<String, dynamic>> _changePdf(String mediaId, String path, Map<String, dynamic> payload) async {
    final result = await _postJson('/media/${Uri.encodeComponent(mediaId)}$path', payload);
    if (result is! Map<String, dynamic> || result['revision'] is! String) {
      throw const WebRemoteException('PDF編集結果の形式が不正です');
    }
    clearCaches();
    _pdfEditRevisions[mediaId] = result['revision'] as String;
    pdfChanges.value++;
    return result;
  }

  final String baseUrl;
  final String? authToken;
  final String? appVersion;
  final Duration timeout;
  final Duration actionTimeout;
  Future<List<WebRemoteFolder>>? _foldersFuture;
  int _tagCacheVersion = 0;
  final Map<String, Future<List<WebRemoteEntry>>> _folderChildrenCache =
      <String, Future<List<WebRemoteEntry>>>{};
  final Map<String, Future<List<WebRemoteEntry>>> _searchCache =
      <String, Future<List<WebRemoteEntry>>>{};
  final Map<String, Future<List<Tag>>> _itemTagsCache =
      <String, Future<List<Tag>>>{};
  final Map<String, Future<List<WebRemoteTagRecord>>> _itemTagRecordsCache =
      <String, Future<List<WebRemoteTagRecord>>>{};
  final Map<String, Future<WebRemoteMediaMeta>> _mediaMetaCache =
      <String, Future<WebRemoteMediaMeta>>{};
  final Map<String, Future<WebRemotePdfPageCountInfo>> _pdfPageCountCache =
      <String, Future<WebRemotePdfPageCountInfo>>{};
  // Local PDF.js fallback needs the source file, but retaining every opened
  // document grows without bound in a long browser session.
  final LinkedHashMap<String, Uint8List> _pdfBytesCache =
      LinkedHashMap<String, Uint8List>();
  final Map<String, Future<Uint8List>> _pdfBytesInFlight =
      <String, Future<Uint8List>>{};
  int _pdfBytesCacheSize = 0;
  static const int _pdfBytesCacheMaxSize = 48 * 1024 * 1024;

  WebRemoteApiClient({
    required this.baseUrl,
    this.authToken,
    this.appVersion,
    this.timeout = const Duration(seconds: 20),
    this.actionTimeout = const Duration(minutes: 10),
  });

  void clearCaches() {
    _tagCacheVersion++;
    _foldersFuture = null;
    _folderChildrenCache.clear();
    _searchCache.clear();
    _itemTagsCache.clear();
    _itemTagRecordsCache.clear();
    _mediaMetaCache.clear();
    _pdfPageCountCache.clear();
    _pdfBytesCache.clear();
    _pdfBytesInFlight.clear();
    _pdfBytesCacheSize = 0;
  }

  Future<T> _memoize<T>(
    Map<String, Future<T>> cache,
    String key,
    Future<T> Function() loader,
  ) {
    final existing = cache[key];
    if (existing != null) {
      return existing;
    }
    final future = loader();
    cache[key] = future;
    unawaited(
      future.then<void>((_) {}, onError: (Object error, StackTrace stack) {
        if (identical(cache[key], future)) {
          cache.remove(key);
        }
      }),
    );
    return future;
  }

  String _cacheKey(String path, {Map<String, String>? queryParameters}) {
    final uri = Uri(
      path: path,
      queryParameters: queryParameters == null || queryParameters.isEmpty
          ? null
          : Map<String, String>.fromEntries(
              queryParameters.entries.toList()
                ..sort((left, right) => left.key.compareTo(right.key)),
            ),
    );
    return uri.toString();
  }

  bool _shouldRetryRequest(String method, WebRemoteException error) {
    if (method.toUpperCase() != 'GET') {
      return false;
    }
    final statusCode = error.statusCode;
    if (statusCode == null) {
      return true;
    }
    return statusCode == 408 ||
        statusCode == 425 ||
        statusCode == 429 ||
        statusCode == 500 ||
        statusCode == 502 ||
        statusCode == 503 ||
        statusCode == 504;
  }

  Future<T> _runGetWithRetry<T>(
    String method,
    Future<T> Function() loader,
  ) async {
    WebRemoteException? lastError;
    for (var attempt = 0; attempt < 2; attempt += 1) {
      try {
        return await loader();
      } on WebRemoteException catch (error) {
        if (attempt > 0 || !_shouldRetryRequest(method, error)) {
          rethrow;
        }
        lastError = error;
        await Future<void>.delayed(const Duration(milliseconds: 350));
      }
    }
    throw lastError ?? const WebRemoteException('サーバーへの接続に失敗しました');
  }

  Future<void> checkHealth() async {
    final json = await _getJson('/health');
    if (json is! Map<String, dynamic> || json['ok'] != true) {
      throw const WebRemoteException('サーバーの応答を確認できませんでした');
    }
  }

  Future<List<WebRemoteFolder>> listFolders({bool refresh = false}) async {
    if (refresh) {
      _foldersFuture = null;
    }
    final existing = _foldersFuture;
    if (existing != null) {
      return existing;
    }
    final future = () async {
      final json = await _getJson('/folders');
      return _unwrapItems(json)
          .whereType<Map>()
          .map(_parseFolder)
          .where((folder) => folder.raw.trim().isNotEmpty)
          .toList(growable: false);
    }();
    _foldersFuture = future;
    unawaited(
      future.then<void>((_) {}, onError: (Object error, StackTrace stack) {
        if (identical(_foldersFuture, future)) {
          _foldersFuture = null;
        }
      }),
    );
    return future;
  }

  Future<List<WebRemoteEntry>> listFolderChildren(
    String folderRaw, {
    int limit = 200,
    int offset = 0,
  }) async {
    final queryParameters = <String, String>{
      'folderRaw': folderRaw,
      'limit': '$limit',
      'offset': '$offset',
    };
    return _memoize(
      _folderChildrenCache,
      _cacheKey('/folders/children', queryParameters: queryParameters),
      () async {
        final json = await _getJson(
          '/folders/children',
          queryParameters: queryParameters,
        );
        return _unwrapItems(
          json,
        ).whereType<Map>().map(_parseEntry).toList(growable: false);
      },
    );
  }

  Future<List<WebRemoteEntry>> search(
    WebSearchQuery query, {
    String? folderRaw,
    String? kind,
    int limit = 200,
    int offset = 0,
  }) async {
    final path = query.untagged ? '/untagged' : '/search';
    final tagCacheVersion = _tagCacheVersion;
    final queryParameters = <String, String>{
      if (!query.untagged) 'includeTags': 'true',
      if (!query.untagged && kind != null) 'kind': kind,
      if (folderRaw != null && folderRaw.trim().isNotEmpty)
        'folderRaw': folderRaw,
      if (!query.untagged && query.q != null && query.q!.isNotEmpty)
        'q': query.q!,
      if (!query.untagged && query.artist != null && query.artist!.isNotEmpty)
        'artist': query.artist!,
      if (!query.untagged && query.series != null && query.series!.isNotEmpty)
        'series': query.series!,
      if (!query.untagged &&
          query.character != null &&
          query.character!.isNotEmpty)
        'character': query.character!,
      if (!query.untagged &&
          query.mediaType != null &&
          query.mediaType!.isNotEmpty)
        'mediaType': query.mediaType!,
      if (!query.untagged && query.name != null && query.name!.isNotEmpty)
        'name': query.name!,
      'limit': '$limit',
      'offset': '$offset',
    };

    return _memoize(
      _searchCache,
      _cacheKey(path, queryParameters: queryParameters),
      () async {
        final json = await _getJson(path, queryParameters: queryParameters);
        // Older hosts omit tags; retain the existing per-item fallback for them.
        if (tagCacheVersion == _tagCacheVersion) {
          _cacheItemTags(_unwrapItems(json), untagged: query.untagged);
        }
        return _unwrapItems(
          json,
        ).whereType<Map>().map(_parseEntry).toList(growable: false);
      },
    );
  }

  void _cacheItemTags(List<dynamic> rows, {bool untagged = false}) {
    for (final row in rows.whereType<Map>()) {
      final mediaId = row['mediaId']?.toString();
      final tags = untagged ? const [] : row['tags'];
      if (mediaId == null || tags is! List) continue;
      final records = tags.whereType<Map>().map(_parseTagRecord).toList(growable: false);
      _itemTagRecordsCache[mediaId] = Future.value(records);
      _itemTagsCache[mediaId] = Future.value(
        records.map((record) => record.tag).toList(growable: false),
      );
    }
  }

  Future<WebLibraryPage> fetchLibraryPage(
    WebSearchQuery query, {
    required String folderRaw,
    required String sort,
    required int limit,
    required int offset,
    String? myList,
    int? rating,
    Iterable<Tag> tags = const <Tag>[],
    Iterable<String> selectedIds = const <String>[],
    bool includeSeries = false,
  }) async {
    final tagCacheVersion = _tagCacheVersion;
    final json = await _postJson('/library/pdfs', <String, dynamic>{
      'folderRaw': folderRaw,
      'q': query.q,
      'artist': query.artist,
      'series': query.series,
      'character': query.character,
      'name': query.name,
      'untagged': query.untagged,
      'sort': sort,
      'myList': myList,
      'rating': rating,
      'tags': tags.map(_tagToJson).toList(growable: false),
      'limit': limit,
      'offset': offset,
      'selectedIds': selectedIds.toList(growable: false),
      'includeSeries': includeSeries,
    }, readOnly: true);
    if (json is! Map<String, dynamic> || json['selected'] is! List) {
      throw const WebRemoteException('PDF 一覧の形式が不正です');
    }
    if (tagCacheVersion == _tagCacheVersion) _cacheItemTags(_unwrapItems(json));
    return WebLibraryPage(
      entries: _parseEntries(_unwrapItems(json)),
      total: _asInt(json['total']) ?? 0,
      offset: _asInt(json['offset']) ?? 0,
      selected: _parseEntries(json['selected'] as List),
      seriesNames: _asStringList(json['seriesNames']).toSet(),
    );
  }

  Future<WebLibraryHome> fetchLibraryHome(String folderRaw) async {
    final json = await _getJson(
      '/library/home',
      queryParameters: <String, String>{'folderRaw': folderRaw},
    );
    if (json is! Map<String, dynamic> || json['items'] is! List) {
      throw const WebRemoteException('ホーム情報の形式が不正です');
    }
    return WebLibraryHome(
      entries: _parseEntries(_unwrapItems(json)),
      total: _asInt(json['total']) ?? 0,
      unreadCount: _asInt(json['unreadCount']) ?? 0,
      recentCount: _asInt(json['recentCount']) ?? 0,
      seriesNames: _asStringList(json['seriesNames']).toSet(),
    );
  }

  List<WebRemoteEntry> _parseEntries(List<dynamic> rows) =>
      rows.whereType<Map>().map(_parseEntry).toList(growable: false);

  Future<List<Tag>> fetchItemTags(String mediaId) async {
    return _memoize(_itemTagsCache, mediaId, () async {
      final records = await fetchItemTagRecords(mediaId);
      return records.map((record) => record.tag).toList(growable: false);
    });
  }

  Future<List<WebRemoteTagRecord>> fetchItemTagRecords(String mediaId) async {
    return _memoize(_itemTagRecordsCache, mediaId, () async {
      final json = await _getJson(
        '/items/${Uri.encodeComponent(mediaId)}/tags',
      );
      return _unwrapItems(json)
          .whereType<Map>()
          .map(_parseTagRecord)
          .where((record) => record.tagId.isNotEmpty)
          .toList(growable: false);
    });
  }

  Future<void> addTagToItem(String mediaId, Tag tag) async {
    await _postJson(
      '/items/${Uri.encodeComponent(mediaId)}/tags',
      <String, dynamic>{'tag': _tagToJson(tag)},
    );
    _clearItemTagCaches(mediaId);
  }

  Future<void> deleteItemTag(String mediaId, String tagId) async {
    await _deleteJson(
      '/items/${Uri.encodeComponent(mediaId)}/tags/${Uri.encodeComponent(tagId)}',
    );
    _clearItemTagCaches(mediaId);
  }

  Future<List<WebRemoteTagRecord>> listMasterTags(
    TagCategory category, {
    String? contains,
  }) async {
    final json = await _getJson(
      '/tags/master',
      queryParameters: <String, String>{
        'category': _tagCategoryApiValue(category),
        'limit': '500',
        if (contains != null && contains.trim().isNotEmpty)
          'contains': contains.trim(),
      },
    );
    return _unwrapItems(json)
        .whereType<Map>()
        .map(_parseTagRecord)
        .where((record) => record.tagId.isNotEmpty)
        .toList(growable: false);
  }

  Future<void> deleteMasterTag(String tagId) async {
    await _deleteJson('/tags/master/${Uri.encodeComponent(tagId)}');
  }

  Future<WebRemoteTagRecord> renameMasterTag(
    WebRemoteTagRecord source,
    String targetName,
  ) async {
    final json = await _postJson('/tags/master/merge', <String, dynamic>{
      'tagIds': <String>[source.tagId],
      'category': _tagCategoryApiValue(source.tag.category),
      'targetName': targetName.trim(),
    });
    final items = _unwrapItems(json).whereType<Map>();
    if (items.isEmpty) {
      throw const WebRemoteException('タグ名の変更結果が不正です');
    }
    return _parseTagRecord(items.first);
  }

  Future<void> renameMedia({
    required WebRemoteEntry entry,
    required String newPath,
    required String newDisplayName,
  }) async {
    final mediaId = entry.mediaId?.trim();
    if (mediaId == null || mediaId.isEmpty || entry.fullPath == null) {
      throw const WebRemoteException('名前を変更できるメディア情報がありません');
    }
    await _postJson('/rename', <String, dynamic>{
      'oldMediaId': mediaId,
      'oldPath': entry.fullPath,
      'newPath': newPath,
      'before': <String, dynamic>{
        'mediaId': mediaId,
        'path': entry.fullPath,
        'folderRaw': entry.folderRaw,
        'displayName': entry.displayName,
      },
      'after': <String, dynamic>{
        'path': newPath,
        'folderRaw': entry.folderRaw,
        'displayName': newDisplayName,
      },
    }, requestTimeout: actionTimeout);
    clearCaches();
  }

  Future<void> deleteMedia(WebRemoteEntry entry) async {
    await deleteMediaEntries(<WebRemoteEntry>[entry]);
  }

  Future<void> deleteMediaEntries(List<WebRemoteEntry> entries) async {
    final items = entries
        .where((entry) => (entry.mediaId?.trim().isNotEmpty ?? false))
        .map(
          (entry) => <String, dynamic>{
            'mediaId': entry.mediaId,
            'path': entry.fullPath,
            'folderRaw': entry.folderRaw,
            'displayName': entry.displayName,
            'hardDelete': true,
          },
        )
        .toList(growable: false);
    if (items.isEmpty) {
      throw const WebRemoteException('削除できるメディア情報がありません');
    }
    await _postJson('/delete', <String, dynamic>{
      'hardDelete': true,
      'items': items,
    }, requestTimeout: actionTimeout);
    clearCaches();
  }

  void _clearItemTagCaches(String mediaId) {
    _tagCacheVersion++;
    _searchCache.clear();
    _itemTagsCache.remove(mediaId);
    _itemTagRecordsCache.remove(mediaId);
  }

  Future<Map<String, int>> fetchRatings() async {
    final json = await _getJson('/ratings');
    final rows = json is Map ? json['items'] : json;
    if (rows is! Map) {
      return const <String, int>{};
    }
    final ratings = <String, int>{};
    rows.forEach((key, value) {
      final mediaId = key?.toString().trim() ?? '';
      final rating = value is int ? value : int.tryParse(value.toString());
      if (mediaId.isNotEmpty && rating != null && rating >= 3 && rating <= 5) {
        ratings[mediaId] = rating;
      }
    });
    return ratings;
  }

  PdfRangeBookmarkStore get pdfRangeBookmarks => RemotePdfRangeBookmarkStore(
    getJson: _getJson,
    postJson: _postJson,
    deleteJson: _deleteJson,
    getBytes: _getBytes,
  );

  Future<Set<String>> fetchFavoriteIds() async {
    final json = await _getJson('/favorites');
    final rows = json is Map ? json['items'] : json;
    if (rows is! List) {
      return const <String>{};
    }
    return rows
        .map((entry) => entry.toString().trim())
        .where((entry) => entry.isNotEmpty)
        .toSet();
  }

  Future<String> setFavorite(String mediaId, bool isFavorite) async {
    final json = await _putJson(
      '/favorites/${Uri.encodeComponent(mediaId)}',
      <String, dynamic>{'isFavorite': isFavorite},
    );
    if (json is Map && json['mediaId'] != null) {
      return json['mediaId'].toString();
    }
    return mediaId;
  }

  Future<String> setRating(String mediaId, int? rating) async {
    final json = await _putJson(
      '/ratings/${Uri.encodeComponent(mediaId)}',
      <String, dynamic>{'rating': rating},
    );
    if (json is Map && json['mediaId'] != null) {
      return json['mediaId'].toString();
    }
    return mediaId;
  }

  Future<void> requestRescan({String? folderRaw}) async {
    final trimmedFolder = folderRaw?.trim();
    await _postJson('/rescan', <String, dynamic>{
      if (trimmedFolder != null && trimmedFolder.isNotEmpty)
        'folderRaw': trimmedFolder,
    }, requestTimeout: actionTimeout);
    clearCaches();
  }

  Future<WebRemoteOrganizeResult> organizeLibrary(String folderRaw) async {
    final json = await _postJson('/organize', <String, dynamic>{
      'folderRaw': folderRaw,
    }, requestTimeout: actionTimeout);
    if (json is! Map<String, dynamic>) {
      throw const WebRemoteException('整理結果の形式が不正です');
    }

    final moved = <String, String>{};
    final movedRaw = json['moved'];
    if (movedRaw is Map) {
      movedRaw.forEach((key, value) {
        final before = key?.toString().trim() ?? '';
        final after = value?.toString().trim() ?? '';
        if (before.isEmpty || after.isEmpty) {
          return;
        }
        moved[before] = after;
      });
    }

    final result = WebRemoteOrganizeResult(
      moved: moved,
      movedCount: _asInt(json['movedCount']) ?? moved.length,
      rescannedCount: _asInt(json['rescannedCount']) ?? 0,
    );
    clearCaches();
    return result;
  }

  Future<WebRemoteUrlImportResult> downloadUrl({
    required String requestId,
    required String folderRaw,
    required String sourceUrl,
    UrlImportOptions? options,
    ImportMetadata? importMetadata,
  }) async {
    final effectiveOptions = options ?? const UrlImportOptions();
    final sourceUrls = effectiveOptions.collectSourceUrls(sourceUrl);
    final artistTag = importMetadata?.artistTag?.trim();
    final seriesTag = importMetadata?.seriesTag?.trim();
    final targetCollection = importMetadata?.targetCollection?.trim();
    final cookieFilePath = effectiveOptions.normalizedCookieFilePath;
    final urlListFilePath = effectiveOptions.normalizedUrlListFilePath;
    final favoriteSites = effectiveOptions.normalizedFavoriteSites;
    final favoriteUserServices =
        effectiveOptions.normalizedFavoriteUserServices;

    final json = await _postJson('/download-url', <String, dynamic>{
      'requestId': requestId,
      'folderRaw': folderRaw,
      'url': sourceUrl,
      'urls': sourceUrls,
      if (cookieFilePath != null) 'cookieFilePath': cookieFilePath,
      'cookieMode': effectiveOptions.cookieMode.apiValue,
      if (urlListFilePath != null) 'urlListFilePath': urlListFilePath,
      if (favoriteSites.isNotEmpty) 'sites': favoriteSites,
      'favoritePosts': effectiveOptions.favoritePosts,
      if (favoriteUserServices.isNotEmpty)
        'favoriteUserServices': favoriteUserServices,
      'mediaType': effectiveOptions.mediaType.apiValue,
      'parallelDownloads': effectiveOptions.effectiveParallelDownloads,
      'inline': effectiveOptions.includeInlineImages,
      'content': effectiveOptions.includePostContent,
      'comments': effectiveOptions.includeComments,
      'saveJson': effectiveOptions.saveJson,
      'overwrite': effectiveOptions.overwriteExistingFiles,
      'verbose': effectiveOptions.verbose,
      'convertHitomiToPdf': effectiveOptions.convertHitomiToPdf,
      'preferHitomiOriginal': effectiveOptions.preferHitomiOriginal,
      if (artistTag != null && artistTag.isNotEmpty) 'artistTag': artistTag,
      if (seriesTag != null && seriesTag.isNotEmpty) 'seriesTag': seriesTag,
      if (importMetadata != null && importMetadata.freeTags.isNotEmpty)
        'freeTags': importMetadata.freeTags,
      if (importMetadata != null && importMetadata.characterTags.isNotEmpty)
        'characterTags': importMetadata.characterTags,
      if (targetCollection != null && targetCollection.isNotEmpty)
        'targetCollection': targetCollection,
      'organizeAfterImport': importMetadata?.organizeAfterImport ?? false,
    }, requestTimeout: actionTimeout);

    if (json is! Map<String, dynamic>) {
      throw const WebRemoteException('URL 取り込み結果の形式が不正です');
    }

    clearCaches();
    return _parseUrlImportResult(json);
  }

  WebRemoteUrlImportResult _parseUrlImportResult(Map<String, dynamic> json) {
    return WebRemoteUrlImportResult(
      importedCount: _asInt(json['importedCount']) ?? 0,
      skippedCount: _asInt(json['skippedCount']) ?? 0,
      failedCount: _asInt(json['failedCount']) ?? 0,
      taggedCount: _asInt(json['taggedCount']) ?? 0,
      organizedCount: _asInt(json['organizedCount']) ?? 0,
      rescannedCount: _asInt(json['rescannedCount']) ?? 0,
      logLines: _asStringList(json['logLines']),
      targetCollection: json['targetCollection']?.toString(),
    );
  }

  Future<UrlImportStatus<WebRemoteUrlImportResult>> fetchUrlImportStatus(
    String requestId,
  ) async {
    final json = await _getJson(
      '/download-url/status',
      queryParameters: <String, String>{'requestId': requestId},
    );
    if (json is! Map<String, dynamic>) {
      throw const WebRemoteException('取り込み状況の形式が不正です');
    }
    final result = json['result'];
    return UrlImportStatus<WebRemoteUrlImportResult>(
      state:
          UrlImportState.values.asNameMap()[json['state']] ??
          UrlImportState.unknown,
      label: json['status']?.toString() ?? '',
      total: _asInt(json['total']) ?? 0,
      completed: _asInt(json['completed']) ?? 0,
      countsFiles: json['unit'] != 'batch',
      batch: _asInt(json['batch']) ?? 0,
      batchCount: _asInt(json['batchCount']) ?? 0,
      error: json['error']?.toString(),
      result: result is Map<String, dynamic>
          ? _parseUrlImportResult(result)
          : null,
    );
  }

  Future<({List<WebHitomiSearchResult> items, int total})> searchHitomiGalleryPage({
    required String query,
    required int offset,
    required int limit,
  }) async {
    final json = await _getJson(
      '/hitomi/search',
      queryParameters: <String, String>{
        'q': query,
        'offset': '$offset',
        'limit': '$limit',
      },
    );
    if (json is! Map<String, dynamic> ||
        json['items'] is! List ||
        json['total'] is! int) {
      throw const WebRemoteException('検索結果を読み取れませんでした。');
    }
    final items = (json['items'] as List)
        .whereType<Map>()
        .map(_parseHitomiSearchResult)
        .toList(growable: false);
    return (items: items, total: json['total'] as int);
  }

  /// Returns the IDs of the given galleries that are already in the library.
  Future<Set<int>> fetchImportedHitomiIds(
    List<WebHitomiSearchResult> galleries,
  ) async {
    const batchSize = 500;
    final imported = <int>{};
    for (var start = 0; start < galleries.length; start += batchSize) {
      final json = await _postJson('/hitomi/imported', <String, dynamic>{
        'items': [
          for (final gallery in galleries.skip(start).take(batchSize))
            {'galleryId': gallery.galleryId, 'title': gallery.title},
        ],
      }, readOnly: true);
      if (json is! Map<String, dynamic> || json['galleryIds'] is! List) {
        throw const WebRemoteException('取り込み済み情報の形式が不正です');
      }
      imported.addAll((json['galleryIds'] as List).whereType<int>());
    }
    return imported;
  }

  Future<Uint8List> fetchHitomiThumbnail(int galleryId) {
    return _getBytes('/hitomi/galleries/$galleryId/thumbnail');
  }

  Future<WebRemoteMediaMeta> fetchMediaMeta(String mediaId) async {
    return _memoize(_mediaMetaCache, mediaId, () async {
      final json = await _getJson(
        '/media/${Uri.encodeComponent(mediaId)}/meta',
      );
      if (json is! Map<String, dynamic>) {
        throw const WebRemoteException('メディア情報の形式が不正です');
      }
      return WebRemoteMediaMeta(
        mediaId: json['mediaId']?.toString() ?? mediaId,
        displayName: json['displayName']?.toString() ?? mediaId,
        kind: json['kind']?.toString() ?? 'image',
        mimeType: json['mimeType']?.toString(),
        sizeBytes: _asInt(json['sizeBytes']),
        modifiedAt: _parseDateTime(json['modifiedAt']),
        etag: json['etag']?.toString(),
        supportsRange: json['supportsRange'] == true,
        pageCount: _asInt(json['pageCount']),
        stats: _parseMediaStats(json['stats']),
      );
    });
  }

  Future<WebRemoteMediaStats> recordMediaView(String mediaId) async {
    final json = await _postJson(
      '/media/${Uri.encodeComponent(mediaId)}/view',
      const <String, dynamic>{},
    );
    final stats = json is Map<String, dynamic> ? _parseMediaStats(json) : null;
    if (stats == null) {
      throw const WebRemoteException('Invalid media stats response');
    }
    _mediaMetaCache.remove(mediaId);
    _searchCache.clear();
    _folderChildrenCache.clear();
    return stats;
  }

  Future<List<WebRemoteMediaActivityEntry>> fetchRecentMediaActivity({
    int limit = 24,
  }) async {
    final json = await _getJson(
      '/activity/recent',
      queryParameters: <String, String>{'limit': '${limit < 1 ? 1 : limit}'},
    );
    final items = (json is Map<String, dynamic> ? json['items'] : null);
    if (items is! List) {
      return const <WebRemoteMediaActivityEntry>[];
    }
    return items
        .whereType<Map>()
        .map((raw) => _parseMediaActivityEntry(Map<String, dynamic>.from(raw)))
        .toList(growable: false);
  }

  Future<ReadingProgressEntry?> fetchReadingProgress(String mediaId) async {
    try {
      final json = await _getJson('/progress/${Uri.encodeComponent(mediaId)}');
      if (json is! Map<String, dynamic>) {
        throw const WebRemoteException('読書進捗の形式が不正です');
      }
      return _parseReadingProgressEntry(json);
    } on WebRemoteException catch (error) {
      if (error.statusCode == 404) {
        return null;
      }
      rethrow;
    }
  }

  Future<List<ReadingProgressEntry>> fetchRecentReadingProgress({
    int limit = 24,
  }) async {
    final json = await _getJson(
      '/progress/recent',
      queryParameters: <String, String>{'limit': '${limit < 1 ? 1 : limit}'},
    );
    final items = (json is Map<String, dynamic> ? json['items'] : null);
    if (items is! List) {
      return const <ReadingProgressEntry>[];
    }
    return items
        .whereType<Map>()
        .map(
          (raw) => _parseReadingProgressEntry(Map<String, dynamic>.from(raw)),
        )
        .toList(growable: false);
  }

  Future<ReadingProgressEntry> upsertReadingProgress(
    String mediaId, {
    required int currentPage,
    int? totalPages,
    double? progress,
    DateTime? lastReadAt,
    DateTime? updatedAt,
    Map<String, dynamic>? identity,
    bool? isBookmarked,
  }) async {
    final json = await _putJson(
      '/progress/${Uri.encodeComponent(mediaId)}',
      <String, dynamic>{
        'currentPage': currentPage,
        if (totalPages != null) 'totalPages': totalPages,
        if (progress != null) 'progress': progress,
        if (lastReadAt != null)
          'lastReadAt': lastReadAt.toUtc().toIso8601String(),
        if (updatedAt != null) 'updatedAt': updatedAt.toUtc().toIso8601String(),
        if (isBookmarked != null) 'isBookmarked': isBookmarked,
        if (identity != null) 'identity': identity,
      },
    );
    if (json is! Map<String, dynamic>) {
      throw const WebRemoteException('読書進捗の形式が不正です');
    }
    return _parseReadingProgressEntry(json);
  }

  Future<WebRemoteMediaActivityEntry> recordMediaActivity(
    String mediaId, {
    int? lastPage,
    int? totalPages,
  }) async {
    final json = await _postJson(
      '/media/${Uri.encodeComponent(mediaId)}/activity',
      <String, dynamic>{
        if (lastPage != null) 'lastPage': lastPage,
        if (totalPages != null) 'totalPages': totalPages,
      },
    );
    if (json is! Map<String, dynamic>) {
      throw const WebRemoteException('Invalid media activity response');
    }
    return _parseMediaActivityEntry(json);
  }

  Future<Uint8List> fetchThumbnail(
    String mediaId, {
    int? width,
    int? height,
    int? page,
    bool refresh = false,
  }) => _fetchThumbnail(
    mediaId, width: width, height: height, page: page, refresh: refresh,
  );

  Future<Uint8List> _fetchThumbnail(
    String mediaId, {
    int? width,
    int? height,
    int? page,
    bool refresh = false,
    bool allowLocalRender = true,
    bool retry = true,
  }) async {
    try {
      return await _getBytes(
        '/media/${Uri.encodeComponent(mediaId)}/thumb',
        retry: retry,
        queryParameters: <String, String>{
          if (width != null) 'width': '$width',
          if (height != null) 'height': '$height',
          if (page != null) 'page': '$page',
          if (refresh) 'refresh': '${DateTime.now().microsecondsSinceEpoch}',
          if (_pdfEditRevisions[mediaId] case final String revision) 'editRevision': revision,
        },
      );
    } on WebRemoteException catch (error) {
      if (!allowLocalRender || page == null ||
          !_canFallbackPdfRender(error) || _isPdfPageOutOfRange(error)) {
        rethrow;
      }
      return _renderPdfPageLocally(mediaId, page, width: width);
    }
  }

  Future<Uint8List> fetchPdfPage(
    String mediaId,
    int pageNo, {
    int? width,
    String? format,
    bool retry = true,
  }) {
    return _getBytes(
      '/media/${Uri.encodeComponent(mediaId)}/page/$pageNo',
      retry: retry,
      queryParameters: <String, String>{
        if (width != null) 'width': '$width',
        if (format != null && format.trim().isNotEmpty) 'format': format.trim(),
        if (_pdfEditRevisions[mediaId] case final String revision) 'editRevision': revision,
      },
    );
  }

  List<int> _pdfRenderWidthCandidates(int? requestedWidth) {
    final candidates = <int>[];

    void addCandidate(int? value) {
      final normalized = value ?? 0;
      if (normalized < 128 || candidates.contains(normalized)) {
        return;
      }
      candidates.add(normalized);
    }

    addCandidate(requestedWidth);
    if (requestedWidth == null || requestedWidth > 1280) {
      addCandidate(1280);
    }
    if (requestedWidth == null || requestedWidth > 960) {
      addCandidate(960);
    }
    if (requestedWidth == null || requestedWidth > 720) {
      addCandidate(720);
    }
    if (candidates.isEmpty) {
      candidates.add(960);
    }
    return candidates;
  }

  bool _canFallbackPdfRender(WebRemoteException error) {
    return switch (error.statusCode) {
      null || 401 || 403 || 408 || 425 || 429 || 502 || 504 => false,
      503 => error.isThumbnailPlaceholder,
      _ => true,
    };
  }

  bool _isPdfPageOutOfRange(WebRemoteException error) =>
      error.statusCode == 400 && error.message.toLowerCase().contains('out of range');

  Future<Uint8List> fetchRenderedPdfPage(
    String mediaId,
    int pageNo, {
    int? width,
  }) async {
    final widthCandidates = _pdfRenderWidthCandidates(width);
    for (final candidateWidth in widthCandidates) {
      try {
        return await fetchPdfPage(
          mediaId,
          pageNo,
          width: candidateWidth,
          format: 'jpg',
          retry: false,
        );
      } on WebRemoteException catch (error) {
        if (!_canFallbackPdfRender(error) || _isPdfPageOutOfRange(error)) rethrow;
        if (error.statusCode == 404 || error.statusCode == 405) break;
      }
    }

    for (final candidateWidth in widthCandidates) {
      try {
        return await _fetchThumbnail(
          mediaId,
          width: candidateWidth,
          page: pageNo,
          refresh: true,
          allowLocalRender: false,
          retry: false,
        );
      } on WebRemoteException catch (error) {
        if (!_canFallbackPdfRender(error) || _isPdfPageOutOfRange(error)) rethrow;
        if (error.statusCode == 404 || error.statusCode == 405) break;
      }
    }

    return _renderPdfPageLocally(mediaId, pageNo, width: widthCandidates.first);
  }

  Future<Uint8List> _fetchPdfBytesForLocalRender(String mediaId) {
    final cached = _pdfBytesCache.remove(mediaId);
    if (cached != null) {
      _pdfBytesCache[mediaId] = cached;
      return Future<Uint8List>.value(cached);
    }

    final inFlight = _pdfBytesInFlight[mediaId];
    if (inFlight != null) {
      return inFlight;
    }

    final future = fetchImageDownload(mediaId);
    _pdfBytesInFlight[mediaId] = future;
    unawaited(
      future.then<void>(
        (bytes) {
          if (identical(_pdfBytesInFlight[mediaId], future) && bytes.lengthInBytes <= _pdfBytesCacheMaxSize) {
            _putPdfBytesCache(mediaId, bytes);
          }
          if (identical(_pdfBytesInFlight[mediaId], future)) {
            _pdfBytesInFlight.remove(mediaId);
          }
        },
        onError: (_, _) {
          if (identical(_pdfBytesInFlight[mediaId], future)) {
            _pdfBytesInFlight.remove(mediaId);
          }
        },
      ),
    );
    return future;
  }

  void _putPdfBytesCache(String mediaId, Uint8List bytes) {
    final old = _pdfBytesCache.remove(mediaId);
    if (old != null) {
      _pdfBytesCacheSize -= old.lengthInBytes;
    }
    _pdfBytesCache[mediaId] = bytes;
    _pdfBytesCacheSize += bytes.lengthInBytes;
    while (_pdfBytesCache.isNotEmpty &&
        _pdfBytesCacheSize > _pdfBytesCacheMaxSize) {
      final oldest = _pdfBytesCache.remove(_pdfBytesCache.keys.first)!;
      _pdfBytesCacheSize -= oldest.lengthInBytes;
    }
  }

  Future<Uint8List> _renderPdfPageLocally(
    String mediaId,
    int pageNo, {
    int? width,
  }) async {
    if (pageNo < 1) {
      throw const WebRemoteException(
        'pageNo must be greater than or equal to 1',
        statusCode: 400,
      );
    }

    PdfDocument? document;
    PdfPage? page;
    try {
      await _ensurePdfJsReady();
      final pdfBytes = await _fetchPdfBytesForLocalRender(mediaId);
      document = await PdfDocument.openData(Uint8List.fromList(pdfBytes));
      if (pageNo > document.pagesCount) {
        throw const WebRemoteException(
          'pageNo is out of range',
          statusCode: 400,
        );
      }

      page = await document.getPage(pageNo);
      final targetWidth = ((width ?? 1200).clamp(128, 2400) as num).toDouble();
      final pageWidth = page.width <= 0 ? 1.0 : page.width;
      final targetHeight = page.height * (targetWidth / pageWidth);
      final image = await page.render(
        width: targetWidth,
        height: targetHeight,
        format: PdfPageImageFormat.png,
        backgroundColor: '#FFFFFF',
      );
      if (image == null) {
        throw const WebRemoteException('PDF render failed');
      }
      return image.bytes;
    } on WebRemoteException {
      rethrow;
    } catch (error) {
      throw WebRemoteException('PDF.js render failed: $error');
    } finally {
      try {
        await page?.close();
      } finally {
        await document?.close();
      }
    }
  }

  Future<WebRemotePdfPageCountInfo> resolvePdfPageCountInfo(
    String mediaId, {
    int? pageCountHint,
  }) async {
    final cacheKey = '$mediaId:${pageCountHint ?? 0}';
    return _memoize(_pdfPageCountCache, cacheKey, () async {
      if (pageCountHint != null && pageCountHint > 0) {
        return WebRemotePdfPageCountInfo(
          count: pageCountHint,
          isReliable: true,
        );
      }

      return WebRemotePdfPageCountInfo(
        count: await _resolvePdfPageCountByPageProbe(mediaId),
        isReliable: false,
      );
    });
  }

  Future<int> resolvePdfPageCount(String mediaId, {int? pageCountHint}) async {
    final info = await resolvePdfPageCountInfo(
      mediaId,
      pageCountHint: pageCountHint,
    );
    return info.count;
  }

  Future<int> _resolvePdfPageCountByPageProbe(String mediaId) async {
    if (!await _pdfPageExists(mediaId, 1)) {
      return 1;
    }

    var low = 1;
    var high = 2;
    while (await _pdfPageExists(mediaId, high)) {
      low = high;
      if (high >= 4096) {
        return high;
      }
      high *= 2;
    }

    while (low + 1 < high) {
      final mid = low + ((high - low) ~/ 2);
      if (await _pdfPageExists(mediaId, mid)) {
        low = mid;
      } else {
        high = mid;
      }
    }

    return low;
  }

  Future<bool> _pdfPageExists(String mediaId, int pageNo) async {
    try {
      await fetchThumbnail(mediaId, width: 64, height: 64, page: pageNo);
      return true;
    } on WebRemoteException catch (error) {
      final statusCode = error.statusCode;
      if (statusCode != null && statusCode != 401 && statusCode != 403) {
        return false;
      }
      rethrow;
    }
  }

  Future<Uint8List> fetchImageDownload(String mediaId) {
    return _getBytes(
      '/media/${Uri.encodeComponent(mediaId)}/download',
      queryParameters: {if (_pdfEditRevisions[mediaId] case final String revision) 'editRevision': revision},
      requestTimeout: actionTimeout,
    );
  }

  Uri buildMediaDownloadUri(String mediaId) {
    return _buildUri('/media/${Uri.encodeComponent(mediaId)}/download', queryParameters: {if (_pdfEditRevisions[mediaId] case final String revision) 'editRevision': revision});
  }

  Future<String> createPdfObjectUrl(String mediaId) async {
    final bytes = await fetchImageDownload(mediaId);
    final blob = html.Blob(<Object>[bytes], 'application/pdf');
    return html.Url.createObjectUrlFromBlob(blob);
  }

  void revokeObjectUrl(String objectUrl) {
    html.Url.revokeObjectUrl(objectUrl);
  }

  Future<void> openPdfInNewTab(String mediaId) async {
    final token = authToken?.trim();
    if (token == null || token.isEmpty) {
      html.window.open(buildMediaDownloadUri(mediaId).toString(), '_blank');
      return;
    }

    final popup = html.window.open('', '_blank');
    final objectUrl = await createPdfObjectUrl(mediaId);
    popup.location.href = objectUrl;
    unawaited(
      Future<void>.delayed(
        const Duration(minutes: 2),
        () => revokeObjectUrl(objectUrl),
      ),
    );
  }

  dynamic _decodeJsonResponse(String raw) {
    if (raw.trim().isEmpty) {
      return <String, dynamic>{};
    }
    try {
      return jsonDecode(raw);
    } on FormatException {
      throw const WebRemoteException('API response is not valid JSON');
    }
  }

  Future<dynamic> _getJson(
    String path, {
    Map<String, String>? queryParameters,
  }) async {
    final raw = await _requestText(
      'GET',
      path,
      queryParameters: queryParameters,
    );
    return _decodeJsonResponse(raw);
  }

  /// [readOnly] marks lookups that only use POST to send a body, so they are
  /// retried after a transient failure like GET requests.
  Future<dynamic> _postJson(
    String path,
    Map<String, dynamic> body, {
    Map<String, String>? queryParameters,
    Duration? requestTimeout,
    bool readOnly = false,
  }) async {
    final raw = await _requestText(
      'POST',
      path,
      queryParameters: queryParameters,
      body: body,
      requestTimeout: requestTimeout,
      readOnly: readOnly,
    );
    return _decodeJsonResponse(raw);
  }

  Future<dynamic> _putJson(
    String path,
    Map<String, dynamic> body, {
    Map<String, String>? queryParameters,
    Duration? requestTimeout,
  }) async {
    final raw = await _requestText(
      'PUT',
      path,
      queryParameters: queryParameters,
      body: body,
      requestTimeout: requestTimeout,
    );
    return _decodeJsonResponse(raw);
  }

  Future<dynamic> _deleteJson(
    String path, {
    Map<String, String>? queryParameters,
    Duration? requestTimeout,
  }) async {
    final raw = await _requestText(
      'DELETE',
      path,
      queryParameters: queryParameters,
      requestTimeout: requestTimeout,
    );
    return _decodeJsonResponse(raw);
  }

  Future<String> _requestText(
    String method,
    String path, {
    Map<String, String>? queryParameters,
    Map<String, dynamic>? body,
    Duration? requestTimeout,
    bool readOnly = false,
  }) async {
    final effectiveTimeout = requestTimeout ?? timeout;
    return _runGetWithRetry(
      readOnly ? 'GET' : method,
      () => _requestTextOnce(
        method,
        path,
        queryParameters: queryParameters,
        body: body,
        requestTimeout: effectiveTimeout,
      ),
    );
  }

  Future<String> _requestTextOnce(
    String method,
    String path, {
    Map<String, String>? queryParameters,
    Map<String, dynamic>? body,
    required Duration requestTimeout,
  }) async {
    try {
      final request = await html.HttpRequest.request(
        _buildUri(path, queryParameters: queryParameters).toString(),
        method: method,
        sendData: body == null ? null : jsonEncode(body),
        requestHeaders: _buildHeaders(jsonBody: body != null),
      ).timeout(requestTimeout);

      final status = request.status ?? 0;
      final payload = request.responseText ?? '';
      if (status < 200 || status >= 300) {
        throw WebRemoteException(
          _extractErrorMessage(payload) ?? _messageForStatus(status),
          statusCode: status,
        );
      }

      return payload;
    } on TimeoutException {
      throw const WebRemoteException('サーバー応答がタイムアウトしました');
    } catch (error) {
      if (error is WebRemoteException) {
        rethrow;
      }
      final responseError = _httpResponseError(error);
      if (responseError != null) {
        throw responseError;
      }
      throw const WebRemoteException(
        'サーバーに接続できません。CORS / HTTPS / トークン設定を確認してください',
      );
    }
  }

  Future<Uint8List> _getBytes(
    String path, {
    Map<String, String>? queryParameters,
    Duration? requestTimeout,
    bool retry = true,
  }) async {
    Future<Uint8List> load() => _getBytesOnce(
      path,
      queryParameters: queryParameters,
      requestTimeout: requestTimeout ?? timeout,
    );
    return retry ? _runGetWithRetry('GET', load) : load();
  }

  Future<Uint8List> _getBytesOnce(
    String path, {
    Map<String, String>? queryParameters,
    required Duration requestTimeout,
  }) async {
    try {
      final request = await html.HttpRequest.request(
        _buildUri(path, queryParameters: queryParameters).toString(),
        method: 'GET',
        responseType: 'arraybuffer',
        requestHeaders: _buildHeaders(),
      ).timeout(requestTimeout);

      final status = request.status ?? 0;
      final bytes = _responseBytes(request.response);
      if (status < 200 || status >= 300) {
        final raw = utf8.decode(bytes, allowMalformed: true);
        throw WebRemoteException(
          _extractErrorMessage(raw) ?? _messageForStatus(status),
          statusCode: status,
        );
      }

      final thumbnailStatus = request
          .getResponseHeader('X-Thumbnail-Status')
          ?.trim()
          .toLowerCase();
      if (thumbnailStatus == 'placeholder') {
        final detail =
            request.getResponseHeader('X-Thumbnail-Detail')?.trim() ??
            'Thumbnail placeholder returned';
        throw WebRemoteException(
          detail, statusCode: 503, isThumbnailPlaceholder: true,
        );
      }

      return bytes;
    } on TimeoutException {
      throw const WebRemoteException('サーバー応答がタイムアウトしました');
    } catch (error) {
      if (error is WebRemoteException) {
        rethrow;
      }
      final responseError = _httpResponseError(error);
      if (responseError != null) {
        throw responseError;
      }
      throw const WebRemoteException(
        'サーバーに接続できません。CORS / HTTPS / トークン設定を確認してください',
      );
    }
  }

  WebRemoteException? _httpResponseError(Object error) {
    // HttpRequest.request rejects non-2xx responses with a ProgressEvent.
    // Preserve HTTP status so authorization failures are not retried/fallbacked.
    if (error is! html.ProgressEvent) {
      return null;
    }
    final request = error.target;
    if (request is! html.HttpRequest) {
      return null;
    }
    final status = request.status ?? 0;
    if (status == 0) {
      return null; // Network/CORS failures have no readable HTTP response.
    }
    final response = request.response;
    final payload = response is String
        ? response
        : utf8.decode(_responseBytes(response), allowMalformed: true);
    return WebRemoteException(
      _extractErrorMessage(payload) ?? _messageForStatus(status),
      statusCode: status,
    );
  }

  Uri _buildUri(String path, {Map<String, String>? queryParameters}) {
    final trimmed = baseUrl.trim();
    if (trimmed.isEmpty) {
      throw const WebRemoteException('API URL が未設定です');
    }

    final baseUri = Uri.tryParse(trimmed);
    if (baseUri == null || !baseUri.hasScheme || baseUri.host.isEmpty) {
      throw const WebRemoteException('API URL の形式が不正です');
    }

    final left = baseUri.path.endsWith('/')
        ? baseUri.path.substring(0, baseUri.path.length - 1)
        : baseUri.path;
    final right = path.startsWith('/') ? path : '/$path';
    return baseUri.replace(
      path: '$left$right',
      queryParameters: queryParameters?.isEmpty == true
          ? null
          : queryParameters,
    );
  }

  Map<String, String> _buildHeaders({bool jsonBody = false}) {
    final headers = <String, String>{};
    if (jsonBody) {
      headers['Content-Type'] = 'application/json';
    }
    final token = authToken?.trim();
    if (token != null && token.isNotEmpty) {
      headers['Authorization'] = 'Bearer $token';
    }
    final version = appVersion?.trim();
    if (version != null && version.isNotEmpty) {
      headers['X-Pdf-Viewer-App-Version'] = version;
    }
    return headers;
  }

  List<dynamic> _unwrapItems(dynamic json) {
    if (json is List) {
      return json;
    }
    if (json is Map<String, dynamic>) {
      final items = json['items'];
      if (items is List) {
        return items;
      }
      final results = json['results'];
      if (results is List) {
        return results;
      }
    }
    return const <dynamic>[];
  }

  WebRemoteFolder _parseFolder(Map raw) {
    return WebRemoteFolder(
      raw: raw['folderRaw']?.toString() ?? '',
      displayName: raw['displayName']?.toString() ?? '',
      lastScannedAt: _parseDateTime(raw['lastScannedAt']),
    );
  }

  WebRemoteEntry _parseEntry(Map raw) {
    return WebRemoteEntry(
      entryId:
          raw['entryId']?.toString() ??
          raw['mediaId']?.toString() ??
          raw['fullPath']?.toString() ??
          '',
      displayName: raw['displayName']?.toString() ?? '',
      folderRaw: raw['folderRaw']?.toString() ?? '',
      kind: raw['kind']?.toString() ?? 'image',
      mediaId: raw['mediaId']?.toString(),
      fullPath: raw['fullPath']?.toString(),
      sizeBytes: _asInt(raw['sizeBytes']),
      modifiedAt: _parseDateTime(raw['modifiedAt']),
      stats: _parseMediaStats(raw['stats']),
    );
  }

  WebHitomiSearchResult _parseHitomiSearchResult(Map raw) {
    final galleryId = _asInt(raw['galleryId']) ?? 0;
    final galleryUrl =
        raw['galleryUrl']?.toString() ??
        'https://hitomi.la/galleries/$galleryId.html';
    return WebHitomiSearchResult(
      galleryId: galleryId,
      title: raw['title']?.toString() ?? 'Gallery $galleryId',
      type: raw['type']?.toString(),
      language: raw['language']?.toString(),
      date: raw['date']?.toString(),
      artists: _asStringList(raw['artists']),
      groups: _asStringList(raw['groups']),
      series: _asStringList(raw['series']),
      characters: _asStringList(raw['characters']),
      tags: _asStringList(raw['tags']),
      galleryUrl: galleryUrl,
      thumbnailUrl: raw['thumbnailUrl']?.toString(),
      thumbnailUrls: _asStringList(raw['thumbnailUrls']),
    );
  }

  Tag _parseTag(Map raw) {
    return Tag(
      name: raw['name']?.toString() ?? '',
      category: _parseTagCategory(raw['category']?.toString()),
    );
  }

  WebRemoteTagRecord _parseTagRecord(Map raw) {
    return WebRemoteTagRecord(
      tagId: raw['tagId']?.toString().trim() ?? '',
      tag: _parseTag(raw),
    );
  }

  Map<String, String> _tagToJson(Tag tag) => <String, String>{
    'name': tag.name.trim(),
    'category': _tagCategoryApiValue(tag.category),
  };

  String _tagCategoryApiValue(TagCategory category) {
    switch (category) {
      case TagCategory.artist:
        return 'artist';
      case TagCategory.series:
        return 'series';
      case TagCategory.mediaType:
        return 'mediaType';
      case TagCategory.character:
        return 'character';
      case TagCategory.free:
        return 'free';
    }
  }

  WebRemoteMediaStats? _parseMediaStats(dynamic raw) {
    if (raw is! Map) {
      return null;
    }
    final addedAt = _parseDateTime(raw['addedAt']);
    if (addedAt == null) {
      return null;
    }
    return WebRemoteMediaStats(
      addedAt: addedAt,
      lastViewedAt: _parseDateTime(raw['lastViewedAt']),
      viewCount: _asInt(raw['viewCount']) ?? 0,
    );
  }

  WebRemoteMediaActivityEntry _parseMediaActivityEntry(
    Map<String, dynamic> raw,
  ) {
    final viewedAt = _parseDateTime(raw['viewedAt']) ?? DateTime.now();
    final lastPage = _asInt(raw['lastPage']);
    return WebRemoteMediaActivityEntry(
      mediaId: raw['mediaId']?.toString() ?? '',
      folderRaw: raw['folderRaw']?.toString() ?? '',
      viewedAt: viewedAt,
      lastPage: lastPage != null && lastPage > 0 ? lastPage : null,
    );
  }

  ReadingProgressEntry _parseReadingProgressEntry(Map<String, dynamic> raw) {
    final currentPage =
        (_asInt(raw['currentPage']) ?? 1).clamp(1, 1 << 30) as int;
    final totalPages = _asInt(raw['totalPages']);
    final lastReadAt = _parseDateTime(raw['lastReadAt']) ?? DateTime.now();
    final updatedAt = _parseDateTime(raw['updatedAt']) ?? lastReadAt;
    return ReadingProgressEntry(
      mediaId: raw['mediaId']?.toString().trim() ?? '',
      title: raw['title']?.toString().trim() ?? '',
      folderRaw: raw['folderRaw']?.toString().trim() ?? '',
      currentPage: currentPage,
      totalPages: totalPages != null && totalPages > 0 ? totalPages : null,
      progress: ((_asDouble(raw['progress']) ?? 0.0).clamp(0.0, 1.0) as num)
          .toDouble(),
      lastReadAt: lastReadAt,
      updatedAt: updatedAt,
      thumbnailUrl: raw['thumbnailUrl']?.toString(),
      isBookmarked: raw['isBookmarked'] == true,
    );
  }

  TagCategory _parseTagCategory(String? raw) {
    switch (raw?.trim().toLowerCase()) {
      case 'artist':
        return TagCategory.artist;
      case 'series':
        return TagCategory.series;
      case 'mediatype':
      case 'media_type':
      case 'type':
        return TagCategory.mediaType;
      case 'character':
        return TagCategory.character;
      default:
        return TagCategory.free;
    }
  }

  DateTime? _parseDateTime(dynamic raw) {
    final text = raw?.toString();
    if (text == null || text.trim().isEmpty) {
      return null;
    }
    return DateTime.tryParse(text);
  }

  int? _asInt(dynamic raw) {
    if (raw == null) {
      return null;
    }
    if (raw is int) {
      return raw;
    }
    return int.tryParse(raw.toString());
  }

  List<String> _asStringList(dynamic raw) {
    if (raw is! List) {
      return const <String>[];
    }
    return raw
        .map((entry) => entry?.toString().trim() ?? '')
        .where((entry) => entry.isNotEmpty)
        .toList(growable: false);
  }

  double? _asDouble(dynamic raw) {
    if (raw == null) {
      return null;
    }
    if (raw is num) {
      return raw.toDouble();
    }
    return double.tryParse(raw.toString());
  }

  Uint8List _responseBytes(Object? response) {
    if (response is ByteBuffer) {
      return Uint8List.view(response);
    }
    if (response is Uint8List) {
      return response;
    }
    if (response is List<int>) {
      return Uint8List.fromList(response);
    }
    return Uint8List(0);
  }

  String? _extractErrorMessage(String raw) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) {
      return null;
    }

    try {
      final json = jsonDecode(trimmed);
      if (json is Map<String, dynamic>) {
        final message = json['message'] ?? json['error'] ?? json['detail'];
        if (message != null) {
          return message.toString();
        }
      }
    } catch (_) {
      return trimmed;
    }

    return null;
  }

  String _messageForStatus(int statusCode) {
    switch (statusCode) {
      case 401:
      case 403:
        return '認証に失敗しました。トークンを確認してください';
      case 404:
        return '対象が見つかりません';
      default:
        if (statusCode >= 500) {
          return 'サーバーエラーが発生しました';
        }
        if (statusCode == 0) {
          return 'サーバーへ接続できません';
        }
        return 'API エラー: HTTP $statusCode';
    }
  }
}
