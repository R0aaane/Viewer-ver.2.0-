import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'dart:typed_data';
import 'dart:async';

import '../app/design_tokens.dart';
import '../repository/generated_media_repository.dart';
import 'widgets/scene_ui.dart';
import 'generation_jobs_page.dart';
import 'generation_chat_page.dart';
import 'image_prompt_page.dart';
import '../widgets/cover_parts.dart';
import '../widgets/design_parts.dart';

typedef _Json = Map<String, dynamic>;
const _categories = {'artist': 'アーティスト', 'generation': '生成タグ', 'free': '手動タグ', 'character': 'キャラクター', 'series': 'シリーズ'};
const _modes = {'all_tags': 'AND', 'any_tags': 'OR', 'no_tags': 'NOT'};
const _pageSize = 48;

enum _ComfyStatus { checking, available, unavailable, unknown }

class GeneratedGalleryPage extends StatefulWidget {
  final String baseUrl;
  final String? token;
  final String? libraryLabel;
  final VoidCallback? viewHostImages;
  final Future<void> Function()? createImages;
  final Future<bool> Function()? checkComfy;
  final Future<void> Function()? reconnectLibrary;
  final Future<void> Function(List<String>)? sendToHost;
  final Future<void> Function()? reconnect;
  final Future<List<String>> Function()? loadGenerationArtists;
  final bool localGenerationChat;

  /// Goes straight on to making an image; the gallery is behind it.
  final bool startGeneration;

  const GeneratedGalleryPage({super.key, required this.baseUrl, this.token, this.sendToHost, this.reconnect, this.libraryLabel, this.reconnectLibrary, this.viewHostImages, this.createImages, this.checkComfy, this.loadGenerationArtists, this.localGenerationChat = false, this.startGeneration = false});

  @override
  State<GeneratedGalleryPage> createState() => _GeneratedGalleryPageState();
}

class _GeneratedGalleryPageState extends State<GeneratedGalleryPage> {
  late final repo = GeneratedMediaRepository(widget.baseUrl, widget.token);
  final prompt = TextEditingController();
  final selected = <String, int>{};
  String? _selectedEpoch;
  final filters = <({String mode, String category, String name})>[];
  DateTimeRange? dates;
  String sort = 'newest';
  String search = '';
  bool favorites = false;
  bool deleted = false;
  bool _pendingSyncRefresh = false;
  bool _polling = false;
  bool _sendingToHost = false;
  bool _openingGeneration = false;
  bool _checkingComfy = false;
  _ComfyStatus _comfyStatus = _ComfyStatus.checking;
  String? _generationError;
  int offset = 0;
  bool selecting = false;
  late Future<_Json> page = fetch();
  late Future<List<_Json>> tagIndex = repo.tags();
  late final Timer _connectionTimer;

