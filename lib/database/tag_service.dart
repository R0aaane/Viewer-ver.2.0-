import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;

import '../models/folder.dart';
import '../models/mediaItem.dart';
import '../models/metadata_settings.dart';
import '../models/tag.dart';
import '../models/tag_with_id.dart';
import '../repository/mediaRepository.dart';
import '../services/app_settings_service.dart';
import '../services/import_source_normalizer.dart';
import '../services/local_pdf_bookmark_files.dart';
import '../services/media_id_resolver.dart';
import '../services/pdf_range_bookmark_store.dart';
import '../services/remote_tag_api_client.dart';
import '../services/tag_alias_service.dart';
import 'app_db.dart';
import 'database_backup_service.dart';
import 'local_tag_store.dart';

export '../models/tag_with_id.dart';

class TagService {
  final AppDb _db;
  final LocalTagStore _localStore;
  final AppSettingsService _settingsService;
  final MediaIdResolver _idResolver;

  MetadataSettings _settings = const MetadataSettings();
  RemoteTagApiClient? _remoteClient;
  Future<void>? _initializeFuture;
  TagAliasService _tagAliasService = TagAliasService.empty();

  final Map<String, MediaItem> _knownItems = <String, MediaItem>{};
  final Map<int, String> _remoteTagIdLookup = <int, String>{};
  final Map<String, Future<List<RemoteTagRecord>>> _remoteTagCache =
      <String, Future<List<RemoteTagRecord>>>{};

  TagService(AppDb db)
    : _db = db,
      _localStore = LocalTagStore(db),
      _settingsService = AppSettingsService(),
      _idResolver = MediaIdResolver();

  MetadataSettings get settings => _settings;

  bool get isRemoteMode => _settings.isClientMode;
  bool get isHostMode => _settings.isHostMode;

  Future<void> initialize() {
    return _initializeFuture ??= _initializeInternal();
  }

  Future<void> _initializeInternal() async {
    _tagAliasService = await TagAliasService.loadDefault();
    _settings = await _settingsService.loadMetadataSettings();
    _remoteClient = _buildRemoteClient(_settings);
    if (!isRemoteMode) {
      await _backfillLocalTagAliases();
    }
  }

  Future<void> reloadSettings() async {
    _initializeFuture = null;
    await initialize();
  }

  Future<void> updateMetadataSettings(MetadataSettings nextSettings) async {
    await _settingsService.saveMetadataSettings(nextSettings);
    _settings = nextSettings;
    _remoteClient = _buildRemoteClient(_settings);
    _remoteTagCache.clear();
    _remoteTagIdLookup.clear();
  }

  Future<MetadataConnectionStatus> checkConnection() async {
    await initialize();

    if (_settings.isStandaloneMode) {
      return MetadataConnectionStatus.localMode();
    }

    try {
      final client = _requireApiClient();
      return client.checkHealth();
    } on MetadataException catch (error) {
      return MetadataConnectionStatus(
        state: MetadataConnectionState.disconnected,
        message: error.message,
        checkedAt: DateTime.now(),
      );
    }
  }

  Future<MetadataConnectionStatus> checkConnectionForSettings(
    MetadataSettings draftSettings,
  ) async {
    if (draftSettings.isStandaloneMode) {
      return MetadataConnectionStatus.localMode();
    }
    return _buildRemoteClient(draftSettings).checkHealth();
  }

  Future<void> requestRescan() async {
    await initialize();
    if (_settings.isStandaloneMode) {
      return;
    }

    final client = _requireApiClient();
    await client.requestRescan();
    _remoteTagCache.clear();
  }

  Future<void> requestRescanForSettings(MetadataSettings draftSettings) async {
    if (draftSettings.isStandaloneMode) {
      return;
    }
    await _buildRemoteClient(draftSettings).requestRescan();
  }

  Future<DatabaseBackupResult?> exportLocalDatabaseBackup() async {
    await initialize();
    return DatabaseBackupService.exportBackupPickLocation(_db);
  }

  Future<PdfRangeBookmarkStore> pdfRangeBookmarks() async {
    await initialize();
    return _settings.isStandaloneMode
        ? const LocalPdfRangeBookmarkStore(AppLocalBookmarkFiles())
        : _requireApiClient().pdfRangeBookmarks;
  }

  Future<Set<String>?> listRemoteFavoriteIds() async {
    await initialize();
    if (!isRemoteMode && !isHostMode) {
      return null;
    }
    return _requireApiClient().fetchFavoriteIds();
  }

  Future<List<MediaItem>?> listRemoteFavoriteItems() async {
    await initialize();
    if (!isRemoteMode && !isHostMode) {
      return null;
    }
    final items = await _requireApiClient().fetchFavoriteMediaItems();
    rememberItems(items);
    return items;
  }

  Future<String?> setRemoteFavorite(MediaItem item, bool isFavorite) async {
    await initialize();
    if (!isRemoteMode && !isHostMode) {
      return null;
    }
    rememberItem(item);
    final identity = await _idResolver.resolve(item);
    return _requireApiClient().setFavorite(
      identity.stableId,
      isFavorite,
      identity: identity,
    );
  }

  Future<Map<String, int>?> listRemoteRatings() async {
    await initialize();
    if (!isRemoteMode && !isHostMode) {
      return null;
    }
    return _requireApiClient().fetchRatings();
  }

  Future<List<MediaItem>?> listRemoteRatedMediaItems(int rating) async {
    await initialize();
    if (!isRemoteMode && !isHostMode) {
      return null;
    }
    final items = await _requireApiClient().fetchRatedMediaItems(rating);
    rememberItems(items);
    return items;
  }

  Future<String?> setRemoteRating(MediaItem item, int? rating) async {
    await initialize();
    if (!isRemoteMode && !isHostMode) {
      return null;
    }
    rememberItem(item);
    final identity = await _idResolver.resolve(item);
    return _requireApiClient().setRating(
      identity.stableId,
      rating,
      identity: identity,
    );
  }

