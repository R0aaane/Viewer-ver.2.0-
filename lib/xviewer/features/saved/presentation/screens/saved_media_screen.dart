// ignore_for_file: deprecated_member_use

import 'dart:io';

import 'package:file_selector/file_selector.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../../../../app/design_tokens.dart';
import '../../../../core/constants/app_routes.dart';
import '../../../../core/constants/storage_keys.dart';
import '../../../../domain/models/saved_media_record.dart';
import '../../../settings/presentation/providers/app_preferences_controller.dart';
import '../../../settings/presentation/widgets/app_preferences_dialog.dart';
import '../../../../widgets/async_value_view.dart';
import '../../../../widgets/section_empty_view.dart';
import '../providers/saved_media_controller.dart';
import '../widgets/creator_lookup_refresh.dart';
import '../widgets/creator_site_badges.dart';
import '../widgets/saved_media_filter_bar.dart';
import '../../../../../widgets/cover_parts.dart';
import '../../../../../widgets/design_parts.dart';

class SavedMediaScreen extends ConsumerStatefulWidget {
  const SavedMediaScreen({super.key});

  @override
  ConsumerState<SavedMediaScreen> createState() => _SavedMediaScreenState();
}

class _SavedMediaScreenState extends ConsumerState<SavedMediaScreen> {
  static const int _defaultPreferredColumnCount = 2;
  static const int _maxPreferredColumnCount = 5;
  static const double _minTileWidth = 120;
  static const double _gridSpacing = Space.x16;

  late final TextEditingController _tagQueryController;
  int _preferredColumnCount = _defaultPreferredColumnCount;

  @override
  void initState() {
    super.initState();
    _tagQueryController = TextEditingController();
    _loadPreferredColumnCount();
  }

  @override
  void dispose() {
    _tagQueryController.dispose();
    super.dispose();
  }

  Future<void> _showAppPreferencesDialog() async {
    await showDialog<void>(
      context: context,
      builder: (context) => const AppPreferencesDialog(),
    );
  }

  Future<void> _changeSavedImagesDirectory() async {
    final path = await getDirectoryPath(confirmButtonText: 'Use this folder');
    if (path == null || path.trim().isEmpty) {
      return;
    }
    await ref
        .read(savedMediaControllerProvider.notifier)
        .setSavedImagesDirectory(path);
    if (mounted) {
      setState(() {});
    }
  }

  Future<void> _resetSavedImagesDirectory() async {
    await ref
        .read(savedMediaControllerProvider.notifier)
        .resetSavedImagesDirectory();
    if (mounted) {
      setState(() {});
    }
  }

  Future<void> _loadPreferredColumnCount() async {
    final prefs = await SharedPreferences.getInstance();
    final storedValue =
        prefs.getInt(StorageKeys.savedMediaPreferredColumnCount) ??
        _defaultPreferredColumnCount;
    if (!mounted) {
      return;
    }
    setState(() {
      _preferredColumnCount = storedValue
          .clamp(1, _maxPreferredColumnCount)
          .toInt();
    });
  }

  Future<void> _savePreferredColumnCount(int value) async {
    final normalized = value.clamp(1, _maxPreferredColumnCount).toInt();
    if (mounted) {
      setState(() {
        _preferredColumnCount = normalized;
      });
    }

    final prefs = await SharedPreferences.getInstance();
    await prefs.setInt(StorageKeys.savedMediaPreferredColumnCount, normalized);
  }

  int _computeEffectiveColumnCount(double width) {
    // Larger text needs wider tiles, so fewer fit in a row.
    final minTileWidth = MediaQuery.textScalerOf(
      context,
    ).scale(_minTileWidth);
    final availableWidth = (width - context.pageMargin * 2).clamp(
      minTileWidth,
      double.infinity,
    );
    final maxColumnsByWidth =
        ((availableWidth + _gridSpacing) / (minTileWidth + _gridSpacing))
            .floor()
            .clamp(1, _maxPreferredColumnCount);
    return _preferredColumnCount < maxColumnsByWidth
        ? _preferredColumnCount
        : maxColumnsByWidth;
  }

  Future<void> _syncHostImages() async {
    final messenger = ScaffoldMessenger.of(context);
    final count = await ref
        .read(savedMediaControllerProvider.notifier)
        .syncHostSavedImages();
    if (context.mounted) {
      messenger.showSnackBar(
        SnackBar(
          content: Text(
            count == 0
                ? 'Host Xsaved_images に同期対象がありません'
                : 'Host Xsaved_images から $count 件同期しました',
          ),
        ),
      );
    }
  }

