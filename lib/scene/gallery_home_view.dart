// ignore_for_file: file_names, invalid_use_of_protected_member

part of 'gridGallery.dart';

class _HomeShelfScroller extends StatefulWidget {
  final int itemCount;
  final IndexedWidgetBuilder itemBuilder;

  const _HomeShelfScroller({
    required this.itemCount,
    required this.itemBuilder,
  });

  @override
  State<_HomeShelfScroller> createState() => _HomeShelfScrollerState();
}

class _HomeShelfScrollerState extends State<_HomeShelfScroller> {
  final ScrollController _controller = ScrollController();

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scrollbar(
        controller: _controller,
        thumbVisibility: true,
        interactive: true,
        child: ListView.separated(
          controller: _controller,
          padding: const EdgeInsets.only(bottom: Space.x16),
          scrollDirection: Axis.horizontal,
          physics: const AlwaysScrollableScrollPhysics(),
          itemCount: widget.itemCount,
          separatorBuilder: (_, _) => const SizedBox(width: Space.x12),
          itemBuilder: widget.itemBuilder,
        ),
    );
  }
}

class _TileShell extends StatelessWidget {
  final bool loading;
  final IconData icon;
  const _TileShell({
    this.loading = false,
    this.icon = Icons.broken_image_outlined,
  });

  @override
  Widget build(BuildContext context) {
    return Material(
      elevation: 2,
      borderRadius: BorderRadius.circular(Corner.x8),
      child: Center(
        child: loading ? const CircularProgressIndicator() : Icon(icon),
      ),
    );
  }
}

enum _HomeShelfKind {
  recentAdded,
  favorites,
  rating,
  unread,
  bookmarks,
  recentlyViewed,
}

const double _homeShelfCardWidth = 168;

/// Wide enough for the covers that fill a phone or lead a detail pane.
const int _heroThumbWidth = 720;

extension _GalleryHomeView on _GalleryGridPageState {
  Future<Map<String, MediaItem>> _buildHomeItemLookup(
    List<MediaItem> mediaItems,
    Iterable<ReadingProgressEntry> recentProgress, {
    Iterable<String> stableItemIds = const <String>[],
  }) async {
    final itemByVariant = <String, MediaItem>{};
    for (final item in mediaItems) {
      for (final variant in _idVariants(item.id)) {
        itemByVariant.putIfAbsent(variant, () => item);
      }
      final progressLookupKey = _readingProgressLookupKey(
        item.folderRaw,
        item.displayName,
      );
      if (progressLookupKey.isNotEmpty) {
        itemByVariant.putIfAbsent(progressLookupKey, () => item);
      }
    }

    final unresolvedStableIds = <String>{
      ...recentProgress
          .map((entry) => entry.mediaId.trim())
          .where(_looksLikeStableMediaId),
      ...stableItemIds
          .map((entry) => entry.trim())
          .where(_looksLikeStableMediaId),
    }.where((itemId) => !itemByVariant.containsKey(itemId)).toSet();
    if (unresolvedStableIds.isEmpty) {
      return itemByVariant;
    }

    for (final item in mediaItems) {
      try {
        final stableId = (await _homeMediaIdResolver.resolve(item)).stableId;
        itemByVariant.putIfAbsent(stableId, () => item);
        unresolvedStableIds.remove(stableId);
        if (unresolvedStableIds.isEmpty) {
          break;
        }
      } catch (_) {
        continue;
      }
    }

    return itemByVariant;
  }

  List<String> _homeSearchTagsFor(MediaItem item) {
    for (final key in _idVariants(item.id)) {
      final tags = _dbTagsByItemId[key];
      if (tags != null) {
        return tags;
      }
    }
    return const <String>[];
  }

  List<TagWithId> _homeSearchTagDetailsFor(MediaItem item) {
    for (final key in _idVariants(item.id)) {
      final details = _dbTagDetailsByItemId[key];
      if (details != null) {
        return details;
      }
    }
    return const <TagWithId>[];
  }

  bool _homeItemHasReadingProgress(MediaItem item, Set<String> readItemKeys) {
    if (readItemKeys.contains(item.id)) return true;
    for (final variant in _idVariants(item.id)) {
      if (readItemKeys.contains(variant)) return true;
    }
    final lookupKey = _readingProgressLookupKey(
      item.folderRaw,
      item.displayName,
    );
    return lookupKey.isNotEmpty && readItemKeys.contains(lookupKey);
  }

  String _buildHomeSearchCorpusSignature(List<MediaItem> items) {
    var hash = 0x811C9DC5;
    for (final item in items) {
      hash = 0x1fffffff & (hash ^ item.id.hashCode ^ item.displayName.hashCode);
      hash = 0x1fffffff & (hash + item.kind.index + item.folderRaw.hashCode);
    }
    return '${_foldersRaw.length}:$hash:${items.length}';
  }

  Future<List<MediaItem>> _ensureHomeSearchCorpusLoaded() async {
    for (final raw in _foldersRaw) {
      if (_folderItemsCacheRecursive.containsKey(raw)) continue;
      try {
        final list = _filterContentItems(
          await widget.repo.listMediaRecursiveFiles(FolderHandle(raw)),
        );
        _folderItemsCacheRecursive[raw] = list
            .where((item) => item.kind != MediaKind.folder)
            .toList(growable: false);
      } catch (_) {
        _folderItemsCacheRecursive[raw] = const <MediaItem>[];
      }
    }

    final all = <MediaItem>[];
    for (final raw in _foldersRaw) {
      final list = _folderItemsCacheRecursive[raw] ?? const <MediaItem>[];
      all.addAll(list);
    }

    final signature = _buildHomeSearchCorpusSignature(all);
    if (_homeSearchCorpusSignature == signature &&
        _homeSearchCorpus.length == all.length) {
      return _homeSearchCorpus;
    }

    widget.tagService.rememberItems(all);
    final details = await widget.tagService.getDetailedTagsByItems(all);

    final expandedNames = <String, List<String>>{};
    final expandedDetails = <String, List<TagWithId>>{};
    details.forEach((key, value) {
      final names = value
          .map((entry) => entry.tag.name)
          .toList(growable: false);
      for (final variant in _idVariants(key)) {
        expandedNames[variant] = names;
        expandedDetails[variant] = value;
      }
    });

    _homeSearchCorpus = all.toList(growable: false);
    _homeSearchCorpusSignature = signature;
    _dbTagsByItemId = expandedNames;
    _dbTagDetailsByItemId = expandedDetails;
    return _homeSearchCorpus;
  }

  bool _matchHomeQuery(MediaItem item, String qRaw) {
    final q = qRaw.trim().toLowerCase();
    if (q.isEmpty) return true;

    final tokens = q.split(RegExp(r'\s+')).where((e) => e.isNotEmpty).toList();
    final name = item.displayName.toLowerCase();
    final tags = _homeSearchTagsFor(
      item,
    ).map((entry) => entry.toLowerCase()).toList(growable: false);
    final detailedTags = _homeSearchTagDetailsFor(item);

    bool matchToken(String t) {
      if (t == 'untagged' || t == '未分類') {
        return detailedTags.isEmpty;
      }
      if (t == 'お気に入り' || t == 'favorite' || t == 'favorites' || t == 'fav') {
        return _isFavoriteItem(item);
      }
      final ratingMatch = RegExp(
        r'^(?:☆|★|star:|rating:)([345]+)$',
      ).firstMatch(t);
      if (ratingMatch != null) {
        final ratings = ratingMatch.group(1)!.split('').map(int.parse).toSet();
        return ratings.contains(_ratingForItem(item));
      }
      if (t == 'しおり' || t == 'bookmark' || t == 'bookmarked') {
        return _isBookmarkedReadingItem(item);
      }
      final separator = t.indexOf(':');
      if (separator > 0 && separator < t.length - 1) {
        final key = t.substring(0, separator);
        final value = t.substring(separator + 1);
        final category = _tagCategoryForSearchKey(key);
        if (category != null) {
          return detailedTags.any(
            (tag) =>
                tag.tag.category == category &&
                tag.tag.name.toLowerCase().contains(value),
          );
        }
      }

      if (t.startsWith('#')) {
        final needle = t.substring(1);
        if (needle.isEmpty) return true;
        return tags.any((x) => x.contains(needle));
      }

      return name.contains(t) || tags.any((x) => x.contains(t));
    }

    for (final t in tokens) {
      if (!matchToken(t)) return false;
    }
    return true;
  }