  Future<Set<String>> favoriteLookupIdsForItem(MediaItem item) async {
    final ids = <String>{
      item.id,
      item.id.replaceAll('\\', '/'),
      item.id.replaceAll('/', '\\'),
      item.id.toLowerCase(),
    };
    try {
      final identity = await _idResolver.resolve(item);
      ids.add(identity.stableId);
      ids.addAll(identity.aliases);
    } catch (_) {
      // Keep local ID variants when file stats cannot be resolved.
    }
    return ids;
  }

  void rememberItem(MediaItem item) {
    for (final key in _itemLookupKeys(item.id)) {
      _knownItems[key] = item;
    }
  }

  void rememberItems(Iterable<MediaItem> items) {
    for (final item in items) {
      rememberItem(item);
    }
  }

  Future<void> addTagToItem(MediaItem item, Tag tag) async {
    await initialize();
    rememberItem(item);
    final canonicalTag = _canonicalizeTag(tag);
    if (canonicalTag.name.trim().isEmpty) {
      return;
    }

    if (isRemoteMode) {
      final identity = await _idResolver.resolve(item);
      await _requireApiClient().addTagToItem(
        identity.stableId,
        canonicalTag,
        identity: identity,
      );
      _remoteTagCache.remove(identity.stableId);
      return;
    }

    await _localStore.addTagToItem(item, canonicalTag);
    await _replaceHostMirrorTagsForItem(item);
  }

  Future<void> addTagsToItem(MediaItem item, Iterable<Tag> tags) async {
    await initialize();
    rememberItem(item);

    final uniqueTags = _dedupeTags(tags);
    if (uniqueTags.isEmpty) {
      return;
    }

    if (isRemoteMode) {
      final identity = await _idResolver.resolve(item);
      for (final tag in uniqueTags) {
        await _requireApiClient().addTagToItem(
          identity.stableId,
          tag,
          identity: identity,
        );
      }
      _remoteTagCache.remove(identity.stableId);
      return;
    }

    for (final tag in uniqueTags) {
      await _localStore.addTagToItem(item, tag);
    }
    await _replaceHostMirrorTagsForItem(item);
  }

  Future<void> addTagToItems(List<MediaItem> items, Tag tag) async {
    await initialize();
    rememberItems(items);
    final canonicalTag = _canonicalizeTag(tag);
    if (canonicalTag.name.trim().isEmpty) {
      return;
    }

    if (isRemoteMode) {
      final targets = items
          .where((item) => item.kind != MediaKind.folder)
          .toList(growable: false);
      if (targets.isEmpty) {
        return;
      }

      for (final item in targets) {
        final identity = await _idResolver.resolve(item);
        await _requireApiClient().addTagToItem(
          identity.stableId,
          canonicalTag,
          identity: identity,
        );
        _remoteTagCache.remove(identity.stableId);
      }
      return;
    }

    await _localStore.addTagToItems(items, canonicalTag);
    for (final item in items.where((entry) => entry.kind != MediaKind.folder)) {
      await _replaceHostMirrorTagsForItem(item);
    }
  }

  List<Tag> _dedupeTags(Iterable<Tag> tags) {
    final out = <Tag>[];
    final seen = <String>{};
    for (final tag in tags) {
      final canonical = _canonicalizeTag(tag);
      final name = canonical.name.trim();
      if (name.isEmpty) {
        continue;
      }
      final key = '${canonical.category.name}\u0000${name.toLowerCase()}';
      if (!seen.add(key)) {
        continue;
      }
      out.add(Tag(name: name, category: canonical.category));
    }
    return out;
  }

  Future<List<TagWithId>> listTagsForItem(
    String itemId, {
    MediaItem? item,
  }) async {
    await initialize();

    if (!isRemoteMode) {
      final resolvedItem = item ?? _lookupKnownItem(itemId);
      if (isHostMode && resolvedItem != null) {
        await _mergeHostMirrorTagsIntoLocalStore(resolvedItem);
      }
      return _localStore.listTagsForItem(itemId);
    }

    final resolvedItem = item ?? _lookupKnownItem(itemId);
    if (resolvedItem == null) {
      debugPrint('[metadata] listTagsForItem skipped: unknown item $itemId');
      return const <TagWithId>[];
    }

    rememberItem(resolvedItem);

    try {
      final tags = await _loadRemoteTagsForItem(resolvedItem);
      return tags.map(_toTagWithId).toList(growable: false);
    } on MetadataException catch (error, stackTrace) {
      debugPrint('[metadata] listTagsForItem failed: $error\n$stackTrace');
      return const <TagWithId>[];
    }
  }

  Future<Map<String, List<String>>> getTagNamesByItemIds(
    List<String> itemIds, {
    List<MediaItem>? items,
  }) async {
    await initialize();

    if (!isRemoteMode) {
      return _localStore.getTagNamesByItemIds(itemIds);
    }

    final candidates = <MediaItem>[
      if (items != null) ...items,
      ...itemIds.map(_lookupKnownItem).whereType<MediaItem>(),
    ];
    return getTagNamesByItems(candidates);
  }

  Future<Map<String, List<String>>> getTagNamesByItems(
    List<MediaItem> items,
  ) async {
    final detailed = await getDetailedTagsByItems(items);
    return detailed.map(
      (key, value) => MapEntry(
        key,
        value.map((entry) => entry.tag.name).toList(growable: false),
      ),
    );
  }