  Future<void> _openGalleryApp() async {
    try {
      await ref
          .read(savedMediaControllerProvider.notifier)
          .openGalleryApp();
    } catch (error) {
      if (context.mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(errorSnackBar(error.toString()));
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    // A phone has no room for every button next to the title.
    final narrow = MediaQuery.sizeOf(context).width < Breakpoint.medium;
    final savedState = ref.watch(savedMediaControllerProvider);
    final savedItemsLabel = ref.watch(
      appPreferencesProvider.select((value) => value.savedItemsLabel),
    );
    final filter = ref.watch(savedMediaFilterProvider);
    final authors = ref.watch(savedMediaAuthorsProvider);
    final tags = ref.watch(savedMediaTagsProvider);
    final filteredRecords = ref.watch(savedMediaFilteredRecordsProvider);

    if (_tagQueryController.text != filter.tagQuery) {
      _tagQueryController.value = TextEditingValue(
        text: filter.tagQuery,
        selection: TextSelection.collapsed(offset: filter.tagQuery.length),
      );
    }

    return Scaffold(
      appBar: AppBar(
        title: Text(savedItemsLabel),
        leading: IconButton(
          onPressed: () => context.go(AppRoutes.timeline),
          icon: const Icon(Icons.arrow_back_rounded),
          tooltip: 'Back to timeline',
        ),
        actions: [
          IconButton(
            onPressed: () => refreshCreatorLookups(
              context: context,
              ref: ref,
              records: filteredRecords,
            ),
            icon: const Icon(Icons.refresh_rounded),
            tooltip: 'Search visible creators',
          ),
          if (!narrow)
            IconButton(
            onPressed: _syncHostImages,
            icon: const Icon(Icons.cloud_sync_rounded),
            tooltip: 'Sync host Xsaved_images',
          ),
          PopupMenuButton<String>(
            tooltip: 'Local preview cache folder',
            icon: const Icon(Icons.folder_open_rounded),
            onSelected: (value) {
              switch (value) {
                case 'change':
                  _changeSavedImagesDirectory();
                  break;
                case 'reset':
                  _resetSavedImagesDirectory();
                  break;
              }
            },
            itemBuilder: (context) => [
              PopupMenuItem<String>(
                enabled: false,
                child: FutureBuilder<String>(
                  future: ref
                      .read(savedMediaControllerProvider.notifier)
                      .getStorageDirectory(),
                  builder: (context, snapshot) => Text(
                    'Storage: ${snapshot.data ?? 'Checking...'}',
                    style: context.text.bodySmall,
                  ),
                ),
              ),
              const PopupMenuItem<String>(
                value: 'change',
                child: Text('Change local preview cache'),
              ),
              const PopupMenuItem<String>(
                value: 'reset',
                child: Text('Reset local preview cache'),
              ),
            ],
          ),
          PopupMenuButton<int>(
            tooltip: 'Columns',
            initialValue: _preferredColumnCount,
            onSelected: _savePreferredColumnCount,
            itemBuilder: (context) {
              return List<PopupMenuEntry<int>>.generate(
                _maxPreferredColumnCount,
                (index) {
                  final value = index + 1;
                  return PopupMenuItem<int>(
                    value: value,
                    child: Row(
                      children: [
                        Icon(
                          Icons.grid_view_rounded,
                          size: IconSize.x20,
                          color: Theme.of(context).colorScheme.secondary,
                        ),
                        const SizedBox(width: Space.x12),
                        Text('$value column${value == 1 ? '' : 's'}'),
                      ],
                    ),
                  );
                },
              );
            },
            icon: const Icon(Icons.grid_view_rounded),
          ),
          if (!narrow)
            IconButton(
            onPressed: _openGalleryApp,
            icon: const Icon(Icons.photo_library_outlined),
            tooltip: 'Open gallery app',
          ),
          if (!narrow)
            IconButton(
            onPressed: _showAppPreferencesDialog,
            icon: const Icon(Icons.tune_rounded),
            tooltip: 'Display settings',
          ),
          if (narrow)
            PopupMenuButton<VoidCallback>(
              tooltip: 'More',
              onSelected: (action) => action(),
              itemBuilder: (context) => [
                PopupMenuItem(
                  value: _syncHostImages,
                  child: const Text('Sync host Xsaved_images'),
                ),
                PopupMenuItem(
                  value: _openGalleryApp,
                  child: const Text('Open gallery app'),
                ),
                PopupMenuItem(
                  value: _showAppPreferencesDialog,
                  child: const Text('Display settings'),
                ),
              ],
            ),
        ],
      ),
      body: Column(
        children: [
          // The filters scroll on a short window, so the pictures stay visible.
          ConstrainedBox(
            constraints: BoxConstraints(
              maxHeight: MediaQuery.sizeOf(context).height * 0.5,
            ),
            child: SingleChildScrollView(
              child: Column(
                children: [
                  SavedMediaFilterBar(
                    filter: filter,
                    authors: authors,
                    suggestedTags: tags,
                    tagQueryController: _tagQueryController,
                    onSelectAuthor: (value) {
                      ref.read(savedMediaFilterProvider.notifier).setAuthor(value);
                    },
                    onToggleFavoritesOnly: () {
                      ref.read(savedMediaFilterProvider.notifier).toggleFavoritesOnly();
                    },
                    onTagQueryChanged: (value) {
                      ref.read(savedMediaFilterProvider.notifier).setTagQuery(value);
                    },
                    onClearFilters: () {
                      ref.read(savedMediaFilterProvider.notifier).clear();
                    },
                  ),
                ],
              ),
            ),
          ),
          Expanded(
            child: AsyncValueView(
              value: savedState,
              onRetry: () => ref.invalidate(savedMediaControllerProvider),
              data: (records) {
                if (records.isEmpty) {
                  return SectionEmptyView(
                    title: 'No $savedItemsLabel yet',
                    message: 'Save an image from the timeline screen first.',
                  );
                }

                if (filteredRecords.isEmpty) {
                  return const SectionEmptyView(
                    title: 'No matching items',
                    message:
                        'Try clearing the author, favorites, or tag filters.',
                  );
                }

                return LayoutBuilder(
                  builder: (context, constraints) {
                    final width = constraints.maxWidth.isFinite
                        ? constraints.maxWidth
                        : MediaQuery.sizeOf(context).width;
                    final effectiveColumnCount = _computeEffectiveColumnCount(
                      width,
                    );
                    final compactMode = effectiveColumnCount >= 4;
                    final authorGroups = _buildAuthorGroups(filteredRecords);
                    final childAspectRatio = effectiveColumnCount <= 1
                        ? 1.45
                        : effectiveColumnCount == 2
                        ? 0.92
                        : 0.82;

                    return GridView.builder(
                      padding: EdgeInsets.all(context.pageMargin),
                      gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                        crossAxisCount: effectiveColumnCount,
                        crossAxisSpacing: _gridSpacing,
                        mainAxisSpacing: _gridSpacing,
                        childAspectRatio: childAspectRatio,
                      ),
                      itemCount: authorGroups.length,
                      itemBuilder: (context, index) {
                        final group = authorGroups[index];
                        return _AuthorGroupCard(
                          group: group,
                          compactMode: compactMode,
                          onOpen: () => context.push(
                            AppRoutes.savedAuthorPath(group.authorUsername),
                          ),
                        );
                      },
                    );
                  },
                );
              },
            ),
          ),
        ],
      ),
    );
  }

  List<_AuthorGroup> _buildAuthorGroups(List<SavedMediaRecord> records) {
    final grouped = <String, List<SavedMediaRecord>>{};
    for (final record in records) {
      grouped.putIfAbsent(record.authorUsername, () => []).add(record);
    }

    final groups =
        grouped.entries
            .map((entry) {
              final records = entry.value
                ..sort((a, b) => b.savedAt.compareTo(a.savedAt));
              return _AuthorGroup(authorUsername: entry.key, records: records);
            })
            .toList(growable: false)
          ..sort((a, b) => b.latestSavedAt.compareTo(a.latestSavedAt));

    return groups;
  }
}

class _AuthorGroup {
  const _AuthorGroup({required this.authorUsername, required this.records});

