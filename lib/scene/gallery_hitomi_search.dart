part of 'gridGallery.dart';

extension _GalleryGridHitomiSearch on _GalleryGridPageState {
  void _ensureHitomiInitialSearchStarted() {
    if (_hitomiInitialSearchStarted || _hitomiSearchCtrl.text.trim().isEmpty) {
      return;
    }
    _hitomiInitialSearchStarted = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || _page != _MainPage.hitomiSearch || _hitomiSearching) {
        return;
      }
      unawaited(_runHitomiSearch());
    });
  }

  Future<void> _runHitomiSearch() async {
    final query = hitomiQueryWithOrdering(
      _hitomiSearchCtrl.text,
      _hitomiOrderingQuery,
    );
    _hitomiSearchFocusNode.unfocus();
    final loadVersion = ++_hitomiSearchLoadVersion;
    setState(() {
      _hitomiSubmittedQuery = query;
      _hitomiSearching = query.isNotEmpty;
      _hitomiSearchErrorMessage = null;
      _hitomiSearchPageIndex = 0;
      _hitomiSearchTotal = 0;
      _hitomiSearchResults = const <HitomiSearchResult>[];
      _hitomiImportedGalleryIds = <int>{};
      _hitomiImportedTitleKeys = <String>{};
      _hitomiSelectedGalleryIds = <int>{};
      _hitomiSelectedResultsByGalleryId = <int, HitomiSearchResult>{};
    });

    if (query.isNotEmpty) {
      await _loadHitomiSearchPage(0, loadVersion: loadVersion);
    }
  }

  Future<void> _loadHitomiSearchPage(int pageIndex, {int? loadVersion}) async {
    final query = _hitomiSubmittedQuery;
    if (query.isEmpty) return;
    final version = loadVersion ?? ++_hitomiSearchLoadVersion;
    if (loadVersion == null) {
      setState(() {
        _hitomiSearching = true;
        _hitomiSearchErrorMessage = null;
      });
    }
    try {
      final page = await _urlImportDownloaderService.searchHitomiGalleryPage(
        query: query,
        offset: pageIndex * _GalleryGridPageState._hitomiSearchPageSize,
        limit: _GalleryGridPageState._hitomiSearchPageSize,
      );
      if (!mounted || version != _hitomiSearchLoadVersion) return;
      setState(() {
        _hitomiSearching = false;
        _hitomiSearchPageIndex = pageIndex;
        _hitomiSearchResults = page.results;
        _hitomiSearchTotal = page.total;
      });
      unawaited(_refreshHitomiImportedMatches(page.results, version));
    } catch (error, stackTrace) {
      _logUiError('hitomi-search', error, stackTrace);
      if (!mounted || version != _hitomiSearchLoadVersion) return;
      setState(() {
        _hitomiSearching = false;
        _hitomiSearchErrorMessage = '$error';
      });
    }
  }

  Widget _buildHitomiSearchBody() {
    _ensureHitomiInitialSearchStarted();
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
          child: LayoutBuilder(
            builder: (context, constraints) {
              final field = _buildHitomiSearchField();
              final ordering = _buildHitomiOrderingDropdown();
              final search = FilledButton.icon(
                onPressed: _hitomiSearching ? null : _runHitomiSearch,
                icon: const Icon(Icons.search),
                label: const Text('検索'),
              );
              if (constraints.maxWidth < 620) {
                return Column(
                  children: [
                    field,
                    const SizedBox(height: 8),
                    Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [ordering, search],
                    ),
                  ],
                );
              }
              return Row(
                children: [
                  Expanded(child: field),
                  const SizedBox(width: 8),
                  ordering,
                  const SizedBox(width: 8),
                  search,
                ],
              );
            },
          ),
        ),
        if (_hitomiSearching) const LinearProgressIndicator(),
        if (_hitomiSelectedGalleryIds.isNotEmpty)
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
            child: Align(
              alignment: Alignment.centerRight,
              child: FilledButton.icon(
                onPressed: _currentFolderRaw == null
                    ? null
                    : _importSelectedHitomiResults,
                icon: const Icon(Icons.download_outlined),
                label: Text('${_hitomiSelectedGalleryIds.length}件を一括取り込み'),
              ),
            ),
          ),
        Expanded(child: _buildHitomiSearchResults()),
      ],
    );
  }

  Widget _buildHitomiOrderingDropdown() {
    return ValueListenableBuilder<TextEditingValue>(
      valueListenable: _hitomiSearchCtrl,
      builder: (context, value, child) {
        return DropdownButton<String>(
          value: _selectedHitomiOrderingQuery(),
          items: const <DropdownMenuItem<String>>[
            DropdownMenuItem<String>(
              value: 'orderby:date orderbykey:added',
              child: Text('Date Added'),
            ),
            DropdownMenuItem<String>(
              value: 'orderby:datepublished',
              child: Text('Date Published'),
            ),
            DropdownMenuItem<String>(
              value: 'orderby:popular orderbykey:today',
              child: Text('Popular: Today'),
            ),
            DropdownMenuItem<String>(
              value: 'orderby:popular orderbykey:week',
              child: Text('Popular: Week'),
            ),
            DropdownMenuItem<String>(
              value: 'orderby:popular orderbykey:month',
              child: Text('Popular: Month'),
            ),
            DropdownMenuItem<String>(
              value: 'orderby:popular orderbykey:year',
              child: Text('Popular: Year'),
            ),
            DropdownMenuItem<String>(
              value: 'orderby:random',
              child: Text('Random'),
            ),
          ],
          onChanged: (query) {
            if (query == null) return;
            _setHitomiOrderingQuery(query);
          },
        );
      },
    );
  }

  Widget _buildHitomiSearchField() {
    return HitomiSearchField<_HitomiSearchOption>(
      controller: _hitomiSearchCtrl,
      focusNode: _hitomiSearchFocusNode,
      suggestions: _hitomiSuggestionsFor,
      queryFor: (option) => option.query,
      labelFor: (option) => option.label,
      iconFor: (option) => _hitomiSuggestionIcon(option.query),
      namespaceFor: (option) => option.namespace,
      countFor: (option) => option.count,
      onSearch: _runHitomiSearch,
    );
  }

  Widget _buildHitomiSearchResults() {
    final error = _hitomiSearchErrorMessage;
    if (_hitomiSearchResults.isEmpty) {
      if (_hitomiSearching) {
        return const Center(child: Text('検索結果を読み込み中…'));
      }
      if (error != null) {
        return _buildHitomiSearchMessage(
          icon: Icons.error_outline,
          message: error,
        );
      }
      return _buildHitomiSearchMessage(
        icon: Icons.search,
        message: _hitomiSubmittedQuery.isEmpty
            ? '検索タグを入力してください。'
            : '条件に一致する作品がありませんでした。',
      );
    }
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          HitomiSearchPager(
            page: _hitomiSearchPageIndex,
            pageSize: _GalleryGridPageState._hitomiSearchPageSize,
            itemCount: _hitomiSearchResults.length,
            total: _hitomiSearchTotal,
            onPageChanged: _hitomiSearching ? null : _loadHitomiSearchPage,
          ),
          if (error != null)
            Text(
              error,
              style: TextStyle(color: Theme.of(context).colorScheme.error),
            ),
          Expanded(
            child: ListView.separated(
              key: ValueKey<int>(_hitomiSearchPageIndex),
              cacheExtent: 0,
              padding: const EdgeInsets.only(bottom: 16),
              itemCount: _hitomiSearchResults.length,
              separatorBuilder: (_, _) => const SizedBox(height: 8),
              itemBuilder: (_, index) =>
                  _buildHitomiResultCard(_hitomiSearchResults[index]),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildHitomiSearchMessage({
    required IconData icon,
    required String message,
  }) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 40),
            const SizedBox(height: 12),
            Text(message, textAlign: TextAlign.center),
          ],
        ),
      ),
    );
  }

  Widget _buildHitomiResultCard(HitomiSearchResult result) {
    final theme = Theme.of(context);
    final imported = _isHitomiResultImported(result);
    final selected = _hitomiSelectedGalleryIds.contains(result.galleryId);
    return Card(
      margin: EdgeInsets.zero,
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: () => _openHitomiResult(result),
        child: LayoutBuilder(
          builder: (context, constraints) {
            final compact = constraints.maxWidth < 560;
            final stackDetails = constraints.maxWidth < 300;
            final thumbnail = SizedBox(
              width: compact ? 88 : 144,
              height: compact ? 124 : 204,
              child: _buildHitomiThumbnail(result),
            );
            final details = Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  result.title,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.titleMedium?.copyWith(
                    fontWeight: FontWeight.w700,
                  ),
                ),
                const SizedBox(height: 4),
                Text(
                  _hitomiResultSubtitle(result),
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                ),
                const SizedBox(height: 8),
                _buildHitomiResultTags(result),
                const SizedBox(height: 8),
                Wrap(
                  spacing: 4,
                  runSpacing: 4,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    IconButton(
                      tooltip: selected ? '選択解除' : '選択',
                      onPressed: imported
                          ? null
                          : () => _toggleHitomiResultSelection(result),
                      icon: Icon(
                        selected
                            ? Icons.check_circle
                            : Icons.check_circle_outline,
                      ),
                    ),
                    IconButton(
                      tooltip: '開く',
                      onPressed: () => _openHitomiResult(result),
                      icon: const Icon(Icons.open_in_new),
                    ),
                    FilledButton.icon(
                      onPressed: _currentFolderRaw == null || imported
                          ? null
                          : () => _importHitomiResult(result),
                      icon: Icon(
                        imported ? Icons.check_circle : Icons.download_outlined,
                        size: 18,
                      ),
                      label: Text(imported ? '取り込み済み' : '取り込み'),
                    ),
                  ],
                ),
              ],
            );
            return Padding(
              padding: const EdgeInsets.all(12),
              child: stackDetails
                  ? Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        thumbnail,
                        const SizedBox(height: 10),
                        details,
                      ],
                    )
                  : Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        thumbnail,
                        const SizedBox(width: 12),
                        Expanded(child: details),
                      ],
                    ),
            );
          },
        ),
      ),
    );
  }

  Widget _buildHitomiThumbnail(HitomiSearchResult result) {
    final url = result.thumbnailUrl;
    final previewUrlSets = result.previewUrlSets.isEmpty
        ? <List<String>>[
            result.thumbnailUrls.isEmpty && url != null
                ? <String>[url]
                : result.thumbnailUrls,
          ]
        : result.previewUrlSets;
    return _HitomiHoverPreview(urlSets: previewUrlSets);
  }

  Widget _buildHitomiResultTags(HitomiSearchResult result) {
    final tags = <({String label, String query})>[
      for (final value in result.artists.take(2))
        (label: value, query: 'artist:${_hitomiTerm(value)}'),
      for (final value in result.groups.take(2))
        (label: value, query: 'group:${_hitomiTerm(value)}'),
      for (final value in result.series.take(2))
        (label: value, query: 'series:${_hitomiTerm(value)}'),
      for (final value in result.tags)
        (label: value, query: 'tag:${_hitomiTerm(value)}'),
    ];
    if (tags.isEmpty) {
      return const Text('タグ情報はありません');
    }
    return Wrap(
      spacing: 6,
      runSpacing: 6,
      children: [
        for (final tag in tags.take(4))
          ActionChip(
            visualDensity: VisualDensity.compact,
            label: Text(tag.label, overflow: TextOverflow.ellipsis),
            onPressed: () => _appendHitomiSearchTerm(tag.query),
          ),
        if (tags.length > 4)
          Chip(
            visualDensity: VisualDensity.compact,
            label: Text('+${tags.length - 4}'),
          ),
      ],
    );
  }

  String _hitomiResultSubtitle(HitomiSearchResult result) {
    final parts = <String>[
      '#${result.galleryId}',
      if (result.type?.isNotEmpty == true) result.type!,
      if (result.language?.isNotEmpty == true) result.language!,
      if (result.date?.isNotEmpty == true) result.date!,
    ];
    return parts.join(' / ');
  }

  Future<void> _openHitomiResult(HitomiSearchResult result) async {
    final uri = Uri.tryParse(result.galleryUrl);
    if (uri == null) return;
    await launchUrl(uri, mode: LaunchMode.externalApplication);
  }

  Future<void> _importHitomiResult(HitomiSearchResult result) async {
    final folderRaw = _currentFolderRaw;
    if (folderRaw == null) return;
    await _runUrlImport(
      folder: FolderHandle(folderRaw),
      dialogTitle: 'Hitomi を取り込み',
      dialogDescription: '選択した Hitomi ギャラリーを現在のフォルダへ取り込みます。',
      progressTitle: 'Hitomi を取り込み中',
      successLabel: '取り込み',
      initialSourceText: result.galleryUrl,
    );
    unawaited(
      _refreshHitomiImportedMatches(
        _hitomiSearchResults,
        _hitomiSearchLoadVersion,
      ),
    );
  }

  void _toggleHitomiResultSelection(HitomiSearchResult result) {
    setState(() {
      if (!_hitomiSelectedGalleryIds.add(result.galleryId)) {
        _hitomiSelectedGalleryIds.remove(result.galleryId);
        _hitomiSelectedResultsByGalleryId.remove(result.galleryId);
      } else {
        _hitomiSelectedResultsByGalleryId[result.galleryId] = result;
      }
    });
  }

  Future<void> _importSelectedHitomiResults() async {
    final folderRaw = _currentFolderRaw;
    if (folderRaw == null) return;
    final selected = _hitomiSelectedResultsByGalleryId.values.toList(
      growable: false,
    );
    if (selected.isEmpty) return;

    await _runUrlImport(
      folder: FolderHandle(folderRaw),
      dialogTitle: 'Hitomi を一括取り込み',
      dialogDescription:
          '選択した ${selected.length} 件の Hitomi ギャラリーを現在のフォルダへ取り込みます。',
      progressTitle: 'Hitomi を一括取り込み中',
      successLabel: '一括取り込み',
      initialSourceText: selected.map((result) => result.galleryUrl).join('\n'),
    );
    if (!mounted) return;
    setState(() {
      _hitomiSelectedGalleryIds = <int>{};
      _hitomiSelectedResultsByGalleryId = <int, HitomiSearchResult>{};
    });
    unawaited(
      _refreshHitomiImportedMatches(
        _hitomiSearchResults,
        _hitomiSearchLoadVersion,
      ),
    );
  }

  Future<void> _refreshHitomiImportedMatches(
    List<HitomiSearchResult> results,
    int loadVersion,
  ) async {
    if (results.isEmpty) {
      if (!mounted || loadVersion != _hitomiSearchLoadVersion) return;
      setState(() {
        _hitomiImportedGalleryIds = <int>{};
        _hitomiImportedTitleKeys = <String>{};
      });
      return;
    }

    List<MediaItem> items;
    try {
      final libraryFolder = await widget.repo.getAppLibraryFolder();
      items = await widget.repo.listMediaRecursiveFiles(libraryFolder);
    } catch (_) {
      // Imports can temporarily make the repository unavailable. Keep the
      // current badges rather than clearing already-confirmed imports.
      return;
    }
    if (!mounted || loadVersion != _hitomiSearchLoadVersion) return;

    final ids = <int>{};
    final titleKeys = <String>{};
    for (final result in results) {
      final titleKey = _hitomiImportedTitleKey(result.title);
      for (final item in items) {
        if (item.kind == MediaKind.folder) continue;
        if (_hitomiItemMatchesResult(item, result, titleKey: titleKey)) {
          ids.add(result.galleryId);
          if (titleKey.isNotEmpty) {
            titleKeys.add(titleKey);
          }
          break;
        }
      }
    }

    setState(() {
      _hitomiImportedGalleryIds = <int>{..._hitomiImportedGalleryIds, ...ids};
      _hitomiImportedTitleKeys = <String>{
        ..._hitomiImportedTitleKeys,
        ...titleKeys,
      };
    });
  }

  bool _hitomiItemMatchesResult(
    MediaItem item,
    HitomiSearchResult result, {
    required String titleKey,
  }) {
    if (_containsHitomiGalleryId(item.displayName, result.galleryId) ||
        _containsHitomiGalleryId(item.id, result.galleryId)) {
      return true;
    }
    if (titleKey.isEmpty) {
      return false;
    }
    return _hitomiImportedTitleKey(item.displayName) == titleKey;
  }

  bool _containsHitomiGalleryId(String value, int galleryId) {
    return RegExp(
      '(^|[^0-9])${RegExp.escape('$galleryId')}([^0-9]|\$)',
    ).hasMatch(value);
  }

  bool _isHitomiResultImported(HitomiSearchResult result) {
    return _hitomiImportedGalleryIds.contains(result.galleryId) ||
        _hitomiImportedTitleKeys.contains(
          _hitomiImportedTitleKey(result.title),
        );
  }

  String _hitomiImportedTitleKey(String value) {
    return p
        .basenameWithoutExtension(value)
        .trim()
        .toLowerCase()
        .replaceAll(RegExp(r'[\s_\-]+'), ' ');
  }

  Future<Iterable<_HitomiSearchOption>> _hitomiSuggestionsFor(
    String token,
  ) async {
    if (isHitomiOrderingTerm(token)) {
      return const <_HitomiSearchOption>[];
    }
    final dynamicCounts = <String, int>{};
    void addDynamic(String value) {
      dynamicCounts[value] = (dynamicCounts[value] ?? 0) + 1;
    }

    for (final result in _hitomiSearchResults) {
      for (final value in result.artists) {
        addDynamic('artist:${_hitomiTerm(value)}');
      }
      for (final value in result.groups) {
        addDynamic('group:${_hitomiTerm(value)}');
      }
      for (final value in result.series) {
        addDynamic('series:${_hitomiTerm(value)}');
      }
      for (final value in result.characters) {
        addDynamic('character:${_hitomiTerm(value)}');
      }
      for (final value in result.tags) {
        addDynamic('tag:${_hitomiTerm(value)}');
      }
    }

    final dynamicValues =
        dynamicCounts.keys
            .where((value) => _hitomiSuggestionMatches(value, token))
            .toList(growable: false)
          ..sort((a, b) {
            final count = (dynamicCounts[b] ?? 0).compareTo(
              dynamicCounts[a] ?? 0,
            );
            if (count != 0) return count;
            return a.compareTo(b);
          });

    final options = <String, _HitomiSearchOption>{};
    for (final value in _hitomiStaticSuggestions.where(
      (value) => value.toLowerCase().startsWith(token),
    )) {
      options[value] = _HitomiSearchOption.staticValue(value);
    }
    for (final suggestion in await _hitomiRemoteSuggestionsFor(token)) {
      if (!_hitomiSuggestionMatches(suggestion.query, token)) {
        continue;
      }
      options[suggestion.query] = _HitomiSearchOption(
        query: suggestion.query,
        label: suggestion.value,
        namespace: suggestion.namespace,
        count: suggestion.count,
      );
    }
    for (final value in dynamicValues) {
      options.putIfAbsent(value, () => _HitomiSearchOption.staticValue(value));
    }
    return options.values.take(20);
  }

  Future<List<HitomiSearchSuggestion>> _hitomiRemoteSuggestionsFor(
    String token,
  ) async {
    if (token.endsWith(':')) return const [];
    final cacheKey = token.replaceAll('_', ' ');
    final cached = _hitomiSuggestionCache[cacheKey];
    if (cached != null) return cached;
    final text = _hitomiSearchCtrl.text;
    await Future<void>.delayed(const Duration(milliseconds: 180));
    if (!mounted || _hitomiSearchCtrl.text != text) return const [];
    final suggestions = await _urlImportDownloaderService
        .searchHitomiSuggestions(token);
    _hitomiSuggestionCache[cacheKey] = suggestions;
    return suggestions;
  }

  bool _hitomiSuggestionMatches(String value, String token) {
    final lower = value.toLowerCase();
    if (lower.startsWith(token)) return true;
    final separatorIndex = token.indexOf(':');
    if (separatorIndex <= 0) {
      return lower.contains(token);
    }
    final namespace = token.substring(0, separatorIndex);
    final query = token.substring(separatorIndex + 1);
    if (query.isEmpty || !lower.startsWith('$namespace:')) {
      return false;
    }
    return lower.substring(namespace.length + 1).contains(query);
  }

  void _appendHitomiSearchTerm(String term) {
    final text = _hitomiSearchCtrl.text.trim();
    final terms = text.isEmpty
        ? <String>[]
        : text.split(RegExp(r'\s+')).where((value) => value.isNotEmpty);
    if (terms.contains(term)) {
      return;
    }
    final nextText = '${<String>[...terms, term].join(' ')} ';
    _hitomiSearchCtrl.value = TextEditingValue(
      text: nextText,
      selection: TextSelection.collapsed(offset: nextText.length),
    );
  }

  String _selectedHitomiOrderingQuery() {
    final termsInField = _hitomiSearchCtrl.text.toLowerCase().split(
      RegExp(r'\s+'),
    );
    for (final option in _hitomiOrderingOptions) {
      final terms = option.query.split(RegExp(r'\s+'));
      if (terms.every(termsInField.contains)) {
        return option.query;
      }
    }
    return _hitomiOrderingQuery;
  }

  void _setHitomiOrderingQuery(String orderingQuery) {
    final terms = _hitomiSearchCtrl.text
        .trim()
        .split(RegExp(r'\s+'))
        .where((term) => term.isNotEmpty && !isHitomiOrderingTerm(term))
        .toList(growable: false);
    setState(() => _hitomiOrderingQuery = orderingQuery);
    final nextText = terms.join(' ');
    _hitomiSearchCtrl.value = TextEditingValue(
      text: nextText,
      selection: TextSelection.collapsed(offset: nextText.length),
    );
  }

  IconData _hitomiSuggestionIcon(String value) {
    final name = value.split(':').first;
    return switch (name) {
      'artist' => Icons.person_outline,
      'group' => Icons.groups_outlined,
      'series' => Icons.collections_bookmark_outlined,
      'character' => Icons.badge_outlined,
      'language' => Icons.translate,
      'type' => Icons.category_outlined,
      'sortby' || 'orderby' || 'orderbykey' => Icons.sort,
      _ => Icons.sell_outlined,
    };
  }

  String _hitomiTerm(String value) {
    return value.trim().toLowerCase().replaceAll(RegExp(r'\s+'), '_');
  }
}