  Future<void> _runHomeSearch({
    bool includeAllWhenEmpty = false,
    bool resetPage = true,
  }) async {
    final q = _homeQuery.trim();
    if (!_repoCapabilities.canRecursiveSearch) {
      if (!mounted) return;
      setState(() {
        _homeSearching = false;
        _homeSearchResults = const [];
        _homeSearchErrorMessage = null;
        if (resetPage) _homeSearchPageIndex = 0;
      });
      return;
    }

    if (q.isEmpty && !includeAllWhenEmpty) {
      if (!mounted) return;
      setState(() {
        _homeSearching = false;
        _homeSearchResults = const [];
        _homeSearchErrorMessage = null;
        if (resetPage) _homeSearchPageIndex = 0;
      });
      return;
    }

    if (!mounted) return;
    setState(() {
      _homeSearching = true;
      _homeSearchErrorMessage = null;
    });

    try {
      final all = await _ensureHomeSearchCorpusLoaded();
      await _expandStableRatingsForItems(all);
      final needsProgressForQuery = q
          .toLowerCase()
          .split(RegExp(r'\s+'))
          .any(
            (token) =>
                token == 'しおり' || token == 'bookmark' || token == 'bookmarked',
          );
      if (needsProgressForQuery) {
        await _refreshCurrentPageReadingProgress(all);
      }
      var filtered = q.isEmpty
          ? all.toList(growable: false)
          : all
                .where((item) => _matchHomeQuery(item, q))
                .toList(growable: false);
      final myListKind = _homeDetailedBrowseMyListKind;
      if (myListKind != null) {
        final itemIds = (_homeAllItemsByShelfKind[myListKind] ??
                const <MediaItem>[])
            .map((item) => item.id)
            .toSet();
        filtered = filtered
            .where((item) => itemIds.contains(item.id))
            .toList(growable: false);
      }
      final ratingFilter = _homeRatingFilter;
      if (ratingFilter != null) {
        filtered = filtered
            .where((item) => _ratingForItem(item) == ratingFilter)
            .toList(growable: false);
      }
      if (_sortModeUsesReadingProgress(_homeSearchSortMode)) {
        await _refreshCurrentPageReadingProgress(filtered);
      }
      final sorted = _sortItemsByMode(filtered, sortMode: _homeSearchSortMode);

      if (!mounted) return;
      setState(() {
        _homeSearching = false;
        _homeSearchResults = sorted;
        _homeSearchErrorMessage = null;
        if (sorted.isEmpty) {
          _detailedBrowseSelectedItem = null;
        } else if (_detailedBrowseSelectedItem == null ||
            !sorted.any((item) => item.id == _detailedBrowseSelectedItem!.id)) {
          _detailedBrowseSelectedItem = sorted.first;
        }
        if (resetPage) _homeSearchPageIndex = 0;
      });
    } catch (e, st) {
      _logUiError('home-search', e, st);

      if (!mounted) return;
      setState(() {
        _homeSearching = false;
        _homeSearchResults = const [];
        _homeSearchErrorMessage = '全フォルダ検索でエラーが発生しました: $e';
      });

      ScaffoldMessenger.of(
        context,
      ).showSnackBar(errorSnackBar('全フォルダ検索でエラー: $e'));
    }
  }

  Future<void> _applyDetailedBrowseSortMode(_SortMode value) async {
    if (value == _SortMode.ratingHighFirst) {
      await _reloadRatings();
      await _expandStableRatingsForItems(_homeSearchResults);
    }
    if (_sortModeUsesReadingProgress(value)) {
      await _refreshCurrentPageReadingProgress(_homeSearchResults);
    }
    if (!mounted) return;
    setState(() {
      _homeSearchSortMode = value;
      _homeSearchResults = _sortItemsByMode(
        _homeSearchResults,
        sortMode: _homeSearchSortMode,
      );
      _homeSearchPageIndex = 0;
    });
  }

  Future<void> _applyDetailedBrowseRatingFilter(int? rating) async {
    if (!mounted) return;
    setState(() {
      _homeRatingFilter = rating;
      _homeSearchPageIndex = 0;
    });

    if (rating != null) {
      await _reloadRatings();
      final ratedItems = await widget.tagService
          .listRemoteRatedMediaItems(rating)
          .catchError((_) => null);
      if (!mounted) return;
      if (ratedItems != null) {
        final ratings = Map<String, int>.from(_ratingsById);
        for (final item in ratedItems) {
          for (final variant in _idVariants(item.id)) {
            ratings[variant] = rating;
          }
        }
        setState(() => _ratingsById = ratings);
      }
    }

    await _runHomeSearch(includeAllWhenEmpty: true);
  }

  Future<void> _openDetailedBrowsePage({
    _HomeShelfKind? myListKind,
  }) async {
    if (!_repoCapabilities.canRecursiveSearch) {
      if (!mounted) return;
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(const SnackBar(content: Text('このモードではPDF一覧は未対応です')));
      return;
    }
    if (mounted) {
      setState(() {
        _page = _MainPage.search;
        _homeDetailedBrowseMyListKind = myListKind;
      });
    } else {
      _page = _MainPage.search;
      _homeDetailedBrowseMyListKind = myListKind;
    }
    await _runHomeSearch(includeAllWhenEmpty: true);
  }

  Future<void> _refreshDetailedBrowseIfNeeded() async {
    if (_homeQuery.trim().isNotEmpty || _page == _MainPage.search) {
      await _runHomeSearch(
        includeAllWhenEmpty: _page == _MainPage.search,
        resetPage: false,
      );
    }
  }

  void _handleHomeSearchTextChanged({
    required String value,
    required bool includeAllWhenEmpty,
  }) {
    setState(() {
      _homeQuery = value;
      _homeSearchPageIndex = 0;
    });

    _homeSearchDebounce?.cancel();
    _homeSearchDebounce = Timer(const Duration(milliseconds: 250), () {
      if (!mounted) return;
      _runHomeSearch(includeAllWhenEmpty: includeAllWhenEmpty);
    });
  }