  final String authorUsername;
  final List<SavedMediaRecord> records;

  SavedMediaRecord get coverRecord => records.first;

  DateTime get latestSavedAt => coverRecord.savedAt;
}

class _AuthorGroupCard extends StatelessWidget {
  const _AuthorGroupCard({
    required this.group,
    required this.compactMode,
    required this.onOpen,
  });

  final _AuthorGroup group;
  final bool compactMode;
  final VoidCallback onOpen;

  @override
  Widget build(BuildContext context) {
    final record = group.coverRecord;
    final previewFile = File(record.previewFilePath);
    final theme = Theme.of(context);

    return InkWell(
        borderRadius: BorderRadius.circular(Corner.x12),
        onTap: onOpen,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(Corner.x12),
                  child: Stack(
                    fit: StackFit.expand,
                    children: [
                      previewFile.existsSync()
                          ? Image.file(previewFile, fit: BoxFit.cover)
                          : ColoredBox(
                              color: context.colors.surface,
                              child: Icon(Icons.image_not_supported_outlined),
                            ),
                      Positioned(
                        right: Space.x8,
                        bottom: Space.x8,
                        child: CoverBadge('${group.records.length}'),
                      ),
                    ],
                  ),
                ),
              ),
              SizedBox(height: compactMode ? Space.x8 : Space.x12),
              Text(
                record.authorName,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: compactMode
                    ? theme.textTheme.titleSmall
                    : theme.textTheme.titleMedium,
              ),
              Text(
                '@${group.authorUsername}',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.bodySmall,
              ),
              CreatorSiteBadges(record: record, compact: compactMode),
            ],
          ),
    );
  }
}
