// ignore_for_file: invalid_use_of_protected_member, file_names

part of 'detailImage.dart';

const double _relatedCoverWidth = 128;

extension _DetailWidgets on _ImageDetailPageState {
  String _basename(String raw) {
    if (raw.trim().isEmpty) return raw;

    // Windows繝代せ縺ｪ繧画怙蠕後・隕∫ｴ
    if (raw.contains('\\') || raw.contains('/')) {
      var s = raw.replaceAll('\\', '/');
      final slash = s.lastIndexOf('/');
      if (slash >= 0 && slash + 1 < s.length) return s.substring(slash + 1);
      return s;
    }

    // Android縺ｮtreeUri縺ｪ縺ｩ縺ｮcontent:// 縺ｮ蝣ｴ蜷・
    try {
      var s = raw;

      // 荳牙屓縺ｻ縺ｩ蝗槭☆縲・
      for (int i = 0; i < 3; i++) {
        if (!s.contains('%')) break;
        s = Uri.decodeComponent(s);
      }

      // primary: 縺ｪ縺ｩ縺ｮ繝懊Μ繝･繝ｼ繝蜷阪ｒ關ｽ縺ｨ縺励※縺ｿ繧九・
      final colon = s.indexOf(':');
      if (colon >= 0) s = s.substring(colon + 1);

      // 譛蠕後・繝代せ隕∫ｴ縺縺・
      s = s.replaceAll('\\', '/');
      final slash = s.lastIndexOf('/');
      if (slash >= 0) s = s.substring(slash + 1);

      return s.trim().isEmpty ? raw : s.trim();
    } catch (_) {
      return raw;
    }
  }

  bool _isWideLayout(BuildContext context) =>
      MediaQuery.sizeOf(context).width >= Breakpoint.xlarge;

  void _closeSidebar() {
    // Drawer陦ｨ遉ｺ譎ゅ・縺ｿ髢峨§繧具ｼ医ョ繧ｹ繧ｯ繝医ャ繝励・蟶ｸ險ｭ繧ｵ繧､繝峨ヰ繝ｼ縺ｧ縺ｯ pop 縺励↑縺・ｼ・
    Navigator.pop(context);
  }

  Widget _withSidebar(BuildContext context, Widget body) {
    return Row(
      children: [
        Expanded(child: body),
        if (!_fullscreen &&
            _isWideLayout(context) &&
            _showInspector &&
            _inReader) ...[
          const VerticalDivider(width: 1),
          SizedBox(
            width: _ImageDetailPageState._kSidebarWidth,
            child: InspectorPane(
              title: '詳細・タグ',
              onClose: () => setState(() => _showInspector = false),
              child: _buildDetail(inPane: true),
            ),
          ),
        ],
      ],
    );
  }

  /// From the details back to the page being read, and from there to the list.
  Future<void> _leaveDetail() async {
    if (_inReader) {
      await _popWithResult();
    } else {
      _tab.animateTo(0);
    }
  }

  void _toggleInspector() {
    if (_isWideLayout(context)) {
      setState(() => _showInspector = !_showInspector);
      if (_showInspector) _ensureDeferredDetailData();
    } else {
      _tab.animateTo(_tab.index == 0 ? 1 : 0);
    }
  }