  Future<Map<String, List<TagWithId>>> getDetailedTagsByItems(
    List<MediaItem> items,
  ) async {
    await initialize();

    final targets = items
        .where((item) => item.kind != MediaKind.folder)
        .toList(growable: false);
    rememberItems(targets);

    if (!isRemoteMode) {
      if (isHostMode && targets.isNotEmpty && targets.length <= 20) {
        for (final item in targets) {
          await _mergeHostMirrorTagsIntoLocalStore(item);
        }
      }
      final result = <String, List<TagWithId>>{};
      for (final item in targets) {
        result[item.id] = await _localStore.listTagsForItem(item.id);
      }
      return result;
    }

    final result = <String, List<TagWithId>>{};
    final chunks = _chunkItems(targets, 8);

    try {
      for (final chunk in chunks) {
        final loaded = await Future.wait(
          chunk.map((item) async {
            final tags = await _loadRemoteTagsForItem(item);
            return MapEntry(
              item.id,
              tags.map(_toTagWithId).toList(growable: false),
            );
          }),
        );

        for (final entry in loaded) {
          result[entry.key] = entry.value;
        }
      }
    } on MetadataException catch (error, stackTrace) {
      debugPrint(
        '[metadata] getDetailedTagsByItems failed: $error\n$stackTrace',
      );
    }

    return result;
  }

  Future<List<String>> findItemIdsByTag({
    required String folderRaw,
    required TagCategory category,
    required String name,
    bool partial = false,
    List<MediaItem>? candidates,
  }) async {
    await initialize();

    if (!isRemoteMode) {
      if (candidates != null && candidates.isNotEmpty) {
        final items = candidates
            .where((item) => item.kind != MediaKind.folder)
            .toList(growable: false);
        final details = await getDetailedTagsByItems(items);
        return items
            .where(
              (item) => (details[item.id] ?? const <TagWithId>[]).any(
                (tag) =>
                    tag.tag.category == category &&
                    _matchesTagQuery(
                      category,
                      candidateName: tag.tag.name,
                      query: name,
                      partial: partial,
                    ),
              ),
            )
            .map((item) => item.id)
            .toList(growable: false);
      }

      final items = await _localStore.listStoredMediaItems();
      final filteredItems = items
          .where(
            (item) =>
                item.kind != MediaKind.folder &&
                (folderRaw.isEmpty || item.folderRaw == folderRaw),
          )
          .toList(growable: false);
      final details = await getDetailedTagsByItems(filteredItems);
      return filteredItems
          .where(
            (item) => (details[item.id] ?? const <TagWithId>[]).any(
              (tag) =>
                  tag.tag.category == category &&
                  _matchesTagQuery(
                    category,
                    candidateName: tag.tag.name,
                    query: name,
                    partial: partial,
                  ),
            ),
          )
          .map((item) => item.id)
          .toList(growable: false);
    }

    final items = (candidates ?? const <MediaItem>[])
        .where(
          (item) =>
              item.kind != MediaKind.folder &&
              (folderRaw.isEmpty || item.folderRaw == folderRaw),
        )
        .toList(growable: false);
    if (items.isEmpty) {
      return const <String>[];
    }

    if (!partial &&
        (category == TagCategory.artist || category == TagCategory.series)) {
      final matchedIds = await findItemIdsByArtistSeriesInCandidates(
        candidates: items,
        artist: category == TagCategory.artist ? name : null,
        series: category == TagCategory.series ? name : null,
      );
      if (matchedIds.isNotEmpty) {
        return matchedIds;
      }
    }

    final details = await getDetailedTagsByItems(items);
    return items
        .where(
          (item) => (details[item.id] ?? const <TagWithId>[]).any(
            (tag) =>
                tag.tag.category == category &&
                _matchesTagQuery(
                  category,
                  candidateName: tag.tag.name,
                  query: name,
                  partial: partial,
                ),
          ),
        )
        .map((item) => item.id)
        .toList(growable: false);
  }

  Future<List<String>> findItemIdsByArtistSeriesInCandidates({
    required List<MediaItem> candidates,
    String? artist,
    String? series,
  }) async {
    await initialize();

    final items = candidates
        .where((item) => item.kind != MediaKind.folder)
        .toList(growable: false);
    if (items.isEmpty) {
      return const <String>[];
    }

    if (!isRemoteMode) {
      final details = await getDetailedTagsByItems(items);
      return items
          .where(
            (item) => _matchesArtistSeries(
              details[item.id] ?? const <TagWithId>[],
              artist: artist,
              series: series,
            ),
          )
          .map((item) => item.id)
          .toList(growable: false);
    }

    try {
      final remoteIds = await _requireApiClient().searchItemIds(
        artist: artist,
        series: series,
      );
      return await _mapStableIdsToItemIds(items, remoteIds);
    } on MetadataException catch (error, stackTrace) {
      debugPrint(
        '[metadata] remote artist/series search failed: $error\n$stackTrace',
      );
      final details = await getDetailedTagsByItems(items);
      return items
          .where(
            (item) => _matchesArtistSeries(
              details[item.id] ?? const <TagWithId>[],
              artist: artist,
              series: series,
            ),
          )
          .map((item) => item.id)
          .toList(growable: false);
    }
  }

  Future<List<String>> findUntaggedItemIdsInCandidates(
    List<MediaItem> candidates,
  ) async {
    await initialize();

    final items = candidates
        .where((item) => item.kind != MediaKind.folder)
        .toList(growable: false);
    if (items.isEmpty) {
      return const <String>[];
    }

    if (!isRemoteMode) {
      final details = await getDetailedTagsByItems(items);
      return items
          .where((item) => (details[item.id] ?? const <TagWithId>[]).isEmpty)
          .map((item) => item.id)
          .toList(growable: false);
    }

    try {
      final remoteIds = await _requireApiClient().fetchUntaggedIds();
      return await _mapStableIdsToItemIds(items, remoteIds);
    } on MetadataException catch (error, stackTrace) {
      debugPrint(
        '[metadata] remote untagged search failed: $error\n$stackTrace',
      );
      final details = await getDetailedTagsByItems(items);
      return items
          .where((item) => (details[item.id] ?? const <TagWithId>[]).isEmpty)
          .map((item) => item.id)
          .toList(growable: false);
    }
  }