  @override
  void initState() {
    super.initState();
    _connectionTimer = Timer.periodic(
      const Duration(seconds: 5),
      (_) {
        unawaited(pollChanges());
        unawaited(_refreshComfyStatus());
      },
    );
    pollChanges();
    _refreshComfyStatus();
    if (widget.startGeneration) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _openGeneration();
      });
    }
  }

  Future<void> _refreshComfyStatus() async {
    final check = widget.checkComfy;
    if (check == null || _checkingComfy) return;
    _checkingComfy = true;
    _ComfyStatus status;
    try {
      status = await check() ? _ComfyStatus.available : _ComfyStatus.unavailable;
    } catch (_) {
      status = _ComfyStatus.unknown;
    } finally {
      _checkingComfy = false;
    }
    if (mounted && _comfyStatus != status) setState(() => _comfyStatus = status);
  }

  Future<void> _openGeneration() async {
    if (_openingGeneration) return;
    setState(() {
      _openingGeneration = true;
      _generationError = null;
    });
    try {
      final create = widget.createImages;
      if (create != null) {
        await create();
      } else if (widget.localGenerationChat) {
        await Navigator.push<void>(
          context,
          MaterialPageRoute(builder: (_) => GenerationChatPage(
            token: widget.token,
            loadArtists: widget.loadGenerationArtists,
            viewImages: widget.viewHostImages,
          )),
        );
      } else {
        await widget.reconnect?.call();
        if (!mounted) return;
        await Navigator.push<void>(
          context,
          MaterialPageRoute(builder: (_) => GenerationJobsPage(
            repo: repo,
            reconnect: widget.reconnect,
            viewImages: widget.viewHostImages,
          )),
        );
      }
      if (mounted) reload(start: offset);
    } catch (error) {
      if (mounted) setState(() => _generationError = error.toString());
    } finally {
      if (mounted) {
        setState(() => _openingGeneration = false);
        unawaited(_refreshComfyStatus());
      }
    }
  }

  Widget _generationStatusBar() {
    final (icon, label) = _openingGeneration
        ? (Icons.sync, widget.createImages != null
            ? 'このPCの生成ライブラリを準備中…'
            : widget.reconnect != null
                ? 'ComfyUIを起動・接続中…'
                : '画像生成を開いています…')
        : switch (_comfyStatus) {
            _ComfyStatus.checking => (Icons.sync, 'ComfyUIの接続を確認中…'),
            _ComfyStatus.available => (Icons.check_circle_outline, 'ComfyUI 接続済み'),
            _ComfyStatus.unavailable => (Icons.link_off, 'ComfyUI 未接続'),
            _ComfyStatus.unknown => (Icons.help_outline, 'ComfyUIの状態を確認できません'),
          };
    final colors = Theme.of(context).colorScheme;
    final error = _generationError;
    return Material(
      color: error == null ? colors.surfaceContainerHighest : colors.errorContainer,
      child: Semantics(
        liveRegion: true,
        child: ListTile(
          contentPadding: EdgeInsets.symmetric(
            horizontal: context.pageMargin,
          ),
          leading: _openingGeneration
              ? const SizedBox.square(dimension: 20, child: CircularProgressIndicator(strokeWidth: 2))
              : Icon(error == null ? icon : Icons.error_outline),
          title: Text(error == null || widget.checkComfy != null ? label : '画像生成を開けません'),
          subtitle: error == null ? null : Text(
            widget.checkComfy == null ? error : '画像生成を開けません。$error',
          ),
        ),
      ),
    );
  }

  Future<void> pollChanges() async {
    if (_polling) return;
    _polling = true;
    try {
      _pendingSyncRefresh = await repo.synchronize() || _pendingSyncRefresh;
      if (mounted && _pendingSyncRefresh && selected.isEmpty) {
        _pendingSyncRefresh = false;
        reload(start: offset);
      }
      await repo.checkConnection();
    } catch (_) {
      // Retain the loaded page while offline and retry on the next poll.
    } finally {
      _polling = false;
    }
  }

  Future<_Json> fetch() async {
    final end = dates?.end;
    return repo.search({
      'deleted': deleted,
      'prompt': search,
      'sort': sort,
      'favorite': favorites,
      'offset': offset,
      'limit': _pageSize,
      if (dates != null) 'from_ms': dates!.start.millisecondsSinceEpoch,
      if (end != null)
        'before_ms': DateTime(
          end.year,
          end.month,
          end.day + 1,
        ).millisecondsSinceEpoch,
      for (final mode in _modes.keys)
        mode: [
          for (final f in filters.where((t) => t.mode == mode))
            {'category': f.category, 'name': f.name},
        ],
    });
  }

  void reload({int start = 0}) {
    setState(() {
      selected.clear();
      offset = start;
      page = fetch();
      tagIndex = repo.tags();
    });
  }

  @override
  void dispose() {
    _connectionTimer.cancel();
    prompt.dispose();
    repo.close();
    super.dispose();
  }

  void toggle(String id, int version, {String? epoch}) => setState(() {
    if (selected.isEmpty) _selectedEpoch = epoch;
    if (selected.remove(id) == null) selected[id] = version;
  });

  Future<void> change(Future<void> Function() operation) async {
    try {
      await operation();
      if (mounted) reload(start: offset);
    } on DioException catch (error) {
      if (mounted) {
        if (error.response?.statusCode == 409) reload(start: offset);
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(errorSnackBar(_error(error)));
      }
    }
  }

  Future<void> deleteSelected() async {
    final ids = selected.keys.toList();
    final confirmed = await showDialog<bool>(context: context, builder: (context) => AlertDialog(
      title: const Text('選択した画像を完全削除'),
      content: Text('${ids.length}枚の原本・サムネイル・タグを完全に削除します。このサービスが管理するComfyUI出力元も削除します。復元できません。ホストへ送ったコピーは別途削除してください。'),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('キャンセル')),
        FilledButton(
          style: dangerButtonStyle(context),
          onPressed: () => Navigator.pop(context, true),
          child: const Text('完全削除'),
        ),
      ],
    ));
    if (confirmed != true || !mounted) return;
    await change(() async {
      for (final id in ids) {
        final detail = await repo.detail(id);
        await repo.purgeImage(id, detail['version'] as int, epoch: detail['epoch'] as String?);
      }
    });
  }

  Future<void> chooseTag({required bool filtering}) async {
    final versions = Map.of(selected);
    final epoch = _selectedEpoch;
    final entry =
        await showDialog<({String mode, String category, String name})>(
          context: context,
          builder: (_) =>
              _TagDialog(filtering: filtering, count: versions.length),
        );
    if (!mounted || entry == null) return;
    if (filtering) {
      if (!filters.contains(entry)) filters.add(entry);
      reload();
    } else {
      await change(
        () => repo.editTags(
          versions,
          entry.mode,
          entry.category,
          entry.name,
          epoch: epoch,
        ),
      );
    }
  }

  Future<void> open(_Json row) async {
    final id = row['mediaId'] as String;
    if (selected.isNotEmpty) {
      if (row['tagVersion'] is int) {
        toggle(id, row['tagVersion'], epoch: row['epoch']);
      }
      return;
    }
    await Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => _GeneratedDetail(repo: repo, id: id),
      ),
    );
    if (mounted) reload(start: offset);
  }

  Future<void> pickDates() async {
    final range = await showDateRangePicker(
      context: context,
      firstDate: DateTime(1970),
      lastDate: DateTime(2100),
      initialDateRange: dates,
    );
    if (range != null && mounted) {
      dates = range;
      reload();
    }
  }

  /// Columns of pictures in their own proportions, in reading order.
  Widget _pictures(List<_Json> items) => LayoutBuilder(
    builder: (context, constraints) {
      final columns = (constraints.maxWidth / 240).round().clamp(2, 6);
      return SingleChildScrollView(
        padding: EdgeInsets.all(context.pageMargin),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            for (var column = 0; column < columns; column++) ...[
              if (column > 0) const SizedBox(width: Space.x12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    for (var i = column; i < items.length; i += columns)
                      Padding(
                        padding: const EdgeInsets.only(bottom: Space.x12),
                        child: _picture(items[i]),
                      ),
                  ],
                ),
              ),
            ],
          ],
        ),
      );
    },
  );

  Widget _picture(_Json row) {
    final id = row['mediaId'] as String;
    final version = row['tagVersion'] as int?;
    final favorite = row['favorite'] == 1;
    final name = row['name'] as String;
    final tags = (row['tags'] as List? ?? [])
        .map((t) => '${_categories[t['category']] ?? t['category']}: ${t['name']}')
        .join(' · ');
    void pick() => toggle(id, version!, epoch: row['epoch'] as String?);
    final choosing = selecting || selected.isNotEmpty;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Material(
          color: context.colors.surface,
          borderRadius: BorderRadius.circular(Corner.x12),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            onTap: choosing ? (version == null ? null : pick) : () => open(row),
            onLongPress: version == null ? null : pick,
            child: Semantics(
              button: true,
              label: name,
              selected: selected.containsKey(id),
              child: Stack(
                children: [
                  ConstrainedBox(
                    constraints: const BoxConstraints(minHeight: 96),
                    child: SizedBox(
                      width: double.infinity,
                      child: _Thumbnail(
                        repo,
                        id,
                        BoxFit.fitWidth,
                        key: ValueKey('$id.${repo.cacheGeneration}'),
                      ),
                    ),
                  ),
                  if (choosing && version != null)
                    Positioned(
                      top: Space.x8,
                      left: Space.x8,
                      child: CoverCheck(selected: selected.containsKey(id)),
                    ),
                  Positioned(
                    top: 0,
                    right: 0,
                    child: IconButton(
                      tooltip: favorite ? 'お気に入りを解除' : 'お気に入りに追加',
                      onPressed: () => change(() async {
                        await repo.favorite(
                          id,
                          !favorite,
                          epoch: row['epoch'] as String?,
                          version: row['version'] as int?,
                        );
                      }),
                      icon: CoverStar(isFavorite: favorite),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
        const SizedBox(height: Space.x4),
        Text(
          name,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: context.text.bodyMedium,
        ),
        if (tags.isNotEmpty)
          Text(
            tags,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: context.text.bodySmall,
          ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final active = selected.isNotEmpty;
    // The state would push the title out of a phone's app bar.
    final phone = MediaQuery.sizeOf(context).width < Breakpoint.medium;
    return Scaffold(
      appBar: AppBar(
        title: Text(active ? '${selected.length}件を選択' : widget.libraryLabel == null ? '生成画像' : '生成画像（${widget.libraryLabel}）'),
        actions: [
          if (!phone) _ConnectionLabel(repo),
          IconButton(
            tooltip: deleted ? 'ギャラリーに戻る' : '削除済み画像',
            icon: Icon(
              deleted ? Icons.photo_library_outlined : Icons.delete_outline,
            ),
            onPressed: () => setState(() {
              deleted = !deleted;
              reload();
            }),
          ),
          IconButton(
            tooltip: active || selecting ? '選択を解除' : '画像を選択',
            icon: Icon(
              active || selecting ? Icons.close : Icons.checklist_outlined,
            ),
            onPressed: () => setState(() {
              selecting = !(active || selecting);
              selected.clear();
            }),
          ),
          if (!active)
            IconButton(
              tooltip: '更新',
              icon: const Icon(Icons.refresh),
              onPressed: () => reload(start: offset),
            ),
        ],
      ),
      bottomNavigationBar: BottomAction(
        child: active
            ? Wrap(
                spacing: Space.x8,
                runSpacing: Space.x8,
                children: [
          if (widget.sendToHost != null)
            OutlinedButton.icon(
              icon: const Icon(Icons.cloud_upload_outlined),
              label: Text(_sendingToHost ? '送信中…' : 'ホストへ送る'),
              onPressed: _sendingToHost ? null : () async {
                final ids = selected.keys.toList();
                setState(() => _sendingToHost = true);
                try {
                  await widget.sendToHost!(ids);
                  if (mounted) setState(() {
                    selected.clear();
                    selecting = false;
                  });
                } catch (_) {
                  if (context.mounted) {
                    ScaffoldMessenger.of(context).showSnackBar(
                      errorSnackBar('ホストへ送信できませんでした。ローカル画像は保持されています。接続を確認して再試行してください。'),
                    );
                  }
                } finally {
                  if (mounted) setState(() => _sendingToHost = false);
                }
              },
            ),
          OutlinedButton.icon(
            label: const Text('タグ編集'),
            icon: const Icon(Icons.sell_outlined),
            onPressed: () => chooseTag(filtering: false),
          ),
          OutlinedButton.icon(
            style: OutlinedButton.styleFrom(
              foregroundColor: context.colors.danger,
            ),
            onPressed: _sendingToHost ? null : deleteSelected,
            icon: const Icon(Icons.delete_forever),
            label: const Text('完全削除'),
          ),
                ],
              )
            : FilledButton.icon(
                icon: const Icon(Icons.auto_awesome),
                label: const Text('画像を生成'),
                onPressed: _openingGeneration ? null : _openGeneration,
              ),
      ),
      body: SafeArea(
        child: Column(
          children: [
            // Large text or an open tag list must leave room for the pictures.
            ConstrainedBox(
              constraints: BoxConstraints(
                maxHeight: MediaQuery.sizeOf(context).height * 0.5,
              ),
              child: SingleChildScrollView(
                child: Column(
                  children: [
                    if (phone) _ConnectionLabel(repo),
                    if (widget.checkComfy != null || _openingGeneration || _generationError != null)
                      _generationStatusBar(),
                    if (widget.sendToHost != null)
                      const Padding(
                        padding: EdgeInsets.all(Space.x12),
                        child: Text('このPCで生成した画像をホストへ自動送信します。閲覧はホームの「生成画像」から。送信できない場合は原本を保持して再試行します。'),
                      ),
                    Padding(
                      padding: EdgeInsets.symmetric(horizontal: context.pageMargin, vertical: Space.x8),
                      child: SceneSearchField(
                        controller: prompt,
                        hintText: 'プロンプトを検索',
                        onSubmitted: (value) {
                          search = value;
                          reload();
                        },
                        onClear: () {
                          prompt.clear();
                          search = '';
                          reload();
                        },
                      ),
                    ),
                    Padding(
                      padding: EdgeInsets.symmetric(
                        horizontal: context.pageMargin,
                      ),
                      child: ChipRow(
                        children: [
                          ChoiceMenuChip<String>(
                            tooltip: '並び順',
                            value: sort,
                            labels: const {
                              'newest': '新しい順',
                              'oldest': '古い順',
                              'name': '名前順',
                            },
                            onSelected: (value) {
                              sort = value;
                              reload();
                            },
                          ),
                          FilterChip(
                            label: const Text('お気に入り'),
                            selected: favorites,
                            onSelected: (v) {
                              favorites = v;
                              reload();
                            },
                          ),
                          ActionChip(
                            label: const Text('タグ条件'),
                            onPressed: () => chooseTag(filtering: true),
                          ),
                          if (dates == null)
                            ActionChip(
                              label: const Text('作成期間'),
                              onPressed: pickDates,
                            )
                          else
                            InputChip(
                              label: Text(
                                '${_day(dates!.start)} ～ ${_day(dates!.end)}',
                              ),
                              onPressed: pickDates,
                              onDeleted: () {
                                dates = null;
                                reload();
                              },
                            ),
                          for (final f in filters)
                            InputChip(
                              label: Text(
                                '${_modes[f.mode]} · ${_categories[f.category]} · ${f.name}',
                              ),
                              onDeleted: () {
                                filters.remove(f);
                                reload();
                              },
                            ),
                        ],
                      ),
                    ),
                    FutureBuilder<List<_Json>>(
                      future: tagIndex,
                      builder: (context, snapshot) => ExpansionTile(
                        shape: const Border(),
                        tilePadding: EdgeInsets.symmetric(
                          horizontal: context.pageMargin,
                        ),
                        title: const Text('アーティスト・生成タグから探す'),
                        children: [
                          Padding(
                            padding: const EdgeInsets.all(Space.x8),
                            child: Wrap(spacing: Space.x8, runSpacing: Space.x8, children: [
                              if (snapshot.hasError) Text(_error(snapshot.error)),
                              if (!snapshot.hasError && !snapshot.hasData) const Text('タグを取得中'),
                              if (snapshot.data?.isEmpty == true) const Text('画像を選択して「タグ編集」で分類できます'),
                              for (final tag in snapshot.data ?? <_Json>[])
                                ActionChip(label: Text('${_categories[tag['category']] ?? tag['category']}: ${tag['name']} (${tag['count']})'),
                                  onPressed: () {
                                    final entry = (mode: 'all_tags', category: tag['category'] as String, name: tag['name'] as String);
                                    if (!filters.contains(entry)) filters.add(entry);
                                    reload();
                                  }),
                            ]),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ),
            Expanded(
              child: FutureBuilder<_Json>(
                future: page,
                builder: (context, snapshot) {
                  if (snapshot.connectionState != ConnectionState.done) {
                    return SingleChildScrollView(
              padding: EdgeInsets.all(context.pageMargin),
              child: const SkeletonGrid(label: '生成画像を読み込み中'),
            );
                  }
                  if (snapshot.hasError) {
                    return Center(child: SingleChildScrollView(child: Column(mainAxisSize: MainAxisSize.min, children: [
                      SceneEmptyState(icon: Icons.cloud_off, title: _error(snapshot.error)),
                      if (widget.reconnectLibrary != null)
                        TextButton.icon(icon: const Icon(Icons.refresh), label: const Text('再接続して更新'), onPressed: () async {
                          try {
                            await widget.reconnectLibrary!();
                            if (mounted) reload(start: offset);
                          } catch (error) {
                            if (context.mounted) ScaffoldMessenger.of(context).showSnackBar(errorSnackBar('ライブラリに接続できません: $error'));
                          }
                        }),
                    ])));
                  }
                  final items = (snapshot.data!['items'] as List).cast<_Json>();
                  return Column(
                    children: [
                      Expanded(
                        child: items.isEmpty
                            ? const SceneEmptyState(
                                icon: Icons.collections_outlined,
                                title: '該当する生成画像はありません',
                              )
                            : _pictures(items),
                      ),
                      Row(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          IconButton(
                            tooltip: '前のページ',
                            onPressed: offset == 0
                                ? null
                                : () => reload(start: offset - _pageSize),
                            icon: const Icon(Icons.chevron_left),
                          ),
                          Text('${offset ~/ _pageSize + 1}'),
                          IconButton(
                            tooltip: '次のページ',
                            onPressed: snapshot.data!['hasMore'] == true
                                ? () => reload(start: offset + _pageSize)
                                : null,
                            icon: const Icon(Icons.chevron_right),
                          ),
                        ],
                      ),
                    ],
                  );
                },
              ),
            ),
          ],
        ),
      ),
    );
  }
}

String _day(DateTime t) => t.toIso8601String().split('T').first;

class _ConnectionLabel extends StatelessWidget {
  final GeneratedMediaRepository repo;
  const _ConnectionLabel(this.repo);

  @override
  Widget build(BuildContext context) => ValueListenableBuilder(
    valueListenable: repo.connection,
    builder: (_, state, _) => Text(switch (state) {
      GalleryConnection.unknown => '接続確認中',
      GalleryConnection.connected => '接続済み',
      GalleryConnection.offline => 'オフライン',
      GalleryConnection.unauthorized => '認証が必要',
      GalleryConnection.unavailable => 'ライブラリ停止中',
    }),
  );
}

class _Thumbnail extends StatefulWidget {
  final GeneratedMediaRepository repo;
  final String id;
  final BoxFit fit;
  const _Thumbnail(this.repo, this.id, this.fit, {super.key});
  @override
  State<_Thumbnail> createState() => _ThumbnailState();
}

class _ThumbnailState extends State<_Thumbnail> {
  late Future<Uint8List> bytes = widget.repo.thumbnail(widget.id);
  @override
  Widget build(BuildContext context) => FutureBuilder<Uint8List>(
    future: bytes,
    builder: (_, snapshot) {
      if (snapshot.hasError)
        return IconButton(
          tooltip: 'サムネイルを再取得',
          icon: const Icon(Icons.refresh),
          onPressed: () => setState(() {
            bytes = widget.repo.thumbnail(widget.id);
          }),
        );
      if (!snapshot.hasData) return const SizedBox.shrink();
      return Image.memory(
        snapshot.data!,
        fit: widget.fit,
        errorBuilder: (_, _, _) => const Icon(Icons.broken_image_outlined),
      );
    },
  );
}

String _error(Object? error) =>
    switch (error is DioException ? error.response?.statusCode : null) {
      401 || 403 => '認証トークンを確認してください',
      503 || 404 => '生成ライブラリの設定を確認してください',
      422 => '入力した検索条件またはタグを確認してください',
      409 => '別の端末でタグが更新されました。最新のタグを確認して編集し直してください',
      _ => '生成ライブラリに接続できません。更新して再試行してください',
    };

class _TagDialog extends StatefulWidget {
  final bool filtering;
  final int count;
  const _TagDialog({required this.filtering, required this.count});
  @override
  State<_TagDialog> createState() => _TagDialogState();
}

class _TagDialogState extends State<_TagDialog> {
  late String mode = widget.filtering ? 'all_tags' : 'add';
  String category = 'free', name = '';
  bool nameMissing = false;
  @override
  Widget build(BuildContext context) {
    final modes = widget.filtering
        ? _modes
        : const {'add': '付与', 'remove': '解除'};
    return AlertDialog(
      title: Text(widget.filtering ? 'タグ条件' : '${widget.count}件のタグ編集'),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            SelectBox(label: '条件', child: DropdownButton<String>(
              style: context.text.bodyLarge,
              isExpanded: true,
              value: mode,
              items: [
                for (final e in modes.entries)
                  DropdownMenuItem(value: e.key, child: Text(e.value)),
              ],
              onChanged: (v) => setState(() => mode = v!),
            )),
            const SizedBox(height: Space.x24),
            SelectBox(label: 'カテゴリ', child: DropdownButton<String>(
              style: context.text.bodyLarge,
              isExpanded: true,
              value: category,
              items: [
                for (final e in _categories.entries)
                  DropdownMenuItem(value: e.key, child: Text(e.value)),
              ],
              onChanged: (v) => setState(() => category = v!),
            )),
            const SizedBox(height: Space.x24),
            LabeledField(label: 'タグ名', child: TextField(
              maxLength: 128,
              decoration: InputDecoration(
                label: const FieldLabel('タグ名'),
                errorText: nameMissing ? 'タグ名を入力してください' : null,
              ),
              onChanged: (v) => setState(() {
                name = v.trim();
                nameMissing = false;
              }),
            )),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('キャンセル'),
        ),
        FilledButton(
          onPressed: name.isEmpty
              ? () => setState(() => nameMissing = true)
              : () => Navigator.pop(context, (
                  mode: mode,
                  category: category,
                  name: name,
                )),
          child: Text(widget.filtering ? '適用' : modes[mode]!),
        ),
      ],
    );
  }
}

class _GeneratedDetail extends StatefulWidget {
  final GeneratedMediaRepository repo;
  final String id;
  const _GeneratedDetail({required this.repo, required this.id});
  @override
  State<_GeneratedDetail> createState() => _GeneratedDetailState();
}

class _GeneratedDetailState extends State<_GeneratedDetail> {
  Future<void> modify(_Json detail, String action) async {
    String? name;
    if (action == 'rename') {
      var editedName = detail['name'] as String;
      name = await showDialog<String>(
        context: context,
        builder: (context) => AlertDialog(
          title: const Text('表示名を変更'),
          content: TextFormField(
            initialValue: editedName,
            maxLength: 255,
            onChanged: (value) => editedName = value,
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('戻る'),
            ),
            TextButton(
              onPressed: () => Navigator.pop(context, editedName.trim()),
              child: const Text('保存'),
            ),
          ],
        ),
      );
      if (name == null || name.isEmpty) return;
    } else {
      final confirmed = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: Text(action == 'purge' ? '画像を完全削除（復元不可）' : action == 'delete' ? '画像を削除済みに移動' : '画像を復元'),
          content: Text('${detail['name']}'),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: const Text('戻る'),
            ),
            TextButton(
              onPressed: () => Navigator.pop(context, true),
              child: const Text('実行'),
            ),
          ],
        ),
      );
      if (confirmed != true) return;
    }
    if (!mounted) return;
    try {
      if (action == 'purge') {
        await widget.repo.purgeImage(widget.id, detail['version'], epoch: detail['epoch'] as String?);
        if (mounted) Navigator.pop(context);
        return;
      }
      await widget.repo.editImage(
        widget.id,
        detail['version'],
        name: name,
        deleted: action == 'rename' ? null : action == 'delete',
        epoch: detail['epoch'] as String?,
      );
      if (mounted) refresh();
    } on DioException catch (error) {
      if (mounted) {
        if (error.response?.statusCode == 409) refresh();
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(errorSnackBar(_error(error)));
      }
    }
  }

  late Future<_Json> data = widget.repo.detail(widget.id);

  void refresh({bool reanalyze = false}) {
    final request = reanalyze
        ? widget.repo.reanalyze(widget.id)
        : widget.repo.detail(widget.id);
    setState(() {
      data = request;
    });
  }

  Future<void> edit(int version, {String? epoch}) async {
    final entry =
        await showDialog<({String mode, String category, String name})>(
          context: context,
          builder: (_) => const _TagDialog(filtering: false, count: 1),
        );
    if (entry == null || !mounted) return;
    try {
      await widget.repo.editTags(
        {widget.id: version},
        entry.mode,
        entry.category,
        entry.name,
        epoch: epoch,
      );
      if (mounted) {
        refresh();
      }
    } on DioException catch (e) {
      if (mounted) {
        if (e.response?.statusCode == 409) refresh();
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text(_error(e))));
      }
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(
      title: const Text('生成画像の詳細'),
      actions: [
        IconButton(tooltip: 'Image to Prompt（この画像を解析）', icon: const Icon(Icons.image_search),
          onPressed: () => Navigator.push(context, MaterialPageRoute(builder: (_) => ImagePromptPage(
            source: widget.repo.originalUrl(widget.id), title: '生成画像', page: 1,
            image: () => widget.repo.originalBytes(widget.id),
          )))),
        _ConnectionLabel(widget.repo),
        FutureBuilder<_Json>(
          future: data,
          builder: (context, snapshot) {
            final detail = snapshot.data;
            if (snapshot.connectionState != ConnectionState.done ||
                detail?['version'] is! int) {
              return const SizedBox.shrink();
            }
            return PopupMenuButton<String>(
              tooltip: '画像の操作',
              onSelected: (action) => modify(detail!, action),
              itemBuilder: (_) => [
                const PopupMenuItem(value: 'rename', child: Text('表示名を変更')),
                const PopupMenuItem(value: 'purge', child: Text('完全削除（復元不可）')),
                if (detail!['deleted'] == true)
                  const PopupMenuItem(value: 'restore', child: Text('復元'))
                else
                  const PopupMenuItem(value: 'delete', child: Text('削除済みに移動')),
              ],
            );
          },
        ),
        FutureBuilder<_Json>(
          future: data,
          builder: (context, snapshot) {
            final version = snapshot.connectionState == ConnectionState.done
                ? (snapshot.data?['tagVersion'] as int?)
                : null;
            return IconButton(
              tooltip: 'タグ編集',
              onPressed: version == null
                  ? null
                  : () => edit(version, epoch: snapshot.data?['epoch']),
              icon: const Icon(Icons.sell_outlined),
            );
          },
        ),
      ],
    ),
    body: FutureBuilder<_Json>(
      future: data,
      builder: (context, snapshot) {
        if (snapshot.connectionState != ConnectionState.done) {
          return SingleChildScrollView(
              padding: EdgeInsets.all(context.pageMargin),
              child: const SkeletonGrid(label: '生成画像を読み込み中'),
            );
        }
        if (snapshot.hasError) {
          return Center(
            child: TextButton(
              onPressed: refresh,
              child: Text(_error(snapshot.error)),
            ),
          );
        }
        final detail = snapshot.data!, gen = detail['generation'] as _Json;
        final url = widget.repo.originalUrl(widget.id);
        final dateLabel = switch (detail['dateSource']) {
          'sourceCreated' => '元画像の作成日時',
          'sourceModified' => '元画像の更新日時',
          _ => '保存画像の更新日時',
        };
        return ListView(
          padding: EdgeInsets.all(context.pageMargin),
          children: [
            Text(detail['name'], style: Theme.of(context).textTheme.titleLarge),
            Text(
              '${(gen['dimensions'] as List).join(' × ')} · $dateLabel ${DateTime.fromMillisecondsSinceEpoch(detail['fileTimeMs']).toLocal()}',
            ),
            SizedBox(
              height: 240,
              child: _Thumbnail(widget.repo, widget.id, BoxFit.contain),
            ),
            TextButton.icon(
              icon: const Icon(Icons.zoom_in),
              label: const Text('原寸画像を開く'),
              onPressed: () => Navigator.push(
                context,
                MaterialPageRoute(
                  builder: (_) => Scaffold(
                    appBar: AppBar(title: Text(detail['name'])),
                    body: InteractiveViewer(
                      constrained: false,
                      minScale: 0.05,
                      maxScale: 8,
                      child: Image.network(
                        url,
                        headers: widget.repo.headers,
                        errorBuilder: (_, _, _) =>
                            const Icon(Icons.broken_image),
                      ),
                    ),
                  ),
                ),
              ),
            ),
            Wrap(
              spacing: Space.x8,
              children: [
                for (final t in detail['tags'])
                  Chip(
                    label: Text('${_categories[t['category']]} · ${t['name']}'),
                  ),
              ],
            ),
            for (final s in gen['samplers'])
              SceneSurfaceCard(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    for (final field in const {
                      'positive': 'Positive Prompt',
                      'negative': 'Negative Prompt',
                      'seed': 'Seed',
                      'cfg': 'CFG',
                      'steps': 'Steps',
                      'sampler_name': 'Sampler',
                      'scheduler': 'Scheduler',
                      'checkpoint': 'Checkpoint',
                      'lora': 'LoRA',
                    }.entries)
                      if (s[field.key] != null)
                        SelectableText(
                          '${field.value}\n${s[field.key] is List ? (s[field.key] as List).join(', ') : s[field.key]}',
                        ),
                  ],
                ),
              ),
            for (final e in const {
              'workflow': 'ワークフロー JSON',
              'prompt': 'APIプロンプト JSON',
            }.entries)
              if (detail[e.key] != null)
                ExpansionTile(
                  title: Text(e.value),
                  children: [SelectableText(detail[e.key])],
                ),
            OutlinedButton.icon(
              icon: const Icon(Icons.refresh),
              label: const Text('生成情報を再解析'),
              onPressed: () => refresh(reanalyze: true),
            ),
          ],
        );
      },
    ),
  );
}