  PreferredSizeWidget _buildReaderAppBar() {
    final wide = _isWideLayout(context);
    return AppBar(
      title: Text(
        _inReader ? widget.rangeBookmark?.title ?? _displayTitle : '作品の詳細',
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
      ),
      leading: IconButton(
        tooltip: '戻る',
        icon: const Icon(Icons.arrow_back),
        onPressed: _leaveDetail,
      ),
      actions: [
        if (_inReader)
          IconButton(
            tooltip: '詳細・タグ',
            onPressed: _toggleInspector,
            isSelected: wide && _showInspector,
            icon: const Icon(Icons.info_outline),
          ),
        if (wide) ...[
          IconButton(
            tooltip: _isFavorite ? 'お気に入りを解除' : 'お気に入りに追加',
            onPressed: _toggleFavorite,
            icon: Icon(_isFavorite ? Icons.star : Icons.star_outline),
          ),
          if (_isPdf)
            IconButton(
              tooltip: addPdfRangeBookmarkLabel,
              onPressed: _resolvedPdfPageCount == null ? null : _addRangeBookmark,
              icon: const Icon(Icons.bookmark_add_outlined),
            ),
        ],
        Builder(
          builder: (scaffoldContext) => PopupMenuButton<_DetailMenuAction>(
          tooltip: 'その他の操作',
          onSelected: (action) {
            switch (action) {
              case _DetailMenuAction.analyzeImage:
                _openImagePrompt();
              case _DetailMenuAction.referenceGeneration:
                _openReferenceGeneration();
              case _DetailMenuAction.favorite:
                _toggleFavorite();
              case _DetailMenuAction.bookmark:
                _toggleBookmark();
              case _DetailMenuAction.rangeBookmark:
                _addRangeBookmark();
              case _DetailMenuAction.rename:
                _renameCurrentItem();
              case _DetailMenuAction.settings:
                Scaffold.of(scaffoldContext).openDrawer();
              case _DetailMenuAction.delete:
                _deleteCurrentItemWithWarning();
              case _DetailMenuAction.deletePdfPage:
                _deleteCurrentPdfPageWithWarning();
            }
          },
          itemBuilder: (_) => [
            const PopupMenuItem(
              value: _DetailMenuAction.settings,
              child: Text('閲覧設定・フォルダ'),
            ),
            if (_canRenameCurrentItem)
              const PopupMenuItem(
                value: _DetailMenuAction.rename,
                child: Text('名前を変更'),
              ),
            if (!kIsWeb && defaultTargetPlatform == TargetPlatform.windows &&
                (_isPdf || _item.kind == MediaKind.image))
              const PopupMenuItem(
                value: _DetailMenuAction.referenceGeneration,
                child: Text('この画像を参考に生成'),
              ),
            if (_isPdf || _item.kind == MediaKind.image)
              PopupMenuItem(
                value: _DetailMenuAction.analyzeImage,
                child: Text(_isPdf ? 'PDFを画像解析' : '画像解析'),
              ),
            if (!wide) ...[
              PopupMenuItem(
                value: _DetailMenuAction.favorite,
                child: Text(_isFavorite ? 'お気に入りを解除' : 'お気に入りに追加'),
              ),
              if (_isPdf)
                PopupMenuItem(
                  value: _DetailMenuAction.bookmark,
                  child: Text(_isBookmarked ? 'しおりを外す' : 'しおりを挟む'),
                ),
              if (_isPdf)
                PopupMenuItem(
                  value: _DetailMenuAction.rangeBookmark,
                  enabled: _resolvedPdfPageCount != null,
                  child: const Text(addPdfRangeBookmarkLabel),
                ),
            ],
            if (_canDeleteFromLibrary) ...[
              if (_isPdf && widget.repo.capabilities.canEditPdfPages)
                const PopupMenuItem(
                  value: _DetailMenuAction.deletePdfPage,
                  child: Text('現在のページを削除'),
                ),
              const PopupMenuItem(
                value: _DetailMenuAction.delete,
                child: Text('ファイルを削除'),
              ),
            ],
          ],
          ),
        ),
      ],
    );
  }