  Future<void> removeTagFromItem(
    String itemId,
    int tagId, {
    MediaItem? item,
  }) async {
    await initialize();

    if (!isRemoteMode) {
      final resolvedItem = item ?? _lookupKnownItem(itemId);
      Tag? removedTag;
      if (resolvedItem != null) {
        final currentTags = await _localStore.listTagsForItem(itemId);
        for (final entry in currentTags) {
          if (entry.tagId == tagId) {
            removedTag = entry.tag;
            break;
          }
        }
      }
      await _localStore.removeTagFromItem(itemId, tagId);
      if (resolvedItem != null) {
        await _replaceHostMirrorTagsForItem(
          resolvedItem,
          excludedTags: removedTag == null ? const <Tag>[] : <Tag>[removedTag],
        );
      }
      return;
    }

    final resolvedItem = item ?? _lookupKnownItem(itemId);
    if (resolvedItem == null) {
      throw const MetadataException('対象アイテムの情報が見つからないため、タグを削除できません');
    }

    final identity = await _idResolver.resolve(resolvedItem);
    final remoteTagId = _remoteTagIdLookup[tagId];
    if (remoteTagId == null) {
      throw const MetadataException('タグ ID を解決できないため、削除できません');
    }

    await _requireApiClient().deleteItemTag(
      identity.stableId,
      remoteTagId,
      identity: identity,
    );
    _remoteTagCache.remove(identity.stableId);
  }

  Future<void> deleteTagMaster(TagWithId tag) async {
    await initialize();

    if (!isRemoteMode) {
      String? remoteTagId = _remoteTagIdLookup[tag.tagId];
      final client = _hostMirrorClient;
      if (client != null && remoteTagId == null) {
        remoteTagId = await _findRemoteMasterTagId(tag.tag);
      }
      if (client != null && remoteTagId != null) {
        try {
          await client.deleteMasterTag(remoteTagId);
        } on MetadataException catch (error, stackTrace) {
          final refreshedRemoteTagId = await _findRemoteMasterTagId(tag.tag);
          if (refreshedRemoteTagId != null &&
              refreshedRemoteTagId != remoteTagId) {
            await client.deleteMasterTag(refreshedRemoteTagId);
          } else if (!_isRemoteNotFoundError(error)) {
            debugPrint(
              '[host-mirror] delete master tag failed: '
              'tag=${tag.tag.category.name}:${tag.tag.name} '
              'remoteTagId=$remoteTagId error=$error\n$stackTrace',
            );
            rethrow;
          }
        }
      }
      await _localStore.deleteTagMaster(tag.tagId);
      _remoteTagIdLookup.remove(tag.tagId);
      _remoteTagCache.clear();
      return;
    }

    var remoteTagId = _remoteTagIdLookup[tag.tagId];
    if (remoteTagId == null) {
      remoteTagId = await _findRemoteMasterTagId(tag.tag);
    }
    if (remoteTagId == null) {
      throw const MetadataException('タグ ID を解決できないため、削除できません');
    }

    final client = _requireApiClient();
    try {
      await client.deleteMasterTag(remoteTagId);
    } on MetadataException catch (error, stackTrace) {
      final refreshedRemoteTagId = await _findRemoteMasterTagId(tag.tag);
      if (refreshedRemoteTagId != null && refreshedRemoteTagId != remoteTagId) {
        remoteTagId = refreshedRemoteTagId;
        await client.deleteMasterTag(remoteTagId);
      } else if (!_isRemoteNotFoundError(error)) {
        debugPrint(
          '[metadata] delete master tag failed: '
          'tag=${tag.tag.category.name}:${tag.tag.name} '
          'remoteTagId=$remoteTagId error=$error\n$stackTrace',
        );
        rethrow;
      }
    }
    _remoteTagIdLookup.remove(tag.tagId);
    _remoteTagCache.clear();
  }

  Future<String?> _findRemoteMasterTagId(Tag tag) async {
    final canonicalTag = _canonicalizeTag(tag);
    try {
      final matches = await _requireApiClient().fetchMasterTags(
        canonicalTag.category,
        contains: canonicalTag.name,
        limit: 500,
      );
      for (final entry in matches) {
        if (entry.tag.category != canonicalTag.category) {
          continue;
        }
        final entryCanonical = _canonicalizeTag(entry.tag);
        if (entryCanonical.name == canonicalTag.name) {
          return entry.rawId;
        }
      }
    } on MetadataException catch (error, stackTrace) {
      debugPrint(
        '[metadata] resolve remote master tag id failed: $error\n$stackTrace',
      );
    }
    return null;
  }

  bool _isRemoteNotFoundError(MetadataException error) {
    final message = error.message.trim().toLowerCase();
    return message.contains('not found') || message.contains('404');
  }

  Future<List<TagWithId>> listTagMasterByCategory(
    TagCategory category, {
    String? contains,
    int limit = 200,
  }) async {
    await initialize();

    if (!isRemoteMode) {
      if (isHostMode) {
        await _syncHostMirrorMasterTags(
          category,
          contains: contains,
          limit: limit,
        );
      }
      final trimmedContains = contains?.trim();
      if (trimmedContains != null &&
          trimmedContains.isNotEmpty &&
          _tagAliasService.supportsCategory(category)) {
        final localTags = await _localStore.listTagMasterByCategory(
          category,
          limit: 5000,
        );
        return localTags
            .where(
              (entry) => _tagAliasService.matchesContains(
                category,
                entry.tag.name,
                trimmedContains,
              ),
            )
            .take(limit)
            .toList(growable: false);
      }
      return _localStore.listTagMasterByCategory(
        category,
        contains: contains,
        limit: limit,
      );
    }

    try {
      final tags = await _requireApiClient().fetchMasterTags(
        category,
        contains: contains,
        limit: limit,
      );
      return tags.map(_toTagWithId).toList(growable: false);
    } on MetadataException catch (error, stackTrace) {
      debugPrint(
        '[metadata] listTagMasterByCategory failed: $error\n$stackTrace',
      );
      return const <TagWithId>[];
    }
  }

  Future<List<Tag>> listTagsByCategory(TagCategory category) async {
    await initialize();

    if (!isRemoteMode) {
      if (!isHostMode) {
        return _localStore.listTagsByCategory(category);
      }
      final masters = await listTagMasterByCategory(category, limit: 500);
      return masters.map((entry) => entry.tag).toList(growable: false);
    }

    final masters = await listTagMasterByCategory(category, limit: 500);
    return masters.map((entry) => entry.tag).toList(growable: false);
  }