  Widget _buildSharedHomeSearchField({
    required bool includeAllWhenEmpty,
    String? hintText,
  }) {
    return RawAutocomplete<String>(
      textEditingController: _homeSearchCtrl,
      focusNode: _homeSearchFocusNode,
      optionsBuilder: (value) => _homeSeriesSuggestions(value.text),
      displayStringForOption: (option) => option,
      onSelected: _replaceHomeSearchCurrentToken,
      fieldViewBuilder: (context, controller, focusNode, onFieldSubmitted) {
        return TextField(
          controller: controller,
          focusNode: focusNode,
          decoration: InputDecoration(
            prefixIcon: const Icon(Icons.search),
            hintText: hintText ?? 'タイトル / #タグ / お気に入り / ☆3 / artist:xxx',
            isDense: true,
            contentPadding: const EdgeInsets.symmetric(vertical: Space.x12),
            suffixIcon: (_homeQuery.trim().isEmpty)
                ? null
                : IconButton(
                    tooltip: 'クリア',
                    icon: const Icon(Icons.clear),
                    onPressed: () {
                      _homeSearchCtrl.clear();
                      setState(() => _homeQuery = '');
                      _runHomeSearch(includeAllWhenEmpty: includeAllWhenEmpty);
                    },
                  ),
          ),
          textInputAction: TextInputAction.search,
          onTap: () {
            if (_homeSearchCorpusSignature.isEmpty) {
              unawaited(_ensureHomeSearchCorpusLoaded());
            }
          },
          onSubmitted: (_) =>
              _runHomeSearch(includeAllWhenEmpty: includeAllWhenEmpty),
          onChanged: (value) => _handleHomeSearchTextChanged(
            value: value,
            includeAllWhenEmpty: includeAllWhenEmpty,
          ),
        );
      },
      optionsViewBuilder: (context, onSelected, options) {
        final values = options.toList(growable: false);
        return Align(
          alignment: Alignment.topLeft,
          child: Material(
            elevation: 6,
            borderRadius: BorderRadius.circular(Corner.x8),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 420, maxHeight: 260),
              child: ListView.builder(
                padding: EdgeInsets.zero,
                shrinkWrap: true,
                itemCount: values.length,
                itemBuilder: (context, index) {
                  final value = values[index];
                  return ListTile(
                    leading: const Icon(Icons.collections_bookmark_outlined),
                    title: Text(value),
                    onTap: () => onSelected(value),
                  );
                },
              ),
            ),
          ),
        );
      },
    );
  }

  Iterable<String> _homeSeriesSuggestions(String raw) {
    final token = _homeSearchCurrentToken(raw);
    final lower = token.toLowerCase();
    if (lower.isEmpty) return const <String>[];

    const specialQueries = <String>['お気に入り', '☆5', '☆4', '☆3'];
    final specialMatches = specialQueries
        .where((query) => query.toLowerCase().contains(lower))
        .toList(growable: false);
    if (specialMatches.isNotEmpty) {
      return specialMatches;
    }

    final seriesByKey = <String, String>{};
    for (final details in _dbTagDetailsByItemId.values) {
      for (final entry in details) {
        if (entry.tag.category != TagCategory.series) continue;
        final name = entry.tag.name.trim();
        if (name.isEmpty) continue;
        seriesByKey.putIfAbsent(name.toLowerCase(), () => name);
      }
    }

    if (seriesByKey.isEmpty) return const <String>[];
    final needle = lower.startsWith('series:') ? lower.substring(7) : lower;
    return seriesByKey.values
        .where((name) => name.toLowerCase().contains(needle))
        .take(20)
        .map((name) => 'series:${_quoteHomeSearchValue(name)}');
  }

  String _homeSearchCurrentToken(String raw) {
    final selection = _homeSearchCtrl.selection;
    final caret = selection.isValid ? selection.baseOffset : raw.length;
    final safeCaret = caret.clamp(0, raw.length).toInt();
    final before = raw.substring(0, safeCaret);
    final start = before.lastIndexOf(RegExp(r'\s')) + 1;
    final endMatch = RegExp(r'\s').firstMatch(raw.substring(safeCaret));
    final end = endMatch == null ? raw.length : safeCaret + endMatch.start;
    return raw.substring(start, end);
  }

  void _replaceHomeSearchCurrentToken(String option) {
    final text = _homeSearchCtrl.text;
    final selection = _homeSearchCtrl.selection;
    final caret = selection.isValid ? selection.baseOffset : text.length;
    final safeCaret = caret.clamp(0, text.length).toInt();
    final before = text.substring(0, safeCaret);
    final start = before.lastIndexOf(RegExp(r'\s')) + 1;
    final endMatch = RegExp(r'\s').firstMatch(text.substring(safeCaret));
    final end = endMatch == null ? text.length : safeCaret + endMatch.start;
    final next = '${text.substring(0, start)}$option ${text.substring(end)}';
    _homeSearchCtrl.value = TextEditingValue(
      text: next,
      selection: TextSelection.collapsed(offset: start + option.length + 1),
    );
    _handleHomeSearchTextChanged(value: next, includeAllWhenEmpty: true);
  }

  String _quoteHomeSearchValue(String value) {
    final escaped = value.replaceAll('"', r'\"');
    return value.contains(RegExp(r'\s')) ? '"$escaped"' : escaped;
  }

  List<String> _homeSearchValuesForCategory(
    MediaItem item,
    TagCategory category,
  ) {
    final values = <String>[];
    final seen = <String>{};
    for (final entry in _homeSearchTagDetailsFor(item)) {
      if (entry.tag.category != category) {
        continue;
      }
      final trimmed = entry.tag.name.trim();
      if (trimmed.isEmpty) {
        continue;
      }
      final key = trimmed.toLowerCase();
      if (seen.add(key)) {
        values.add(trimmed);
      }
    }
    return values;
  }

  String _formatDetailedBrowseDate(DateTime? value) {
    if (value == null) {
      return '不明';
    }
    final local = value.toLocal();
    final month = local.month.toString().padLeft(2, '0');
    final day = local.day.toString().padLeft(2, '0');
    final hour = local.hour.toString().padLeft(2, '0');
    final minute = local.minute.toString().padLeft(2, '0');
    return '${local.year}/$month/$day $hour:$minute';
  }

  Widget _coverThumb(MediaItem item, {int? maxWidth, bool backdrop = false}) =>
      FutureBuilder<ThumbPair>(
        future: maxWidth == null
            ? _getMediaThumbPair(item)
            : _getMediaThumbPair(item, maxWidth: maxWidth),
        builder: (context, snap) {
          final bytes = snap.data?.front;
          if (backdrop) {
            return CoverBackdrop(image: bytes == null ? null : MemoryImage(bytes));
          }
          if (bytes == null) {
            return ColoredBox(
              color: context.colors.surface,
              child: Center(
                child: Icon(
                  snap.hasError
                      ? Icons.broken_image_outlined
                      : Icons.image_outlined,
                ),
              ),
            );
          }
          return Image.memory(
            bytes,
            fit: BoxFit.cover,
            alignment: Alignment.topCenter,
            gaplessPlayback: true,
          );
        },
      );

  Widget _buildDetailedBrowseGridTile(MediaItem item) {
    final isSelected = _selectedIds.contains(item.id);
    final isBrowseSelected =
        _isWideLayout(context) && _detailedBrowseSelectedItem?.id == item.id;

    return ControllerFocusable(
      debugLabel: 'browse-grid-${item.id}',
      borderRadius: BorderRadius.circular(Corner.x8),
      onLongPress: () {
        if (!_selectMode) {
          _enterSelectMode(item);
        } else {
          _toggleSelect(item);
        }
      },
      onPressed: () async {
        if (_selectMode) {
          _toggleSelect(item);
          return;
        }
        if (_isWideLayout(context)) {
          setState(() => _detailedBrowseSelectedItem = item);
          return;
        }
        await _openDetailFromHome(item);
      },
      child: LibraryMediaCard(
        title: _displayTitleForItem(item),
        subtitle: _creditLine(item),
        preview: _coverThumb(item),
        selected: isSelected || isBrowseSelected,
        showCheck: isSelected,
      ),
    );
  }

  /// 作者 and シリーズ, or the kind of file while neither is known.
  String _creditLine(MediaItem item) {
    final names = [
      for (final category in [TagCategory.artist, TagCategory.series])
        ..._homeSearchValuesForCategory(item, category).take(1),
    ];
    return names.isEmpty
        ? ItemNameService.kindLabel(item)
        : names.join(' · ');
  }

  int _detailedBrowseTotalPages() {
    if (_homeSearchResults.isEmpty) return 0;
    final pageSize = _detailedBrowsePageSize();
    return (_homeSearchResults.length + pageSize - 1) ~/ pageSize;
  }

  int _detailedBrowseClampedPageIndex() {
    final totalPages = _detailedBrowseTotalPages();
    if (totalPages <= 1) return 0;
    return _homeSearchPageIndex.clamp(0, totalPages - 1);
  }

  List<MediaItem> _currentDetailedBrowsePageItems() {
    if (_homeSearchResults.isEmpty) return const <MediaItem>[];

    final pageSize = _detailedBrowsePageSize();
    final pageIndex = _detailedBrowseClampedPageIndex();
    final start = pageIndex * pageSize;
    final end = start + pageSize;

    return _homeSearchResults.sublist(
      start,
      end > _homeSearchResults.length ? _homeSearchResults.length : end,
    );
  }

  Widget _buildDetailedBrowsePager() {
    final pageSize = _detailedBrowsePageSize();
    if (_homeSearchResults.length <= pageSize) {
      return const SizedBox.shrink();
    }

    final totalPages = _detailedBrowseTotalPages();
    final clamped = _detailedBrowseClampedPageIndex();
    final start = clamped * pageSize + 1;
    final end = ((clamped + 1) * pageSize).clamp(0, _homeSearchResults.length);
    final pageItems = _detailedBrowsePagerItems(clamped, totalPages);
    return Padding(
      padding: const EdgeInsets.fromLTRB(Space.x12, Space.x12, Space.x12, Space.x8),
      child: LayoutBuilder(
        builder: (context, constraints) {
          final pager = Wrap(
            alignment: WrapAlignment.end,
            crossAxisAlignment: WrapCrossAlignment.center,
            spacing: Space.x8,
            runSpacing: Space.x8,
            children: [
              _buildDetailedBrowsePagerButton(
                icon: Icons.chevron_left,
                tooltip: '前のページ',
                onTap: clamped > 0
                    ? () => setState(() => _homeSearchPageIndex = clamped - 1)
                    : null,
              ),
              for (final page in pageItems)
                page == null
                    ? const SizedBox(width: 32, child: Center(child: Text('…')))
                    : _buildDetailedBrowsePagerButton(
                        label: '${page + 1}',
                        selected: page == clamped,
                        tooltip: '${page + 1} ページ',
                        onTap: page == clamped
                            ? null
                            : () => setState(
                                () => _homeSearchPageIndex = page,
                              ),
                      ),
              _buildDetailedBrowsePagerButton(
                icon: Icons.chevron_right,
                tooltip: '次のページ',
                onTap: clamped < totalPages - 1
                    ? () => setState(() => _homeSearchPageIndex = clamped + 1)
                    : null,
              ),
              Text(
                '$pageSize / ページ',
                style: Theme.of(context).textTheme.bodySmall,
              ),
            ],
          );
          if (constraints.maxWidth < Breakpoint.medium) {
            return Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('$start-$end / ${_homeSearchResults.length}'),
                const SizedBox(height: Space.x8),
                pager,
              ],
            );
          }
          return Row(
            children: [
              Text('$start-$end / ${_homeSearchResults.length}'),
              const Spacer(),
              pager,
            ],
          );
        },
      ),
    );
  }

  int _detailedBrowsePageSize() =>
      _detailedBrowseCardColumns *
      _GalleryGridPageState._detailedBrowseRowsPerPage;

  List<int?> _detailedBrowsePagerItems(int currentPage, int totalPages) {
    if (totalPages <= 7) {
      return List<int?>.generate(totalPages, (index) => index);
    }
    final pages = <int>{
      0,
      1,
      currentPage - 1,
      currentPage,
      currentPage + 1,
      totalPages - 2,
      totalPages - 1,
    }.where((page) => page >= 0 && page < totalPages).toList()
      ..sort();
    final items = <int?>[];
    for (final page in pages) {
      if (items.isNotEmpty && page - items.last! > 1) items.add(null);
      items.add(page);
    }
    return items;
  }

  Widget _buildDetailedBrowsePagerButton({
    String? label,
    IconData? icon,
    required String tooltip,
    required VoidCallback? onTap,
    bool selected = false,
  }) {
    return Semantics(
      selected: selected,
      child: Tooltip(
        message: tooltip,
        child: TextButton(
          onPressed: onTap,
          style: TextButton.styleFrom(
            foregroundColor: context.colors.text,
            backgroundColor: selected ? context.colors.selected : null,
            disabledForegroundColor: selected
                ? context.colors.primaryText
                : null,
            padding: const EdgeInsets.symmetric(horizontal: Space.x8),
          ),
          child: icon == null
              ? Text(label!)
              : Icon(icon, size: IconSize.x24, semanticLabel: tooltip),
        ),
      ),
    );
  }

  Widget _buildDetailedBrowseDetailPanel() {
    final item = _detailedBrowseSelectedItem;
    if (item == null) {
      return const Center(
        child: Padding(
          padding: EdgeInsets.all(Space.x24),
          child: Text('作品を選択すると詳細を表示します。'),
        ),
      );
    }
    final theme = Theme.of(context);
    final tags = _homeSearchTagsFor(item);
    return Material(
      color: theme.colorScheme.surface,
      child: SafeArea(
        left: false,
        child: SingleChildScrollView(
          padding: EdgeInsets.all(context.pageMargin),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              ClipRRect(
                borderRadius: BorderRadius.circular(Corner.x12),
                child: AspectRatio(
                  aspectRatio: coverAspect,
                  child: _coverThumb(item, maxWidth: _heroThumbWidth),
                ),
              ),
              const SizedBox(height: Space.x16),
              Text(
                _displayTitleForItem(item),
                maxLines: 3,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.titleLarge,
              ),
              const SizedBox(height: Space.x16),
              Row(
                children: [
                  Expanded(
                    child: FilledButton.icon(
                      onPressed: () => _openDetailFromHome(item),
                      icon: const Icon(Icons.play_arrow_rounded),
                      label: const Text('開く'),
                    ),
                  ),
                  const SizedBox(width: Space.x8),
                  IconButton.outlined(
                    tooltip: _isFavoriteItem(item) ? 'お気に入り解除' : 'お気に入り',
                    onPressed: () => _toggleFavorite(item),
                    color: _isFavoriteItem(item) ? context.colors.rating : null,
                    icon: Icon(
                      _isFavoriteItem(item)
                          ? Icons.star_rounded
                          : Icons.star_border_rounded,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: Space.x16),
              Wrap(
                spacing: Space.x8,
                runSpacing: Space.x8,
                children: [
                  Chip(label: Text(ItemNameService.kindLabel(item))),
                  Chip(label: Text(_folderLabelForItem(item))),
                ],
              ),
              const SizedBox(height: Space.x12),
              Text(
                '更新 ${_formatDetailedBrowseDate(item.modified ?? _getUpdatedAt(item))}',
                style: theme.textTheme.bodySmall?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
              const SizedBox(height: Space.x8),
              _buildDetailedBrowseCategorySearchButtons(
                label: '作者',
                searchKey: 'artist',
                values: _homeSearchValuesForCategory(
                  item,
                  TagCategory.artist,
                ),
              ),
              const SizedBox(height: Space.x8),
              _buildDetailedBrowseCategorySearchButtons(
                label: 'シリーズ',
                searchKey: 'series',
                values: _homeSearchValuesForCategory(
                  item,
                  TagCategory.series,
                ),
              ),
              const SizedBox(height: Space.x4),
              if (tags.isNotEmpty) ...[
                const SizedBox(height: Space.x8),
                Text('タグ', style: theme.textTheme.labelLarge),
                const SizedBox(height: Space.x8),
                Wrap(
                  spacing: Space.x8,
                  runSpacing: Space.x8,
                  children: [
                    for (final tag in tags.take(4)) Chip(label: Text(tag)),
                    if (tags.length > 4) Chip(label: Text('+${tags.length - 4}')),
                  ],
                ),
              ],
              const SizedBox(height: Space.x8),
              Text(
                'フォルダ: ${_folderLabelForItem(item)}',
                style: theme.textTheme.bodySmall?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildDetailedBrowseCategorySearchButtons({
    required String label,
    required String searchKey,
    required List<String> values,
  }) {
    if (values.isEmpty) {
      return Text('$label: 未設定');
    }

    return Wrap(
      spacing: Space.x8,
      runSpacing: Space.x4,
      children: values
          .take(3)
          .map(
            (value) => OutlinedButton.icon(
              onPressed: () => _searchDetailedBrowseCategory(searchKey, value),
              icon: const Icon(Icons.search, size: IconSize.x16),
              label: Text('$label: $value'),
            ),
          )
          .toList(growable: false),
    );
  }

  void _searchDetailedBrowseCategory(String searchKey, String value) {
    final query = '$searchKey:${_quoteHomeSearchValue(value)}';
    _homeSearchDebounce?.cancel();
    _homeSearchCtrl.value = TextEditingValue(
      text: query,
      selection: TextSelection.collapsed(offset: query.length),
    );
    setState(() {
      _homeQuery = query;
      _homeSearchPageIndex = 0;
      _detailedBrowseSelectedItem = null;
    });
    unawaited(_runHomeSearch(includeAllWhenEmpty: true));
  }

  Widget _buildDetailedBrowseResultsBody() {
    final shelf = _homeDetailedBrowseMyListKind;
    Widget header() => Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (_librarySearchVisible || _homeQuery.trim().isNotEmpty) ...[
          _buildSharedHomeSearchField(includeAllWhenEmpty: true),
          const SizedBox(height: Space.x12),
        ],
        ChipRow(
          children: [
            if (shelf != null)
              InputChip(
                label: Text(_shelfLabel(shelf)),
                selected: true,
                showCheckmark: false,
                deleteButtonTooltipMessage: 'すべての作品を表示',
                onDeleted: _openDetailedBrowsePage,
              ),
            ..._sortChips(
              selected: _homeSearchSortMode,
              rating: true,
              onSelected: (mode) => unawaited(_applyDetailedBrowseSortMode(mode)),
            ),
            for (final rating in [5, 4, 3])
              FilterChip(
                label: Text('評価$rating'),
                tooltip: '評価$ratingの作品だけを表示',
                selected: _homeRatingFilter == rating,
                onSelected: (on) =>
                    unawaited(_applyDetailedBrowseRatingFilter(on ? rating : null)),
              ),
          ],
        ),
        const SizedBox(height: Space.x8),
        Text('${_homeSearchResults.length}件', style: context.text.bodySmall),
        if (_homeSearching) ...[
          const SizedBox(height: Space.x8),
          const LinearProgressIndicator(),
        ],
      ],
    );

    return LayoutBuilder(
      builder: (context, constraints) {
        final pageItems = _currentDetailedBrowsePageItems();
        final showPager = _homeSearchResults.length > _detailedBrowsePageSize();
        // Same rule as the tap handler, which selects instead of opening.
        final showDetailPane = _isWideLayout(context);
        final listWidth = showDetailPane
            ? constraints.maxWidth - SceneSpace.inspectorWidth
            : constraints.maxWidth;
        final sidePadding = context.pageInsets(listWidth).left;
        final contentWidth = (listWidth - sidePadding * 2)
            .clamp(0.0, double.infinity)
            .toDouble();
        final browseContent = RefreshIndicator(
          onRefresh: _handlePullToRefresh,
          child: CustomScrollView(
            physics: _refreshScrollPhysics,
            cacheExtent: 400,
            slivers: [
              SliverPadding(
                padding: EdgeInsets.fromLTRB(sidePadding, Space.x12, sidePadding, Space.x12),
                sliver: SliverToBoxAdapter(child: header()),
              ),
              if (_homeSearchErrorMessage != null)
                SliverPadding(
                  padding: EdgeInsets.fromLTRB(sidePadding, 0, sidePadding, Space.x12),
                  sliver: SliverToBoxAdapter(
                    child: _buildErrorBody(
                      title: 'PDF一覧の読み込みに失敗しました',
                      message: _homeSearchErrorMessage!,
                      onAction: () => _runHomeSearch(includeAllWhenEmpty: true),
                    ),
                  ),
                )
              else if (!_homeSearching && _homeSearchResults.isEmpty)
                SliverPadding(
                  padding: EdgeInsets.fromLTRB(sidePadding, 0, sidePadding, Space.x12),
                  sliver: SliverToBoxAdapter(
                    child: _buildEmptyBody(
                      title: '表示できる項目がありません',
                      message: _homeQuery.trim().isEmpty
                          ? '登録フォルダ内に表示対象の PDF / 画像がありません。'
                          : '別のキーワード、タグ、お気に入り、☆3〜☆5、artist / series 指定を試してください。',
                    ),
                  ),
                )
              else ...[
                SliverPadding(
                  padding: EdgeInsets.fromLTRB(sidePadding, 0, sidePadding, Space.x12),
                  sliver: SliverGrid(
                    gridDelegate: CoverTile.gridDelegate(
                      context,
                      contentWidth,
                      columns: _detailedBrowseCardColumns,
                    ),
                    delegate: SliverChildBuilderDelegate((context, index) {
                      final item = pageItems[index];
                      return _buildDetailedBrowseGridTile(item);
                    }, childCount: pageItems.length),
                  ),
                ),
                if (showPager)
                  SliverPadding(
                    padding: EdgeInsets.fromLTRB(
                      sidePadding,
                      0,
                      sidePadding,
                      Space.x12,
                    ),
                    sliver: SliverToBoxAdapter(
                      child: _buildDetailedBrowsePager(),
                    ),
                  ),
              ],
            ],
          ),
        );
        if (!showDetailPane) {
          return browseContent;
        }
        return Row(
          children: [
            Expanded(child: browseContent),
            const VerticalDivider(width: 1),
            SizedBox(
              width: SceneSpace.inspectorWidth,
              child: _buildDetailedBrowseDetailPanel(),
            ),
          ],
        );
      },
    );
  }

  bool _isFavoriteItem(MediaItem item) {
    for (final variant in _idVariants(item.id)) {
      if (_favorites.contains(variant)) {
        return true;
      }
      if (_favoriteResolvedIds.contains(variant)) {
        return true;
      }
    }
    return false;
  }

  ReadingProgressEntry? _homeRecentViewEntryForItem(MediaItem item) {
    for (final variant in _idVariants(item.id)) {
      final entry = _homeRecentViewEntriesByItemId[variant];
      if (entry != null) {
        return entry;
      }
    }
    return null;
  }

  DateTime _homeAddedTimestamp(MediaItem item) {
    final updated = item.modified ?? _getUpdatedAt(item);
    if (updated.millisecondsSinceEpoch > 0) {
      return updated;
    }
    return DateTime.fromMillisecondsSinceEpoch(0);
  }

  String _formatHomeDateTime(DateTime? value) {
    if (value == null || value.millisecondsSinceEpoch <= 0) {
      return '日時未取得';
    }
    final local = value.toLocal();
    final month = local.month.toString().padLeft(2, '0');
    final day = local.day.toString().padLeft(2, '0');
    final hour = local.hour.toString().padLeft(2, '0');
    final minute = local.minute.toString().padLeft(2, '0');
    return '${local.year}/$month/$day $hour:$minute';
  }

  Future<List<MediaItem>> _ensureHomeShelfCorpusLoaded() async {
    if (_repoCapabilities.canRecursiveSearch) {
      return _ensureHomeSearchCorpusLoaded();
    }

    for (final raw in _foldersRaw) {
      if (_folderItemsCache.containsKey(raw)) {
        continue;
      }
      try {
        _folderItemsCache[raw] = _filterContentItems(
          await widget.repo.listMedia(FolderHandle(raw)),
        );
      } catch (_) {
        _folderItemsCache[raw] = const <MediaItem>[];
      }
    }

    final all = <MediaItem>[];
    for (final raw in _foldersRaw) {
      final items = _folderItemsCache[raw] ?? const <MediaItem>[];
      all.addAll(items.where((item) => item.kind != MediaKind.folder));
    }

    final signature = _buildHomeSearchCorpusSignature(all);
    if (_homeSearchCorpusSignature == signature &&
        _homeSearchCorpus.length == all.length) {
      return _homeSearchCorpus;
    }

    widget.tagService.rememberItems(all);
    final details = await widget.tagService.getDetailedTagsByItems(all);

    final expandedNames = <String, List<String>>{};
    final expandedDetails = <String, List<TagWithId>>{};
    details.forEach((key, value) {
      final names = value
          .map((entry) => entry.tag.name)
          .toList(growable: false);
      for (final variant in _idVariants(key)) {
        expandedNames[variant] = names;
        expandedDetails[variant] = value;
      }
    });

    _homeSearchCorpus = all.toList(growable: false);
    _homeSearchCorpusSignature = signature;
    _dbTagsByItemId = expandedNames;
    _dbTagDetailsByItemId = expandedDetails;
    return _homeSearchCorpus;
  }

  Future<void> _refreshHomeShowcases() async {
    final loadVersion = ++_homeShowcaseLoadVersion;
    final sw = Stopwatch()..start();
    debugPrint('[home-refresh] start version=$loadVersion');
    if (mounted) {
      setState(() {
        _homeShowcaseLoading = true;
      });
    } else {
      _homeShowcaseLoading = true;
    }
    await SchedulerBinding.instance.endOfFrame;

    try {
      if (_foldersRaw.isEmpty) {
        if (!mounted || loadVersion != _homeShowcaseLoadVersion) {
          return;
        }
        setState(() {
          _homeRecentAddedItems = const <MediaItem>[];
          _homeUnreadItems = const <MediaItem>[];
          _homeFavoriteShowcaseItems = const <MediaItem>[];
          _homeRatingShelfItems = const <MediaItem>[];
          _homeRecentViewedItems = const <MediaItem>[];
          _homeBookmarkedReadingItems = const <MediaItem>[];
          _homeAllItemsByShelfKind =
              <_HomeShelfKind, List<MediaItem>>{};
          _homeRecentViewEntriesByItemId = <String, ReadingProgressEntry>{};
          _homeResumeCard = null;
        });
        return;
      }

      final fetchSw = Stopwatch()..start();
      debugPrint('[home-refresh] remote API fetch start');
      final remoteRatingItemsFuture = widget.tagService
          .listRemoteRatedMediaItems(_homeRatingShelfRating)
          .catchError((_) => null);
      final recentProgress = await _readingProgressService.fetchRecent(
        limit: 5000,
      );
      debugPrint(
        '[home-refresh] remote API fetch end ${fetchSw.elapsedMilliseconds}ms',
      );

      final corpusSw = Stopwatch()..start();
      final allItems = await _ensureHomeShelfCorpusLoaded();
      debugPrint(
        '[home-refresh] home corpus load end ${corpusSw.elapsedMilliseconds}ms',
      );
      final mediaItems = allItems
          .where((item) => item.kind != MediaKind.folder)
          .toList(growable: false);
      final remoteRatingItems = await remoteRatingItemsFuture;

      final buildSw = Stopwatch()..start();
      final addedTimestampByItem = <MediaItem, DateTime>{
        for (final item in mediaItems) item: _homeAddedTimestamp(item),
      };
      int compareHomeAddedDesc(MediaItem a, MediaItem b) {
        return addedTimestampByItem[b]!.compareTo(addedTimestampByItem[a]!);
      }

      final recentAdded = mediaItems.toList(growable: true)
        ..sort(compareHomeAddedDesc);

      final Iterable<String> ratingIds = remoteRatingItems == null
          ? _ratingsById.entries
                .where((entry) => entry.value == _homeRatingShelfRating)
                .map((entry) => entry.key)
          : const <String>[];
      final itemByVariant = await _buildHomeItemLookup(
        mediaItems,
        recentProgress,
        stableItemIds: ratingIds,
      );

      final recentViewedItems = <MediaItem>[];
      final bookmarkedReadingItems = <MediaItem>[];
      final recentViewEntriesByItemId = <String, ReadingProgressEntry>{};
      final readItemKeys = <String>{};
      _HomeResumeCardData? resumeCard;

      for (final entry in recentProgress) {
        final resolved =
            itemByVariant[entry.mediaId] ??
            itemByVariant[_readingProgressLookupKey(
              entry.folderRaw,
              entry.title,
            )];
        if (resolved == null) {
          continue;
        }

        if (!recentViewEntriesByItemId.containsKey(resolved.id)) {
          recentViewedItems.add(resolved);
        }
        recentViewEntriesByItemId[resolved.id] = entry;
        readItemKeys.add(resolved.id);
        readItemKeys.add(entry.mediaId);
        for (final variant in _idVariants(resolved.id)) {
          recentViewEntriesByItemId[variant] = entry;
          readItemKeys.add(variant);
        }
        final lookupKey = _readingProgressLookupKey(
          resolved.folderRaw,
          resolved.displayName,
        );
        if (lookupKey.isNotEmpty) {
          recentViewEntriesByItemId[lookupKey] = entry;
          readItemKeys.add(lookupKey);
        }
        if (entry.isBookmarked &&
            resolved.kind == MediaKind.pdf &&
            ReadingProgressService.shouldShowContinueCard(entry)) {
          bookmarkedReadingItems.add(resolved);
        }

        if (resumeCard == null &&
            resolved.kind == MediaKind.pdf &&
            ReadingProgressService.shouldShowContinueCard(entry)) {
          resumeCard = _HomeResumeCardData(item: resolved, progress: entry);
        }
      }

      final favorites = mediaItems.where(_isFavoriteItem).toList(growable: true)
        ..sort(compareHomeAddedDesc);
      final List<MediaItem> ratingItems;
      if (remoteRatingItems != null) {
        ratingItems = remoteRatingItems;
      } else {
        final ratingItemById = <String, MediaItem>{};
        for (final item in mediaItems) {
          if (_ratingForItem(item) == _homeRatingShelfRating) {
            ratingItemById.putIfAbsent(item.id, () => item);
          }
        }
        for (final id in ratingIds) {
          final item = itemByVariant[id];
          if (item != null) {
            ratingItemById.putIfAbsent(item.id, () => item);
          }
        }
        ratingItems = ratingItemById.values.toList(growable: true)
          ..sort(compareHomeAddedDesc);
      }
      final unreadItems = recentAdded
          .where(
            (item) =>
                item.kind == MediaKind.pdf &&
                !_homeItemHasReadingProgress(item, readItemKeys),
          )
          .toList(growable: false);
      debugPrint(
        '[home-refresh] list build end ${buildSw.elapsedMilliseconds}ms',
      );

      if (!mounted || loadVersion != _homeShowcaseLoadVersion) {
        return;
      }

      setState(() {
        _homeRecentAddedItems = recentAdded.take(10).toList(growable: false);
        _homeUnreadItems = unreadItems.take(10).toList(growable: false);
        _homeFavoriteShowcaseItems = favorites.take(10).toList(growable: false);
        _homeRatingShelfItems = ratingItems.take(10).toList(growable: false);
        _homeRecentViewedItems = recentViewedItems
            .take(10)
            .toList(growable: false);
        _homeBookmarkedReadingItems = bookmarkedReadingItems
            .take(10)
            .toList(growable: false);
        _homeAllItemsByShelfKind = <_HomeShelfKind, List<MediaItem>>{
          _HomeShelfKind.recentAdded: recentAdded,
          _HomeShelfKind.favorites: favorites,
          _HomeShelfKind.rating: ratingItems,
          _HomeShelfKind.unread: unreadItems,
          _HomeShelfKind.bookmarks: bookmarkedReadingItems,
          _HomeShelfKind.recentlyViewed: recentViewedItems,
        };
        _homeRecentViewEntriesByItemId = recentViewEntriesByItemId;
        _homeResumeCard = resumeCard;
      });
    } catch (error, stackTrace) {
      _logUiError('home-showcases', error, stackTrace);
    } finally {
      if (mounted && loadVersion == _homeShowcaseLoadVersion) {
        setState(() => _homeShowcaseLoading = false);
      } else if (loadVersion == _homeShowcaseLoadVersion) {
        _homeShowcaseLoading = false;
      }
      if (loadVersion == _homeShowcaseLoadVersion) {
        debugPrint('[home-refresh] end ${sw.elapsedMilliseconds}ms');
      }
    }
  }

  void _refreshHomeShowcasesAfterFrame(String reason) {
    debugPrint('[home-refresh] scheduled reason=$reason');
    if (mounted) {
      setState(() {
        _homeShowcaseLoading = true;
      });
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      unawaited(_refreshHomeShowcases());
    });
  }

  Widget _buildHomeShelfEmptyState({
    required IconData icon,
    required String title,
    required String message,
  }) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(Space.x16),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(Corner.x12),
        color: Theme.of(context).colorScheme.surfaceContainerHighest,
      ),
      child: Row(
        children: [
          Icon(icon, size: IconSize.x24),
          const SizedBox(width: Space.x12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(title, style: Theme.of(context).textTheme.titleSmall),
                const SizedBox(height: Space.x4),
                Text(
                  message,
                  style: Theme.of(
                    context,
                  ).textTheme.bodySmall?.copyWith(color: context.colors.textSub),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildHomeMediaShelfCard({
    required MediaItem item,
    required VoidCallback onTap,
    String? badge,
    String? subtitle,
    double? progress,
  }) {
    return SizedBox(
      width: _homeShelfCardWidth,
      child: ControllerFocusable(
        debugLabel: 'home-shelf-${item.id}',
        borderRadius: BorderRadius.circular(Corner.x12),
        onPressed: onTap,
        child: LibraryMediaCard(
          title: _displayTitleForItem(item),
          subtitle: subtitle ?? _creditLine(item),
          preview: _coverThumb(item),
          badge: badge,
          progress: progress,
          isFavorite: _isFavoriteItem(item),
          onToggleFavorite: () => _toggleFavorite(item),
          menu: IconButton(
            tooltip: '詳細を見る',
            icon: const Icon(Icons.info_outline),
            onPressed: () => _inspectLibraryItem(item),
          ),
        ),
      ),
    );
  }

  Widget _buildResumeHero(_HomeResumeCardData resume) {
    final item = resume.item;
    final progress = resume.progress;
    final total = progress.totalPages;
    return ControllerFocusable(
      debugLabel: 'home-resume',
      descendantsAreFocusable: true,
      borderRadius: BorderRadius.zero,
      onPressed: () =>
          _openDetailFromHome(item, initialPdfPage: progress.currentPage),
      child: ResumeHero(
        cover: _coverThumb(item, maxWidth: _heroThumbWidth),
        backdrop: _coverThumb(item, backdrop: true),
        title: _displayTitleForItem(item),
        detail: [
          _creditLine(item),
          if (total != null) '全$totalページ',
          '最終閲覧 ${_formatHomeDateTime(progress.lastReadAt)}',
        ].join(' · '),
        progress: progress.progress,
        pageLabel: '${progress.currentPage}ページ',
        onResume: () =>
            _openDetailFromHome(item, initialPdfPage: progress.currentPage),
      ),
    );
  }

  String _shelfLabel(_HomeShelfKind kind) => switch (kind) {
    _HomeShelfKind.recentAdded => '最近追加',
    _HomeShelfKind.favorites => 'お気に入り',
    _HomeShelfKind.rating => '評価$_homeRatingShelfRating',
    _HomeShelfKind.unread => '未読',
    _HomeShelfKind.bookmarks => 'しおり',
    _HomeShelfKind.recentlyViewed => '最近閲覧',
  };

  List<MediaItem> _homeMyListItems(_HomeShelfKind kind) {
    switch (kind) {
      case _HomeShelfKind.favorites:
        return _homeFavoriteShowcaseItems;
      case _HomeShelfKind.unread:
        return _homeUnreadItems;
      case _HomeShelfKind.bookmarks:
        return _homeBookmarkedReadingItems;
      case _HomeShelfKind.recentlyViewed:
        return _homeRecentViewedItems;
      case _HomeShelfKind.rating:
        return _homeRatingShelfItems;
      case _HomeShelfKind.recentAdded:
        return _homeRecentAddedItems;
    }
  }

  Widget _buildHomeMyListItem(
    MediaItem item,
    _HomeShelfKind kind,
  ) {
    final activity = _homeRecentViewEntryForItem(item);
    final page = activity?.currentPage;
    final reading =
        kind == _HomeShelfKind.bookmarks ||
        kind == _HomeShelfKind.recentlyViewed;
    final total = activity?.totalPages;
    return _buildHomeMediaShelfCard(
      item: item,
      badge: switch (kind) {
        _HomeShelfKind.unread || _HomeShelfKind.rating => _shelfLabel(kind),
        _ => null,
      },
      subtitle: reading && page != null
          ? '$page${total == null ? '' : ' / $total'}ページ'
          : null,
      progress: reading ? activity?.progress : null,
      onTap: () => _openDetailFromHome(
        item,
        initialPdfPage:
            (kind == _HomeShelfKind.bookmarks ||
                kind == _HomeShelfKind.recentlyViewed) &&
            item.kind == MediaKind.pdf &&
            page != null
            ? page
            : null,
      ),
    );
  }

  Widget _buildHomeShelfSection({
    required String title,
    required _HomeShelfKind kind,
  }) {
    final items = _homeMyListItems(kind);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SectionTitle(
          title,
          onShowAll: items.isEmpty
              ? null
              : () => _openDetailedBrowsePage(myListKind: kind),
        ),
        if (_homeShowcaseLoading && items.isEmpty)
          const SkeletonGrid(count: 4, label: 'ホームを読み込み中')
        else if (items.isEmpty)
          _buildHomeShelfEmptyState(
            icon: Icons.collections_bookmark_outlined,
            title: '$titleはまだありません',
            message: '作品を追加すると、ここに表示されます。',
          )
        else
          SizedBox(
            height:
                CoverTile.heightOf(context, _homeShelfCardWidth) + Space.x16,
            child: _HomeShelfScroller(
              itemCount: items.length,
              itemBuilder: (context, index) => _buildHomeMyListItem(items[index], kind),
            ),
          ),
      ],
    );
  }

  Widget _buildRedesignedHomeBody() {
    if (_initializing) {
      return _buildRefreshableStatusBody(
        onRefresh: _handlePullToRefresh,
        child: _buildLoadingBody(title: 'ホームを読み込み中', message: 'ライブラリを準備しています。'),
      );
    }
    if (_initializationErrorMessage != null) {
      return _buildRefreshableStatusBody(
        onRefresh: _handlePullToRefresh,
        child: _buildErrorBody(
          title: 'ホームの初期化に失敗しました',
          message: _initializationErrorMessage!,
          onAction: _retryInitialization,
        ),
      );
    }

    final resume = _homeResumeCard;
    final shelves = <Widget>[
      if (_foldersRaw.isEmpty && !_homeShowcaseLoading)
        Card(
          child: Padding(
            padding: EdgeInsets.all(context.cardPadding),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '最初の作品を追加しましょう',
                  style: Theme.of(context).textTheme.titleMedium,
                ),
                const SizedBox(height: Space.x8),
                const Text('フォルダを登録すると、最近追加した作品や読書の続きがここに並びます。'),
                const SizedBox(height: Space.x16),
                FilledButton.icon(
                  onPressed: _addFolder,
                  icon: const Icon(Icons.create_new_folder_outlined),
                  label: Text(_primaryAddActionLabel),
                ),
              ],
            ),
          ),
        ),
      for (final (kind, show) in [
        (_HomeShelfKind.recentlyViewed, _homeRecentViewedItems.isNotEmpty),
        (
          _HomeShelfKind.recentAdded,
          _homeRecentAddedItems.isNotEmpty || _homeShowcaseLoading,
        ),
        (_HomeShelfKind.unread, _homeUnreadItems.isNotEmpty),
        (_HomeShelfKind.favorites, _homeFavoriteShowcaseItems.isNotEmpty),
      ])
        if (show) _buildHomeShelfSection(title: _shelfLabel(kind), kind: kind),
      _buildPdfRangeBookmarkShelf(),
    ];
    return RefreshIndicator(
      onRefresh: _handlePullToRefresh,
      child: LayoutBuilder(
        builder: (context, constraints) {
          final insets = context.pageInsets(constraints.maxWidth);
          return ListView(
            physics: _refreshScrollPhysics,
            padding: EdgeInsets.only(bottom: insets.bottom),
            children: [
              if (_librarySearchVisible || _homeQuery.trim().isNotEmpty)
                Padding(
                  padding: insets,
                  child: _buildHomeSearch(),
                ),
              if (resume != null) _buildResumeHero(resume),
              Padding(
                padding: EdgeInsets.only(
                  left: insets.left,
                  right: insets.right,
                  top: Space.x16,
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    for (final (index, shelf) in shelves.indexed) ...[
                      if (index > 0) const SizedBox(height: Space.x24),
                      shelf,
                    ],
                  ],
                ),
              ),
            ],
          );
        },
      ),
    );
  }

  Widget _buildHomeSearch() => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      _buildSharedHomeSearchField(
        includeAllWhenEmpty: false,
        hintText: 'ライブラリを検索',
      ),
      if (_homeSearching)
        const Padding(
          padding: EdgeInsets.only(top: Space.x12),
          child: LinearProgressIndicator(),
        )
      else if (_homeSearchErrorMessage != null)
        Padding(
          padding: const EdgeInsets.only(top: Space.x16),
          child: Text(
            _homeSearchErrorMessage!,
            style: TextStyle(color: context.colors.danger),
          ),
        )
      else if (_homeQuery.trim().isNotEmpty) ...[
        const SizedBox(height: Space.x8),
        SectionTitle(
          '検索結果 ${_homeSearchResults.length}件',
          onShowAll: _homeSearchResults.isEmpty
              ? null
              : _openDetailedBrowsePage,
        ),
        if (_homeSearchResults.isEmpty)
          const Text('一致する作品はありません。')
        else
          SizedBox(
            height:
                CoverTile.heightOf(context, _homeShelfCardWidth) + Space.x16,
            child: _HomeShelfScroller(
              itemCount: _homeSearchResults.length,
              itemBuilder: (context, index) => _buildHomeMediaShelfCard(
                item: _homeSearchResults[index],
                onTap: () => _openDetailFromHome(_homeSearchResults[index]),
              ),
            ),
          ),
      ],
    ],
  );

  Widget _buildHomeBody() => _buildRedesignedHomeBody();

  Widget _buildHomeSearchGalleryBody() {
    if (_initializing) {
      return _buildRefreshableStatusBody(
        onRefresh: _handlePullToRefresh,
        child: _buildLoadingBody(
          title: '検索の準備中です',
          message: '設定とフォルダ情報を読み込んでいます。',
        ),
      );
    }

    if (_initializationErrorMessage != null) {
      return _buildRefreshableStatusBody(
        onRefresh: _handlePullToRefresh,
        child: _buildErrorBody(
          title: '初期化に失敗しました',
          message: _initializationErrorMessage!,
          onAction: _retryInitialization,
        ),
      );
    }

    if (!_repoCapabilities.canRecursiveSearch) {
      return _buildRefreshableStatusBody(
        onRefresh: _handlePullToRefresh,
        child: _buildEmptyBody(
          title: '全フォルダ検索は利用できません',
          message: 'このモードでは現在のフォルダ内の表示だけが利用できます。',
        ),
      );
    }

    if (!_homeSearching &&
        _homeSearchCorpusSignature.isEmpty &&
        _homeSearchErrorMessage == null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || _page != _MainPage.search || _homeSearching) {
          return;
        }
        _runHomeSearch(includeAllWhenEmpty: true);
      });
    }

    if (_homeSearching) {
      if (_homeSearchResults.isEmpty) {
        return _buildRefreshableStatusBody(
          onRefresh: _handlePullToRefresh,
          child: _buildLoadingBody(
            title: 'PDF一覧を準備しています',
            message: '登録フォルダとタグ情報を読み込んでいます。',
          ),
        );
      }
    }

    if (_homeSearchErrorMessage != null) {
      return _buildDetailedBrowseResultsBody();
    }

    return _buildDetailedBrowseResultsBody();
  }

  Future<void> _openDetailFromHome(
    MediaItem item, {
    int? initialPdfPage,
  }) async {
    final folderRaw = item.folderRaw;

    List<MediaItem> folderItems =
        _folderItemsCache[folderRaw] ??
        (_currentFolderRaw == folderRaw ? _items : const <MediaItem>[]);

    if (folderItems.isEmpty) {
      try {
        folderItems = _filterContentItems(
          await widget.repo.listMedia(FolderHandle(folderRaw)),
        );
        _folderItemsCache[folderRaw] = folderItems;
      } catch (error) {
        if (!mounted) return;
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(errorSnackBar('フォルダの読み込みに失敗しました: $error'));
        return;
      }
    }

    var idx = folderItems.indexWhere((entry) => entry.id == item.id);
    if (idx < 0) {
      try {
        folderItems = _filterContentItems(
          await widget.repo.listMedia(FolderHandle(folderRaw)),
        );
        _folderItemsCache[folderRaw] = folderItems;
        idx = folderItems.indexWhere((entry) => entry.id == item.id);
      } catch (error) {
        if (!mounted) return;
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(errorSnackBar('フォルダ内容の再取得に失敗しました: $error'));
        return;
      }
    }

    if (idx < 0) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        errorSnackBar('ファイルが見つかりません。移動または削除された可能性があります。'),
      );
      return;
    }

    if (!mounted) return;

    final changed = await Navigator.push<bool>(
      context,
      MaterialPageRoute(
        builder: (_) => ImageDetailPage(
          repo: widget.repo,
          tagService: widget.tagService,
          items: folderItems,
          initialIndex: idx,
          initialPdfPage: initialPdfPage,
        ),
      ),
    );

    if (changed == true) {
      _folderItemsCache.remove(folderRaw);
      _folderItemsCacheRecursive.remove(folderRaw);
      await _refreshVisibleContent();
      return;
    }

    _refreshHomeShowcasesAfterFrame('detail-home-pop');
  }

  MediaItem _bookmarkSourceItem(PdfRangeBookmark bookmark) => MediaItem(
    id: bookmark.sourcePath ?? bookmark.mediaId,
    displayName: bookmark.sourceTitle,
    kind: MediaKind.pdf,
    folderRaw: bookmark.folder,
  );

  Future<Uint8List> _loadBookmarkCover(
    PdfRangeBookmarkStore store,
    PdfRangeBookmark bookmark,
  ) async {
    final thumbnail = await store.readThumbnail(bookmark);
    if (thumbnail != null) return thumbnail;
    if (bookmark.hasCopy) return renderBookmarkCover(await store.readPdf(bookmark));
    return widget.repo.renderStaticPageBytes(
      _bookmarkSourceItem(bookmark),
      bookmark.firstPage,
      maxWidth: 320,
    );
  }

  Future<void> _openNativeBookmark(
    BuildContext routeContext,
    PdfRangeBookmarkStore store,
    PdfRangeBookmark bookmark,
  ) async {
    final repo = widget.repo;
    final tagService = widget.tagService;
    final source = _bookmarkSourceItem(bookmark);
    await openSavedBookmark(
      routeContext,
      bookmark,
      loadPdf: () => store.readPdf(bookmark, readSource: () => repo.readPdfSourceBytes(source)),
      openSource: !bookmark.sourceAvailable ? null : (readerContext) async {
        final item = bookmark.sourcePath != null
            ? source
            : (await repo.listMedia(FolderHandle(bookmark.folder)))
                .where((item) => item.id == source.id && item.kind == MediaKind.pdf)
                .firstOrNull;
        if (!readerContext.mounted) return;
        if (item == null) {
          ScaffoldMessenger.of(readerContext).showSnackBar(
            errorSnackBar('元の作品が見つかりません'),
          );
          return;
        }
        await Navigator.of(readerContext).push<void>(
          MaterialPageRoute(
            builder: (_) => ImageDetailPage(
              repo: repo,
              tagService: tagService,
              items: [item],
              initialIndex: 0,
            ),
          ),
        );
      },
    );
    if (mounted && !bookmark.hasCopy) {
      setState(() => _rangeBookmarkShelfRevision++);
    }
  }

  Widget _buildPdfRangeBookmarkShelf() {
    final tagService = widget.tagService;
    return PdfRangeBookmarkShelf(
      scope: (tagService.settings, _homeShowcaseLoadVersion, _rangeBookmarkShelfRevision),
      height: CoverTile.heightOf(context, _homeShelfCardWidth),
      load: () async => (await tagService.pdfRangeBookmarks()).list(),
      onOpenList: _openPdfRangeBookmarks,
      itemBuilder: (context, bookmark) {
        Future<void> open() async {
          final store = await tagService.pdfRangeBookmarks();
          if (context.mounted) await _openNativeBookmark(context, store, bookmark);
        }
        return SizedBox(
          width: _homeShelfCardWidth,
          child: ControllerFocusable(
            debugLabel: 'range-bookmark-${bookmark.key}',
            borderRadius: BorderRadius.circular(Corner.x12),
            onPressed: open,
            child: LibraryMediaCard(
              title: bookmark.title,
              subtitle: bookmark.pageLabel,
              preview: BookmarkCover(
                key: ValueKey((bookmark.key, bookmark.hasCopy)),
                load: () async => _loadBookmarkCover(await tagService.pdfRangeBookmarks(), bookmark),
              ),
            ),
          ),
        );
      },
    );
  }

  Future<void> _openPdfRangeBookmarks() async {
    try {
      final store = await widget.tagService.pdfRangeBookmarks();
      if (!mounted) return;
      await Navigator.of(context).push<void>(
        MaterialPageRoute(
          builder: (_) => PdfRangeBookmarksPage(
            store: store,
            loadThumbnail: (bookmark) => _loadBookmarkCover(store, bookmark),
            onOpenBookmark: (listContext, bookmark) async {
              await _openNativeBookmark(listContext, store, bookmark);
              return true;
            },
          ),
        ),
      );
    } catch (_) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        errorSnackBar('範囲ブックマーク一覧を開けませんでした'),
      );
    }
  }

  Future<void> _refreshAllFavoritesItems() async {
    if (_loadingFavAll) return;
    final remoteItems = await widget.tagService
        .listRemoteFavoriteItems()
        .catchError((_) => null);
    if (remoteItems != null) {
      if (!mounted) return;
      final resolvedFavoriteIds = <String>{};
      for (final item in remoteItems) {
        resolvedFavoriteIds.add(item.id);
        resolvedFavoriteIds.addAll(
          await widget.tagService.favoriteLookupIdsForItem(item),
        );
      }
      if (!mounted) return;
      setState(() {
        _favoriteItemsAll = remoteItems;
        _favoriteResolvedIds = resolvedFavoriteIds;
      });
      return;
    }

    if (_foldersRaw.isEmpty) {
      if (!mounted) return;
      setState(() {
        _favoriteItemsAll = const [];
        _favoriteResolvedIds = <String>{};
      });
      return;
    }

    setState(() => _loadingFavAll = true);

    try {
      for (final raw in _foldersRaw) {
        if (_folderItemsCache.containsKey(raw)) continue;
        final items = _filterContentItems(
          await widget.repo.listMedia(FolderHandle(raw)),
        );
        _folderItemsCache[raw] = items;
      }

      final all = <MediaItem>[];
      final resolvedFavoriteIds = <String>{};
      for (final raw in _foldersRaw) {
        final items = _folderItemsCache[raw] ?? const <MediaItem>[];
        for (final item in items) {
          final lookupIds = await widget.tagService.favoriteLookupIdsForItem(
            item,
          );
          if (lookupIds.any(_favorites.contains)) {
            all.add(item);
            resolvedFavoriteIds.addAll(lookupIds);
          }
        }
      }

      if (!mounted) return;
      setState(() {
        _favoriteItemsAll = all.toList(growable: false);
        _favoriteResolvedIds = resolvedFavoriteIds;
      });
    } finally {
      if (mounted) setState(() => _loadingFavAll = false);
    }
  }
}