  Widget _sidebarHeader() {
    final title = _displayTitle;
    return Padding(
      padding: const EdgeInsets.fromLTRB(Space.x16, Space.x16, Space.x16, Space.x12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('詳細メニュー', style: Theme.of(context).textTheme.titleLarge),
          const SizedBox(height: Space.x4),
          Text(
            title,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: Theme.of(context).textTheme.bodySmall,
          ),
        ],
      ),
    );
  }

  Widget _sidebarSectionLabel(String text) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(Space.x16, Space.x16, Space.x16, Space.x8),
      child: Text(
        text,
        style: Theme.of(context).textTheme.labelLarge?.copyWith(
          color: Theme.of(context).colorScheme.secondary,
        ),
      ),
    );
  }

  Widget _buildSidebarListView() {
    return ListView(
      padding: EdgeInsets.zero,
      children: [
        _sidebarHeader(),
        _sidebarSectionLabel('表示設定'),
        SwitchListTile(
          title: const Text('見開き表示 (ON/OFF)'),
          value: _twoPage,
          onChanged: (v) async => _setTwoPageMode(v),
        ),
        ListTile(
          title: const Text('ページの読み方向'),
          trailing: SelectBox(child: DropdownButton<_ReadingDirection>(
            style: context.text.bodyLarge,
            value: _readingDirection,
            items: const [
              DropdownMenuItem(
                value: _ReadingDirection.rightToLeft,
                child: Text('右から左'),
              ),
              DropdownMenuItem(
                value: _ReadingDirection.leftToRight,
                child: Text('左から右'),
              ),
            ],
            onChanged: (value) {
              if (value != null) _setReadingDirection(value);
            },
          )),
        ),
        const Divider(),
        _sidebarSectionLabel('フォルダ'),
        ListTile(
          title: Text(_folder?.raw ?? '\u672a\u9078\u629e'),
          subtitle: Text(
            !widget.repo.capabilities.canPickFolder
                ? '\u30ea\u30e2\u30fc\u30c8\u30e2\u30fc\u30c9\u3067\u306f\u73fe\u5728\u306e\u30d5\u30a9\u30eb\u30c0\u3092\u8868\u793a\u4e2d'
                : '\u8868\u793a\u3059\u308b\u30d5\u30a9\u30eb\u30c0\u306b\u5207\u308a\u66ff\u3048',
          ),
          trailing: const Icon(Icons.folder_open),
          onTap: !widget.repo.capabilities.canPickFolder
              ? null
              : () async {
                  _closeSidebar();
                  final folder = await widget.repo.pickFolder();
                  if (folder == null) return;
                  final items = await widget.repo.listMedia(folder);
                  if (!mounted) return;
                  await _saveLastFolder(folder);
                  setState(() {
                    _folder = folder;
                    _items = items;
                    _index = 0;
                    _page = 1;
                  });
                  _reloadForCurrent();
                },
        ),
      ],
    );
  }

  Drawer _buildSidebar() =>
      Drawer(child: SafeArea(child: _buildSidebarListView()));

  Widget _buildDetail({bool inPane = false}) {
    final item = _item;

    return LayoutBuilder(
      builder: (context, constraints) {
        final insets = inPane
            ? const EdgeInsets.all(Space.x16)
            : context.pageInsets(constraints.maxWidth);
        return CustomScrollView(
          slivers: [
            SliverToBoxAdapter(child: _buildDetailHero(item)),
            SliverPadding(
              padding: _isPdf ? insets.copyWith(bottom: 0) : insets,
              sliver: SliverToBoxAdapter(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    _buildDetailActions(inPane: inPane),
                    const SizedBox(height: Space.x16),
                    _buildRatingSection(),
                    const SizedBox(height: Space.x24),
                    _buildAssignedTagsSection(),
                    if (_tagEditMode) ...[
                      const SizedBox(height: Space.x24),
                      _buildCandidateTagsSection(),
                    ],
                    if (_tags.isNotEmpty || _relatedItemsLoading) ...[
                      const SizedBox(height: Space.x24),
                      _buildRelatedItemsSection(),
                    ],
                    if (_isPdf) ...[
                      const SizedBox(height: Space.x24),
                      const SectionTitle('ページ'),
                    ],
                  ],
                ),
              ),
            ),
            if (_isPdf)
              SliverPadding(
                padding: insets.copyWith(top: 0),
                sliver: _buildPdfThumbGrid(item),
              ),
          ],
        );
      },
    );
  }

  Widget _buildDetailHero(MediaItem item) {
    if (_cover?.$1 != item.id) {
      _cover = (item.id, widget.repo.readThumbPair(item, maxWidth: 720));
    }
    return FutureBuilder<ThumbPair>(
      future: _cover!.$2,
      builder: (context, snapshot) {
        final bytes = snapshot.data?.front;
        final image = bytes == null ? null : MemoryImage(bytes);
        return Stack(
          children: [
            Positioned.fill(child: CoverBackdrop(image: image)),
            Padding(
              padding: const EdgeInsets.all(Space.x16),
              child: Column(
                children: [
                  SizedBox(
                    height: 304,
                    width: double.infinity,
                    child: Center(
                      child: image != null
                          ? ClipRRect(
                              borderRadius: BorderRadius.circular(Corner.x8),
                              child: Image(
                                image: image,
                                fit: BoxFit.contain,
                                gaplessPlayback: true,
                              ),
                            )
                          : snapshot.hasError
                          ? Icon(
                              item.kind == MediaKind.epub
                                  ? Icons.menu_book_outlined
                                  : Icons.broken_image_outlined,
                              color: Scrim.text,
                            )
                          : const CircularProgressIndicator(),
                    ),
                  ),
                  const SizedBox(height: Space.x16),
                  Semantics(
                    header: true,
                    child: SelectableText(
                      ItemNameService.formatMediaTitle(
                        item.displayName,
                        kind: item.kind,
                      ),
                      textAlign: TextAlign.center,
                      style: context.text.titleLarge,
                    ),
                  ),
                  const SizedBox(height: Space.x4),
                  Text(
                    [
                      ItemNameService.kindLabel(item),
                      if (_isPdf) '$_totalPagesページ',
                      _basename(item.folderRaw),
                    ].join(' · '),
                    textAlign: TextAlign.center,
                    style: context.text.bodySmall?.copyWith(color: Scrim.text),
                  ),
                ],
              ),
            ),
          ],
        );
      },
    );
  }

  Widget _buildDetailActions({required bool inPane}) {
    final favorite = OutlinedButton.icon(
      onPressed: _toggleFavorite,
      style: OutlinedButton.styleFrom(
        padding: const EdgeInsets.symmetric(horizontal: Space.x12),
      ),
      icon: Icon(
        _isFavorite ? Icons.star : Icons.star_border,
        color: context.colors.rating,
      ),
      label: Text(_isFavorite ? 'お気に入り済み' : 'お気に入り'),
    );
    // Beside the reader the work is already open.
    if (inPane) return favorite;
    return ActionPair(
      FilledButton.icon(
        onPressed: () => _tab.animateTo(0),
        icon: const Icon(Icons.play_arrow_rounded),
        label: const Text('読む'),
      ),
      favorite,
    );
  }

  Widget _buildRatingSection() => Wrap(
    spacing: Space.x8,
    crossAxisAlignment: WrapCrossAlignment.center,
    children: [
      Padding(
        padding: const EdgeInsets.only(right: Space.x8),
        child: Text('評価', style: context.text.titleSmall),
      ),
      for (final value in const [3, 4, 5])
        ChoiceChip(
          label: Text('$value'),
          selected: _rating == value,
          showCheckmark: false,
          avatar: Icon(
            _rating == value ? Icons.star : Icons.star_border,
            size: IconSize.x16,
            color: context.colors.rating,
          ),
          onSelected: (_) => _setRating(value),
        ),
      if (_rating != null)
        IconButton(
          tooltip: '評価をクリア',
          onPressed: () => _setRating(null),
          icon: const Icon(Icons.clear),
        ),
    ],
  );

  Widget _buildRelatedItemsSection() {
    if (_relatedItemsLoading) {
      return const Padding(
        padding: EdgeInsets.symmetric(vertical: Space.x12),
        child: SkeletonList(count: 2, label: '関連作品を読み込み中'),
      );
    }
    if (_relatedItems.isEmpty) return const SizedBox.shrink();

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const SectionTitle('関連する蔵書'),
        SizedBox(
          height: CoverTile.heightOf(context, _relatedCoverWidth),
          child: ListView.separated(
            scrollDirection: Axis.horizontal,
            clipBehavior: Clip.none,
            itemCount: _relatedItems.length,
            separatorBuilder: (_, _) => const SizedBox(width: Space.x12),
            itemBuilder: (context, index) {
              final related = _relatedItems[index];
              return SizedBox(
                width: _relatedCoverWidth,
                child: CoverTile(
                  title: ItemNameService.formatMediaTitle(
                    related.displayName,
                    kind: related.kind,
                  ),
                  subtitle: ItemNameService.kindLabel(related),
                  onTap: () => _openRelatedItem(related),
                  cover: FutureBuilder<ThumbPair>(
                    future: widget.repo.readThumbPair(related, maxWidth: 240),
                    builder: (context, snapshot) => snapshot.hasData
                        ? Image.memory(
                            snapshot.data!.front,
                            fit: BoxFit.cover,
                            gaplessPlayback: true,
                          )
                        : ColoredBox(
                            color: context.colors.surface,
                            child: Icon(
                              snapshot.hasError
                                  ? Icons.broken_image_outlined
                                  : Icons.image_outlined,
                            ),
                          ),
                  ),
                ),
              );
            },
          ),
        ),
      ],
    );
  }

  Future<void> _openRelatedItem(MediaItem item) async {
    try {
      final items = await widget.repo.listMedia(FolderHandle(item.folderRaw));
      final index = items.indexWhere((entry) => entry.id == item.id);
      if (!mounted || index < 0) return;
      await Navigator.of(context).push<bool>(
        MaterialPageRoute(
          builder: (_) => ImageDetailPage(
            repo: widget.repo,
            tagService: widget.tagService,
            items: items,
            initialIndex: index,
          ),
        ),
      );
    } catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(errorSnackBar('関連作品を開けませんでした: $error'));
    }
  }
}