  Future<List<Tag>> listLocallyStoredTagsForItem(MediaItem item) async {
    await initialize();
    return _listLocallyStoredTagsForItemInternal(item);
  }

  Future<Map<String, List<Tag>>> listLocallyStoredTagsForItems(
    List<MediaItem> items,
  ) async {
    await initialize();

    final result = <String, List<Tag>>{};
    for (final item in items.where((entry) => entry.kind != MediaKind.folder)) {
      final tags = await _listLocallyStoredTagsForItemInternal(item);
      for (final key in _localItemLookupKeys(item.id)) {
        result[key] = tags;
      }
    }
    return result;
  }

  Future<List<MediaItem>> findMediaItemsByTagGlobal({
    required TagCategory category,
    required String name,
    bool partial = false,
  }) async {
    await initialize();
    if (!isRemoteMode) {
      final items = await _findLocalMediaItemsByTag(
        category: category,
        name: name,
        partial: partial,
      );
      return items.where(_itemStillExists).toList(growable: false);
    }

    return const <MediaItem>[];
  }

  Future<List<MediaItem>> findMediaItemsByTagAcrossFolders({
    required TagCategory category,
    required String name,
    required MediaRepository repo,
    required List<String> folderRaws,
    bool partial = false,
  }) async {
    await initialize();

    if (!isRemoteMode) {
      final items = await _findLocalMediaItemsByTag(
        category: category,
        name: name,
        partial: partial,
      );
      return items.where(_itemStillExists).toList(growable: false);
    }

    final allItems = await _loadAllMediaAcrossFolders(repo, folderRaws);
    final ids = await findItemIdsByTag(
      folderRaw: '',
      category: category,
      name: name,
      partial: partial,
      candidates: allItems,
    );
    final matched = ids.toSet();
    return allItems
        .where((item) => matched.contains(item.id))
        .toList(growable: false);
  }

  Future<List<MediaItem>> _findLocalMediaItemsByTag({
    required TagCategory category,
    required String name,
    required bool partial,
  }) async {
    final out = <MediaItem>[];
    final seen = <String>{};
    for (final query in _searchTermsForCategory(
      category,
      name,
      partial: partial,
    )) {
      final items = await _localStore.findMediaItemsByTagGlobal(
        category: category,
        name: query,
        partial: partial,
      );
      for (final item in items) {
        if (seen.add(item.id)) {
          out.add(item);
        }
      }
    }
    return out;
  }

  Future<Map<String, String>> organizeAppLibrary({
    required String libraryRoot,
  }) async {
    await initialize();

    if (isRemoteMode) {
      final moved = await _requireApiClient().organizeLibrary(libraryRoot);
      _remoteTagCache.clear();
      for (final entry in moved.entries) {
        final before =
            _lookupKnownItem(entry.key) ?? _fallbackMovedItem(entry.key);
        final after = _remapMovedItem(before, entry.value);
        _forgetKnownItem(before);
        rememberItem(after);
        _idResolver.forget(before);
        _idResolver.forget(after);
      }
      return moved;
    }

    final moved = await _localStore.organizeAppLibrary(
      libraryRoot: libraryRoot,
    );
    if (moved.isEmpty) {
      return moved;
    }

    for (final entry in moved.entries) {
      final before =
          _lookupKnownItem(entry.key) ?? _fallbackMovedItem(entry.key);
      final after = _remapMovedItem(before, entry.value);
      _forgetKnownItem(before);
      rememberItem(after);
      _idResolver.forget(before);
      _idResolver.forget(after);
      await _mirrorHostRename(before, after);
    }

    return moved;
  }

  // Repository is responsible for the actual filesystem / remote action.
  // TagService only keeps metadata stores and caches in sync with that result.
  Future<void> handleItemRenamed(MediaItem before, MediaItem after) async {
    await initialize();
    if (before.kind == MediaKind.folder) {
      _forgetKnownItemsUnderPrefix(before.id);
      _forgetKnownItemsUnderPrefix(after.id);
      rememberItem(after);
    } else {
      _forgetKnownItem(before);
      rememberItem(after);
    }

    if (!isRemoteMode) {
      if (before.kind == MediaKind.folder) {
        await _localStore.renameItemsUnderPathPrefix(
          beforePrefix: before.id,
          afterPrefix: after.id,
        );
      } else {
        await _localStore.renameItem(before, after);
      }
      await _mirrorHostRename(before, after);
      return;
    }

    if (before.kind == MediaKind.folder) {
      _remoteTagCache.clear();
    }
    final beforeIdentity = await _idResolver.resolve(before);
    final afterIdentity = await _idResolver.resolve(after);
    _remoteTagCache.remove(beforeIdentity.stableId);
    _remoteTagCache.remove(afterIdentity.stableId);
  }

  Future<void> handleDeletedItems(List<MediaItem> items) async {
    await initialize();
    final targets = items
        .where((item) => item.kind != MediaKind.folder)
        .toList(growable: false);
    if (targets.isEmpty) {
      return;
    }

    if (!isRemoteMode) {
      await _localStore.deleteItemsByIds(
        targets.map((item) => item.id).toList(growable: false),
      );
      await _mirrorHostDelete(targets);
      for (final item in targets) {
        _forgetKnownItem(item);
      }
      return;
    }

    for (final item in targets) {
      final identity = await _idResolver.resolve(item);
      _remoteTagCache.remove(identity.stableId);
      _forgetKnownItem(item);
    }
  }