const List<String> _hitomiStaticSuggestions = <String>[
  'artist:',
  'group:',
  'series:',
  'character:',
  'tag:',
  'female:',
  'male:',
  'language:japanese',
  'language:english',
  'language:chinese',
  'type:manga',
  'type:doujinshi',
  'type:artistcg',
  'sortby:date',
  'sortby:popular',
  'orderbykey:week',
  'orderbykey:month',
  'orderbykey:year',
  'orderbydirection:asc',
  'orderbydirection:desc',
];

const List<_HitomiOrderingOption>
_hitomiOrderingOptions = <_HitomiOrderingOption>[
  _HitomiOrderingOption('Date Added', 'orderby:date orderbykey:added'),
  _HitomiOrderingOption('Date Published', 'orderby:datepublished'),
  _HitomiOrderingOption('Popular: Today', 'orderby:popular orderbykey:today'),
  _HitomiOrderingOption('Popular: Week', 'orderby:popular orderbykey:week'),
  _HitomiOrderingOption('Popular: Month', 'orderby:popular orderbykey:month'),
  _HitomiOrderingOption('Popular: Year', 'orderby:popular orderbykey:year'),
  _HitomiOrderingOption('Random', 'orderby:random'),
];

class _HitomiOrderingOption {
  final String label;
  final String query;