  Future<void> syncLocalTagsToHost() async {
    await initialize();
    if (!isHostMode) {
      return;
    }

    final client = _hostMirrorClient;
    if (client == null) {
      return;
    }

    try {
      await client.requestRescan();
      final items = await _localStore.listStoredMediaItems();
      for (final item in items) {
        if (item.kind == MediaKind.folder) {
          continue;
        }
        if (!_itemStillExists(item)) {
          continue;
        }
        try {
          await _replaceHostMirrorTagsForItem(item);
        } catch (error, stackTrace) {
          debugPrint(
            '[host-mirror] item sync failed id=${item.id} error=$error',
          );
          debugPrintStack(
            label: '[host-mirror] item sync failed',
            stackTrace: stackTrace,
          );
        }
      }
    } on MetadataException catch (error, stackTrace) {
      debugPrint('[host-mirror] full sync failed: $error\n$stackTrace');
    } catch (error, stackTrace) {
      debugPrint('[host-mirror] unexpected full sync failure: $error');
      debugPrintStack(
        label: '[host-mirror] unexpected full sync failure',
        stackTrace: stackTrace,
      );
    }
  }

  bool _itemStillExists(MediaItem item) {
    if (item.id.startsWith('content://')) {
      return true;
    }
    try {
      if (item.kind == MediaKind.folder) {
        return Directory(item.id).existsSync();
      }
      return File(item.id).existsSync();
    } catch (_) {
      return false;
    }
  }

  Future<void> _replaceHostMirrorTagsForItem(
    MediaItem item, {
    Iterable<Tag> excludedTags = const <Tag>[],
  }) async {
    final client = _hostMirrorClient;
    if (client == null || item.kind == MediaKind.folder) {
      return;
    }

    final excludedKeys = excludedTags
        .map(_tagLookupKey)
        .whereType<String>()
        .toSet();
    await _mergeHostMirrorTagsIntoLocalStore(
      item,
      excludedTagKeys: excludedKeys,
    );
    final currentTags = await _listLocallyStoredTagsForItemInternal(item);
    final tags = currentTags
        .where((tag) {
          final key = _tagLookupKey(tag);
          return key == null || !excludedKeys.contains(key);
        })
        .toList(growable: false);
    final identity = await _idResolver.resolve(item);

    await _runHostMirror(
      () => client.replaceTagsForItem(
        identity.stableId,
        tags,
        identity: identity,
      ),
      retryAfterRescan: true,
    );
  }

  Future<void> _mergeHostMirrorTagsIntoLocalStore(
    MediaItem item, {
    Set<String> excludedTagKeys = const <String>{},
  }) async {
    final client = _hostMirrorClient;
    if (client == null || item.kind == MediaKind.folder) {
      return;
    }

    final localTags = await _listLocallyStoredTagsForItemInternal(item);
    final knownKeys = localTags.map(_tagLookupKey).whereType<String>().toSet();
    final identity = await _idResolver.resolve(item);

    try {
      final remoteTags = await client.fetchItemTags(
        identity.stableId,
        identity: identity,
      );
      final missing = <Tag>[];
      for (final entry in remoteTags) {
        final canonicalTag = _canonicalizeTag(entry.tag);
        final normalizedName = canonicalTag.name.trim();
        if (normalizedName.isEmpty) {
          continue;
        }
        final key = _tagLookupKey(canonicalTag);
        if (key == null ||
            excludedTagKeys.contains(key) ||
            knownKeys.contains(key)) {
          continue;
        }
        knownKeys.add(key);
        missing.add(canonicalTag);
      }

      for (final tag in missing) {
        await _localStore.addTagToItem(item, tag);
      }

      if (missing.isNotEmpty) {
        debugPrint(
          '[host-mirror] hydrated local tags item=${item.id} '
          'added=${missing.map((tag) => '${tag.category.name}:${tag.name}').join(', ')}',
        );
      }
    } on MetadataException catch (error, stackTrace) {
      debugPrint('[host-mirror] hydrate failed: $error');
      debugPrintStack(
        label: '[host-mirror] hydrate stack',
        stackTrace: stackTrace,
      );
    }
  }

  Future<void> _syncHostMirrorMasterTags(
    TagCategory category, {
    String? contains,
    int limit = 200,
  }) async {
    final client = _hostMirrorClient;
    if (client == null) {
      return;
    }

    final trimmedContains = contains?.trim();
    final shouldPrune = trimmedContains == null || trimmedContains.isEmpty;
    final fetchLimit = shouldPrune ? 1000 : limit.clamp(1, 1000);

    try {
      final remoteTags = await client.fetchMasterTags(
        category,
        contains: trimmedContains,
        limit: fetchLimit,
      );
      final remoteKeys = <String>{};

      for (final entry in remoteTags) {
        final key = _tagLookupKey(entry.tag);
        if (key == null) {
          continue;
        }
        remoteKeys.add(key);
        final localId = await _localStore.ensureTagId(entry.tag);
        _remoteTagIdLookup[localId] = entry.rawId;
      }

      if (!shouldPrune) {
        return;
      }

      final localTags = await _localStore.listTagMasterByCategory(
        category,
        limit: fetchLimit,
      );
      for (final localTag in localTags) {
        final key = _tagLookupKey(localTag.tag);
        if (key == null || remoteKeys.contains(key)) {
          continue;
        }
        await _localStore.deleteTagMaster(localTag.tagId);
        _remoteTagIdLookup.remove(localTag.tagId);
      }
    } on MetadataException catch (error, stackTrace) {
      debugPrint('[host-mirror] master tag sync failed: $error\n$stackTrace');
    }
  }

  Future<void> _mirrorHostRename(MediaItem before, MediaItem after) async {
    final client = _hostMirrorClient;
    if (client == null) {
      return;
    }

    final beforeIdentity = await _idResolver.resolve(before);
    final afterIdentity = await _idResolver.resolve(after);
    _remoteTagCache.remove(beforeIdentity.stableId);
    _remoteTagCache.remove(afterIdentity.stableId);
    await _runHostMirror(
      () => client.notifyRename(
        beforeItem: before,
        afterItem: after,
        before: beforeIdentity,
        after: afterIdentity,
      ),
    );
  }

  Future<void> _mirrorHostDelete(List<MediaItem> items) async {
    final client = _hostMirrorClient;
    if (client == null) {
      return;
    }

    final payload = <(MediaItem, ResolvedMediaIdentity)>[];
    for (final item in items) {
      payload.add((item, await _idResolver.resolve(item)));
    }

    await _runHostMirror(() => client.notifyDelete(payload, hardDelete: false));
  }

  Future<void> _runHostMirror(
    Future<void> Function() action, {
    bool retryAfterRescan = false,
  }) async {
    final client = _hostMirrorClient;
    if (client == null) {
      return;
    }

    try {
      await action();
    } on MetadataException catch (error, stackTrace) {
      debugPrint('[host-mirror] sync failed: $error\n$stackTrace');
      if (!retryAfterRescan) {
        return;
      }
      try {
        await client.requestRescan();
        await action();
      } on MetadataException catch (retryError, retryStackTrace) {
        debugPrint('[host-mirror] retry failed: $retryError\n$retryStackTrace');
      }
    }
  }

  RemoteTagApiClient _buildRemoteClient(MetadataSettings settings) {
    final baseUrl = switch (settings.appMode) {
      AppMode.standalone => '',
      AppMode.host => settings.hostLoopbackApiBaseUrl,
      AppMode.client => settings.remoteApiBaseUrl,
    };

    return RemoteTagApiClient(
      baseUrl: baseUrl,
      sourceId: settings.isClientMode ? remoteSourceId(baseUrl, settings.authToken) : null,
      defaultHeadersProvider: () {
        final headers = <String, String>{};
        final token = settings.authToken?.trim();
        if (token != null && token.isNotEmpty) {
          headers['Authorization'] = 'Bearer $token';
        }
        return headers;
      },
    );
  }

  RemoteTagApiClient? get _hostMirrorClient {
    final client = _remoteClient;
    if (!isHostMode || client == null || !client.isConfigured) {
      return null;
    }
    return client;
  }

  RemoteTagApiClient _requireApiClient() {
    final client = _remoteClient;
    if (client == null || !client.isConfigured) {
      throw const MetadataException('API URL が未設定です');
    }
    return client;
  }

  MediaItem? _lookupKnownItem(String itemId) {
    for (final key in _itemLookupKeys(itemId)) {
      final item = _knownItems[key];
      if (item != null) {
        return item;
      }
    }
    return null;
  }

  void _forgetKnownItem(MediaItem item) {
    for (final key in _itemLookupKeys(item.id)) {
      _knownItems.remove(key);
    }
  }

  void _forgetKnownItemsUnderPrefix(String prefix) {
    final normalizedPrefix = prefix.replaceAll('/', '\\').toLowerCase();
    final keys = _knownItems.keys
        .where((key) {
          final normalizedKey = key.replaceAll('/', '\\').toLowerCase();
          return normalizedKey == normalizedPrefix ||
              normalizedKey.startsWith('$normalizedPrefix\\');
        })
        .toList(growable: false);
    for (final key in keys) {
      _knownItems.remove(key);
    }
  }

  List<String> _itemLookupKeys(String raw) {
    return <String>[
      raw,
      raw.replaceAll('\\', '/'),
      raw.replaceAll('/', '\\'),
      raw.toLowerCase(),
      raw.replaceAll('\\', '/').toLowerCase(),
      raw.replaceAll('/', '\\').toLowerCase(),
    ];
  }

  Future<List<RemoteTagRecord>> _loadRemoteTagsForItem(MediaItem item) async {
    late final ResolvedMediaIdentity identity;
    try {
      identity = await _idResolver.resolve(item);
    } catch (error, stackTrace) {
      debugPrint(
        '[metadata] resolve item identity failed: ${item.id}\n$error\n$stackTrace',
      );
      throw MetadataException('メディア識別情報の解決に失敗しました: ${item.displayName}');
    }
    final cached = _remoteTagCache[identity.stableId];
    if (cached != null) {
      return cached;
    }

    final future = _requireApiClient().fetchItemTags(
      identity.stableId,
      identity: identity,
    );
    _remoteTagCache[identity.stableId] = future;
    return future;
  }

  TagWithId _toTagWithId(RemoteTagRecord record) {
    final hashedId = _fnv1a32(record.rawId);
    _remoteTagIdLookup[hashedId] = record.rawId;
    return TagWithId(tagId: hashedId, tag: record.tag);
  }

  int _fnv1a32(String input) {
    const int offset = 0x811C9DC5;
    const int prime = 0x01000193;

    var hash = offset;
    for (final unit in input.codeUnits) {
      hash ^= unit;
      hash = (hash * prime) & 0xFFFFFFFF;
    }
    return hash & 0x7FFFFFFF;
  }

  Future<List<String>> _mapStableIdsToItemIds(
    List<MediaItem> items,
    Set<String> stableIds,
  ) {
    if (stableIds.isEmpty) {
      return Future.value(const <String>[]);
    }

    final matched = <String>[];
    return () async {
      final chunks = _chunkItems(items, 8);
      for (final chunk in chunks) {
        final resolved = await Future.wait(
          chunk.map(
            (item) async => MapEntry(item.id, await _idResolver.resolve(item)),
          ),
        );
        for (final entry in resolved) {
          if (stableIds.contains(entry.value.stableId)) {
            matched.add(entry.key);
          }
        }
      }
      return matched;
    }();
  }

  Tag _canonicalizeTag(Tag tag) {
    return _tagAliasService.canonicalizeTag(tag);
  }

  List<String> _searchTermsForCategory(
    TagCategory category,
    String rawQuery, {
    required bool partial,
  }) {
    final queries = _tagAliasService.equivalentNames(
      category,
      rawQuery,
      partial: partial,
    );
    if (queries.isNotEmpty) {
      return queries;
    }
    final trimmed = rawQuery.trim();
    return trimmed.isEmpty ? const <String>[] : <String>[trimmed];
  }

  bool _matchesTagQuery(
    TagCategory category, {
    required String candidateName,
    required String query,
    bool partial = false,
  }) {
    return _tagAliasService.matchesTagName(
      category,
      candidateName,
      query,
      partial: partial,
    );
  }