  const _HitomiOrderingOption(this.label, this.query);
}

class _HitomiSearchOption {
  final String query;
  final String label;
  final String? namespace;
  final int? count;

  const _HitomiSearchOption({
    required this.query,
    required this.label,
    this.namespace,
    this.count,
  });

  factory _HitomiSearchOption.staticValue(String value) {
    return _HitomiSearchOption(query: value, label: value);
  }
}

class _HitomiHoverPreview extends StatefulWidget {
  final List<List<String>> urlSets;

  const _HitomiHoverPreview({required this.urlSets});

  @override
  State<_HitomiHoverPreview> createState() => _HitomiHoverPreviewState();
}

class _HitomiHoverPreviewState extends State<_HitomiHoverPreview> {
  bool _showSecondPage = false;

  @override
  void didUpdateWidget(covariant _HitomiHoverPreview oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.urlSets != widget.urlSets) {
      _showSecondPage = false;
    }
  }

  @override
  Widget build(BuildContext context) {
    final pages = widget.urlSets
        .where((urls) => urls.isNotEmpty)
        .take(2)
        .toList(growable: false);
    if (pages.isEmpty) {
      return const DecoratedBox(
        decoration: BoxDecoration(color: Colors.black26),
        child: Icon(Icons.image_not_supported_outlined),
      );
    }
    final canPreviewSecondPage = pages.length > 1;
    return MouseRegion(
      cursor: canPreviewSecondPage
          ? SystemMouseCursors.click
          : MouseCursor.defer,
      onEnter: (_) {
        if (canPreviewSecondPage) {
          setState(() => _showSecondPage = true);
        }
      },
      onExit: (_) {
        if (_showSecondPage) {
          setState(() => _showSecondPage = false);
        }
      },
      child: LayoutBuilder(
        builder: (context, constraints) {
          return ClipRRect(
            borderRadius: BorderRadius.circular(8),
            child: Stack(
              fit: StackFit.expand,
              children: [
                AnimatedSlide(
                  duration: const Duration(milliseconds: 220),
                  curve: Curves.easeOutCubic,
                  offset: Offset(_showSecondPage ? -1 : 0, 0),
                  child: OverflowBox(
                    alignment: Alignment.centerLeft,
                    minWidth:
                        constraints.maxWidth * (canPreviewSecondPage ? 2 : 1),
                    maxWidth:
                        constraints.maxWidth * (canPreviewSecondPage ? 2 : 1),
                    child: SizedBox(
                      width:
                          constraints.maxWidth * (canPreviewSecondPage ? 2 : 1),
                      height: constraints.maxHeight,
                      child: Row(
                        children: [
                          Expanded(
                            child: _HitomiThumbnailImage(urls: pages.first),
                          ),
                          if (canPreviewSecondPage)
                            Expanded(
                              child: _HitomiThumbnailImage(urls: pages[1]),
                            ),
                        ],
                      ),
                    ),
                  ),
                ),
                if (canPreviewSecondPage)
                  Positioned(
                    right: 8,
                    bottom: 8,
                    child: DecoratedBox(
                      decoration: BoxDecoration(
                        color: Colors.black.withValues(alpha: 0.66),
                        borderRadius: BorderRadius.circular(999),
                      ),
                      child: Padding(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 8,
                          vertical: 4,
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            const Icon(Icons.swipe_left_rounded, size: 14),
                            const SizedBox(width: 4),
                            Text(_showSecondPage ? '2枚目' : '表紙'),
                          ],
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          );
        },
      ),
    );
  }
}

class _HitomiThumbnailImage extends StatefulWidget {
  final List<String> urls;

  const _HitomiThumbnailImage({required this.urls});

  @override
  State<_HitomiThumbnailImage> createState() => _HitomiThumbnailImageState();
}

class _HitomiThumbnailImageState extends State<_HitomiThumbnailImage> {
  int _index = 0;

  @override
  void didUpdateWidget(covariant _HitomiThumbnailImage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.urls != widget.urls) {
      _index = 0;
    }
  }

  @override
  Widget build(BuildContext context) {
    final url = _index < widget.urls.length ? widget.urls[_index] : null;
    return DecoratedBox(
      decoration: BoxDecoration(
        color: Theme.of(context).colorScheme.surfaceContainerHighest,
        borderRadius: BorderRadius.circular(6),
      ),
      child: url == null
          ? const Icon(Icons.image_not_supported_outlined)
          : Image.network(
              url,
              headers: const <String, String>{
                'Referer': 'https://hitomi.la/',
                'User-Agent': 'Mozilla/5.0',
              },
              fit: BoxFit.cover,
              cacheWidth: 480,
              filterQuality: FilterQuality.low,
              errorBuilder: (_, _, _) {
                if (_index + 1 < widget.urls.length) {
                  WidgetsBinding.instance.addPostFrameCallback((_) {
                    if (mounted) {
                      setState(() => _index += 1);
                    }
                  });
                  return const Center(child: CircularProgressIndicator());
                }
                return const Icon(Icons.image_not_supported_outlined);
              },
            ),
    );
  }
}