  Future<void> _backfillLocalTagAliases() async {
    if (!_tagAliasService.isConfigured) {
      return;
    }

    final touchedItems = <String, MediaItem>{};
    var migratedTagCount = 0;
    var removedAliasCount = 0;

    for (final category in const <TagCategory>[
      TagCategory.series,
      TagCategory.character,
    ]) {
      if (!_tagAliasService.supportsCategory(category)) {
        continue;
      }

      final masters = await _localStore.listTagMasterByCategory(
        category,
        limit: 5000,
      );
      for (final master in masters) {
        final currentName = master.tag.name.trim();
        final canonicalName = _tagAliasService.canonicalizeName(
          category,
          currentName,
        );
        if (currentName.isEmpty ||
            canonicalName.isEmpty ||
            currentName == canonicalName) {
          continue;
        }

        final items = await _localStore.findMediaItemsByTagGlobal(
          category: category,
          name: currentName,
        );
        for (final item in items) {
          await _localStore.addTagToItem(
            item,
            Tag(name: canonicalName, category: category),
          );
          touchedItems[item.id] = item;
          migratedTagCount += 1;
        }
        await _localStore.deleteTagMaster(master.tagId);
        removedAliasCount += 1;
      }
    }

    if (removedAliasCount == 0) {
      return;
    }

    debugPrint(
      '[tag-alias] local backfill completed '
      'removedAliases=$removedAliasCount migratedTags=$migratedTagCount '
      'touchedItems=${touchedItems.length}',
    );

    if (_hostMirrorClient != null) {
      for (final item in touchedItems.values) {
        try {
          await _replaceHostMirrorTagsForItem(item);
        } catch (error, stackTrace) {
          debugPrint(
            '[tag-alias] host mirror sync failed item=${item.id} error=$error',
          );
          debugPrintStack(
            label: '[tag-alias] host mirror sync',
            stackTrace: stackTrace,
          );
        }
      }
    }
  }

  bool _matchesArtistSeries(
    List<TagWithId> tags, {
    String? artist,
    String? series,
  }) {
    final hasArtist =
        artist == null ||
        tags.any(
          (tag) =>
              tag.tag.category == TagCategory.artist &&
              _matchesTagQuery(
                TagCategory.artist,
                candidateName: tag.tag.name,
                query: artist,
              ),
        );
    final hasSeries =
        series == null ||
        tags.any(
          (tag) =>
              tag.tag.category == TagCategory.series &&
              _matchesTagQuery(
                TagCategory.series,
                candidateName: tag.tag.name,
                query: series,
              ),
        );

    return hasArtist && hasSeries;
  }

  Future<List<MediaItem>> _loadAllMediaAcrossFolders(
    MediaRepository repo,
    List<String> folderRaws,
  ) async {
    final all = <MediaItem>[];
    final seen = <String>{};

    for (final folderRaw in folderRaws) {
      final loaded = await repo.listMediaRecursiveFiles(
        FolderHandle(folderRaw),
      );
      for (final item in loaded) {
        if (item.kind == MediaKind.folder) {
          continue;
        }
        if (seen.add(item.id)) {
          all.add(item);
        }
      }
    }

    rememberItems(all);
    return all;
  }

  List<List<MediaItem>> _chunkItems(List<MediaItem> items, int size) {
    final chunks = <List<MediaItem>>[];
    for (var index = 0; index < items.length; index += size) {
      chunks.add(
        items.sublist(
          index,
          (index + size) > items.length ? items.length : (index + size),
        ),
      );
    }
    return chunks;
  }

  Future<List<Tag>> _listLocallyStoredTagsForItemInternal(
    MediaItem item,
  ) async {
    final merged = <String, Tag>{};
    for (final itemId in _localItemLookupKeys(item.id)) {
      final current = await _localStore.listTagsForItem(itemId);
      for (final entry in current) {
        final canonical = _canonicalizeTag(entry.tag);
        final normalizedName = canonical.name.trim();
        if (normalizedName.isEmpty) {
          continue;
        }
        final key =
            '${canonical.category.name}\u0000${normalizedName.toLowerCase()}';
        merged.putIfAbsent(
          key,
          () => Tag(name: normalizedName, category: canonical.category),
        );
      }
    }
    return merged.values.toList(growable: false);
  }

  Set<String> _localItemLookupKeys(String raw) {
    final keys = <String>{..._itemLookupKeys(raw)};
    final normalized = ImportSourceNormalizer.normalizeSingleValue(raw)?.trim();
    if (normalized != null && normalized.isNotEmpty) {
      keys.addAll(_itemLookupKeys(normalized));
    }
    return keys;
  }

  String? _tagLookupKey(Tag tag) {
    final normalizedName = tag.name.trim();
    if (normalizedName.isEmpty) {
      return null;
    }
    return '${tag.category.name}\u0000${normalizedName.toLowerCase()}';
  }

  MediaItem _remapMovedItem(MediaItem before, String nextPath) {
    return MediaItem(
      id: nextPath,
      displayName: p.basename(nextPath),
      kind: before.kind,
      folderRaw: p.dirname(nextPath),
      modified: before.modified,
      sizeBytes: before.sizeBytes,
      tags: before.tags,
    );
  }

  MediaItem _fallbackMovedItem(String path) {
    final lowered = path.toLowerCase();
    final kind = lowered.endsWith('.pdf')
        ? MediaKind.pdf
        : lowered.endsWith('.epub')
        ? MediaKind.epub
        : MediaKind.image;
    DateTime? modified;
    int? sizeBytes;

    try {
      final stat = File(path).statSync();
      modified = stat.modified;
      sizeBytes = stat.size;
    } catch (_) {
      modified = null;
      sizeBytes = null;
    }

    return MediaItem(
      id: path,
      displayName: p.basename(path),
      kind: kind,
      folderRaw: p.dirname(path),
      modified: modified,
      sizeBytes: sizeBytes,
    );
  }
}
