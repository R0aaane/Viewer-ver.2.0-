import 'dart:async';
import 'dart:typed_data';

import 'package:file_selector/file_selector.dart';
import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter/material.dart';

import '../app/design_tokens.dart';
import '../repository/generated_media_repository.dart';
import '../repository/generation_chat_repository.dart';
import '../services/local_generation_service.dart';
import 'generation_chat_loras_page.dart';
import 'generation_chat_review.dart';
import 'generation_jobs_page.dart';
import '../widgets/cover_parts.dart';
import '../widgets/design_parts.dart';

class GenerationChatPage extends StatefulWidget {
  final String? token;
  final GenerationChatReference? initialReference;
  final Future<List<String>> Function()? loadArtists;
  final VoidCallback? viewImages;

  const GenerationChatPage({
    super.key,
    this.token,
    this.initialReference,
    this.loadArtists,
    this.viewImages,
  });

  @override
  State<GenerationChatPage> createState() => _GenerationChatPageState();
}

class _GenerationChatPageState extends State<GenerationChatPage> {
  final _service = LocalGenerationService.instance;
  final _composer = TextEditingController();
  final _scroll = ScrollController();
  final _terminal = const {'completed', 'failed', 'cancelled'};
  GenerationChatRepository? _repo;
  GeneratedMediaRepository? _images;
  GalleryJson? _session;
  late final Timer _timer;
  bool _busy = false;
  bool _refreshing = false;
  bool _initialized = false;
  bool _connectingComfy = false;
  String? _error;
  ({String session, String text, String id})? _pendingMessage;

  List<GalleryJson> get _turns =>
      (_session?['turns'] as List?)?.cast<GalleryJson>() ?? const [];
  GalleryJson get _references =>
      _session?['references'] as GalleryJson? ?? const {};
  GalleryJson? get _latest => _turns.lastOrNull;
  bool get _preparing =>
      const {'planning', 'submitting'}.contains(_latest?['state']);
  bool get _canEdit => _initialized && !_busy && !_preparing;

  @override
  void initState() {
    super.initState();
    _timer = Timer.periodic(const Duration(seconds: 2), (_) {
      if (_preparing ||
          _turns.any((turn) {
            final job = turn['job'] as GalleryJson?;
            return job != null && !_terminal.contains(job['state']);
          })) {
        unawaited(_refresh());
      }
    });
    _initialize();
  }

  @override
  void dispose() {
    _timer.cancel();
    _composer.dispose();
    _scroll.dispose();
    _repo?.close();
    _images?.close();
    super.dispose();
  }

  Future<void> _initialize() async {
    var recent = <GalleryJson>[];
    await _operate(() async {
      final token = widget.token ?? await _service.start(requireComfy: false);
      if (!mounted) return null;
      _repo ??= GenerationChatRepository(LocalGenerationService.baseUrl, token);
      _images ??= GeneratedMediaRepository(
        LocalGenerationService.baseUrl,
        token,
      );
      recent = await _repo!.sessions();
      final selected = recent.isEmpty
          ? null
          : await _repo!.open(recent.first['id'] as String);
      if (mounted) _initialized = true;
      return selected;
    }, replace: true);
    final reference = widget.initialReference;
    if (mounted && _initialized && reference != null) {
      await _chooseReference(reference, recent: recent);
    }
  }

  Future<void> _refresh() async {
    final id = _session?['id'] as String?;
    if (id == null || _busy || _refreshing) return;
    _refreshing = true;
    try {
      final fresh = await _repo!.open(id);
      if (mounted &&
          !_busy &&
          _session?['id'] == id &&
          (fresh['revision'] as int) >= (_session!['revision'] as int)) {
        setState(() => _session = fresh);
      }
    } catch (error) {
      if (mounted && !_busy && _session?['id'] == id) {
        setState(() => _error = generationChatError(error));
      }
    } finally {
      _refreshing = false;
    }
  }

  Future<void> _operate(
    Future<GalleryJson?> Function() action, {
    bool replace = false,
  }) async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final result = await action();
      if (mounted && (result != null || replace)) {
        setState(() => _session = result);
      }
    } catch (error) {
      if (mounted) setState(() => _error = generationChatError(error));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<GalleryJson> _ensureSession() async {
    if (_session case final current?) return current;
    final session = await _repo!.create();
    if (mounted) setState(() => _session = session);
    return session;
  }

  Future<void> _send() async {
    final text = _composer.text.trim();
    if (text.isEmpty || !_canEdit) return;
    final oldLength = _turns.length;
    await _operate(() async {
      final session = await _ensureSession();
      final id = session['id'] as String;
      if (_references.isNotEmpty &&
          await _repo!.hasReferenceWorkflow(_references.keys)) {
        try {
          if (!await _service.isComfyAvailable()) await _connectComfy();
        } catch (error) {
          if (mounted) {
            setState(
              () => _error = 'ComfyUIの画像入力を準備できませんでした。VLMの記述で生成案を作成します。',
            );
          }
        }
      }
      if (!mounted) return null;
      if (_pendingMessage?.session != id || _pendingMessage?.text != text) {
        _pendingMessage = (
          session: id,
          text: text,
          id: GenerationChatRepository.requestId(),
        );
      }
      final result = await _repo!.send(session, text, _pendingMessage!.id);
      _pendingMessage = null;
      if (mounted && _composer.text.trim() == text) _composer.clear();
      return result;
    });
    if (mounted && _turns.length > oldLength) _scrollToEnd();
  }

  void _scrollToEnd() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && _scroll.hasClients) {
        unawaited(
          _scroll.animateTo(
            _scroll.position.maxScrollExtent,
            duration: Motion.open,
            curve: Curves.easeOut,
          ),
        );
      }
    });
  }

  Future<void> _newConversation() async {
    await _operate(() async => null, replace: true);
    if (mounted) _composer.clear();
  }

  Future<void> _showHistory() async {
    final id = await showDialog<String>(
      context: context,
      builder: (_) => _ConversationHistory(
        repo: _repo!,
        currentId: _session?['id'] as String?,
      ),
    );
    if (!mounted || id == null) return;
    if (id.isEmpty) {
      await _newConversation();
    } else {
      await _operate(() => _repo!.open(id));
      if (mounted) _scrollToEnd();
    }
  }

  Future<void> _pickImage() async {
    try {
      final file = await openFile(
        acceptedTypeGroups: [
          const XTypeGroup(
            label: '画像',
            extensions: ['png', 'jpg', 'jpeg', 'webp', 'gif'],
          ),
        ],
      );
      if (!mounted || file == null) return;
      if (await file.length() > 10 * 1024 * 1024) {
        throw StateError('参照画像は10 MBまでです');
      }
      if (!mounted) return;
      await _chooseReference(
        GenerationChatReference(
          source: 'image:${file.name}',
          title: file.name,
          page: 1,
          image: file.readAsBytes,
        ),
      );
    } catch (error) {
      if (mounted) setState(() => _error = generationChatError(error));
    }
  }

  void _useGeneratedImage(String id) {
    final images = _images!;
    unawaited(
      _chooseReference(
        GenerationChatReference(
          source: 'generated:$id',
          title: '生成画像 ${id.substring(0, 8)}',
          page: 1,
          image: () => images.originalBytes(id),
        ),
      ),
    );
  }

  Future<void> _chooseReference(
    GenerationChatReference reference, {
    List<GalleryJson>? recent,
  }) async {
    final selection =
        await showDialog<
          ({String role, String target, String? sessionId, Uint8List image})
        >(
          context: context,
          builder: (_) => _ReferenceDialog(
            reference: reference,
            recent: recent,
            currentId: _session?['id'] as String?,
          ),
        );
    if (!mounted || selection == null) return;
    await _operate(() async {
      final id = selection.sessionId;
      final session = id == ''
          ? await _repo!.create()
          : id != null && id != _session?['id']
          ? await _repo!.open(id)
          : await _ensureSession();
      if (mounted) setState(() => _session = session);
      return _repo!.attach(
        session,
        selection.role,
        reference,
        selection.target,
        selection.image,
      );
    });
  }

  Future<void> _approve(GalleryJson turn, GalleryJson edits) async {
    if (!_canEdit) return;
    await _operate(() async {
      final session = _session!;
      await _connectComfy();
      if (!mounted) return null;
      return _repo!.approve(session, turn['id'] as String, edits);
    });
  }

  Future<void> _connectComfy() async {
    if (!mounted) return;
    setState(() => _connectingComfy = true);
    try {
      await _service.start();
    } finally {
      if (mounted) setState(() => _connectingComfy = false);
    }
  }

  Future<void> _manual() async {
    final repo = _images;
    if (repo == null) return;
    await Navigator.of(context).push<void>(
      MaterialPageRoute(
        builder: (_) => GenerationJobsPage(
          repo: repo,
          reconnect: () async {
            await _service.start();
          },
          viewImages: widget.viewImages,
        ),
      ),
    );
  }

  String _progress(GalleryJson turn) => switch (turn['stage']) {
    'waiting_gpu' => 'GPUの空きを待っています…',
    'waiting_comfy' => 'ComfyUIの生成完了を待っています…',
    'freeing_comfy' => 'ComfyUIのモデルを解放しています…',
    'loading_qwen' ||
    'analyzing_qwen' ||
    'analyzing_wd14' ||
    'loading_wd14' => '参照画像を解析中…',
    'waiting_analysis' => '参照画像の解析順を待っています…',
    'preparing_generation' => 'ComfyUIのワークフローと参照画像を準備中…',
    'analyzing_character' ||
    'analyzing_style' ||
    'analyzing_pose' ||
    'analyzing_scene' ||
    'analyzing_constraints' => '参照画像の特徴を確認中…',
    _ => 'ローカルAIが生成案を作成中…',
  };

  String _jobLabel(GalleryJson job) => switch (job['state']) {
    'completed' => '生成完了',
    'failed' => '生成に失敗しました',
    'cancelled' => '生成をキャンセルしました',
    'running' => '画像を生成中…',
    'importing' => '完成画像を保存中…',
    _ => '生成キューで待機中…',
  };

  Widget _referenceList() {
    final style = _references['style'] as GalleryJson?;
    final authors = (style?['authors'] as List?)?.cast<String>() ?? const [];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SectionTitle(
          _references.isEmpty ? '参照画像' : '参照画像（${_references.length}件）',
        ),
        Wrap(
          spacing: Space.x8,
          runSpacing: Space.x8,
          children: [
            for (final entry in _references.entries)
              InputChip(
                avatar: const Icon(Icons.image_outlined, size: IconSize.x20),
                label: Text(
                  '${generationReferenceRoles[entry.key]} · ${entry.value['title']} / ${entry.value['page']}ページ'
                  '${(entry.value['target'] as String).isEmpty ? '' : ' · ${entry.value['target']}'}',
                  overflow: TextOverflow.ellipsis,
                ),
                onDeleted: _canEdit
                    ? () => _operate(() => _repo!.remove(_session!, entry.key))
                    : null,
              ),
            ActionChip(
              avatar: const Icon(
                Icons.add_photo_alternate_outlined,
                size: IconSize.x20,
              ),
              label: const Text('画像を追加'),
              onPressed: _canEdit ? _pickImage : null,
            ),
          ],
        ),
        if (authors.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(top: Space.x12),
            child: SelectBox(child: DropdownButton<String>(
              style: context.text.bodyLarge,
              isExpanded: true,
              value:
                  style?['author'] as String? ??
                  (authors.length == 1 ? authors.first : null),
              hint: const Text('画風に使う作者タグを選択'),
              items: [
                for (final author in authors)
                  DropdownMenuItem(value: author, child: Text(author)),
                const DropdownMenuItem(value: '', child: Text('VLMの画風分析を使用')),
              ],
              onChanged: _canEdit
                  ? (value) {
                      if (value != null) {
                        _operate(() => _repo!.chooseAuthor(_session!, value));
                      }
                    }
                  : null,
            )),
          ),
      ],
    );
  }

  Widget _turn(GalleryJson turn, bool latest) {
    final colors = Theme.of(context).colorScheme;
    final plan = turn['plan'] as GalleryJson?;
    final job = turn['job'] as GalleryJson?;
    final changedReferences =
        plan != null && !_sameReferences(plan['references'] as GalleryJson);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Align(
          alignment: Alignment.centerRight,
          child: Card(
            color: context.colors.selected,
            child: Padding(
              padding: EdgeInsets.all(context.cardPadding),
              child: SelectableText(turn['message'] as String),
            ),
          ),
        ),
        if (const {'planning', 'submitting'}.contains(turn['state']))
          ListTile(
            contentPadding: EdgeInsets.zero,
            leading: const SizedBox.square(
              dimension: 20,
              child: CircularProgressIndicator(strokeWidth: 2),
            ),
            title: Text(_progress(turn)),
          ),
        if (turn['reply'] case final String reply)
          Padding(
            padding: const EdgeInsets.all(Space.x12),
            child: SelectableText(reply),
          ),
        if (turn['error'] case final String error)
          Padding(
            padding: const EdgeInsets.all(Space.x12),
            child: Text(error, style: TextStyle(color: colors.error)),
          ),
        if (latest && turn['state'] == 'ready' && plan != null)
          GenerationChatReview(
            key: ValueKey(turn['id']),
            plan: plan,
            draftEdits: turn['draftEdits'] as GalleryJson? ?? const {},
            enabled: _canEdit && !changedReferences,
            disabledReason: changedReferences
                ? '参照が変わりました。指示を送って生成案を更新してください。'
                : null,
            approve: (edits) => _approve(turn, edits),
          ),
        if (job != null)
          Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const SizedBox(height: Space.x12),
              LayoutBuilder(
                builder: (context, constraints) {
                  final ids = (job['mediaIds'] as List).cast<String>();
                  final width = ids.length == 1
                      ? constraints.maxWidth.clamp(0.0, 480.0)
                      : ((constraints.maxWidth - Space.x12) / 2).clamp(
                          0.0,
                          320.0,
                        );
                  return Wrap(
                    alignment: WrapAlignment.center,
                    spacing: Space.x12,
                    runSpacing: Space.x12,
                    children: [
                      for (final id in ids)
                        SizedBox(
                          key: ValueKey(id),
                          width: width,
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              _ChatImage(repo: _images!, id: id),
                              TextButton.icon(
                                onPressed: _canEdit
                                    ? () => _useGeneratedImage(id)
                                    : null,
                                icon: const Icon(
                                  Icons.add_photo_alternate_outlined,
                                ),
                                label: const Text('参照に使う'),
                              ),
                            ],
                          ),
                        ),
                    ],
                  );
                },
              ),
              Text(_jobLabel(job), style: context.text.bodySmall),
              if (job['error'] case final String error)
                Text(error, style: TextStyle(color: context.colors.danger)),
              if (!_terminal.contains(job['state'])) ...[
                const SizedBox(height: Space.x8),
                const LinearProgressIndicator(),
              ],
              if (plan != null)
                ExpansionTile(
                  tilePadding: EdgeInsets.zero,
                  shape: const Border(),
                  title: const Text('今回のプロンプトと設定'),
                  children: [
                    for (final entry
                        in (plan['parameters'] as GalleryJson).entries)
                      if (entry.value != null)
                        ListTile(
                          contentPadding: EdgeInsets.zero,
                          title: Text(
                            (plan['editable']?[entry.key]?['label'] ??
                                    entry.key)
                                .toString(),
                          ),
                          subtitle: SelectableText(entry.value.toString()),
                        ),
                  ],
                ),
              const SizedBox(height: Space.x16),
            ],
          ),
      ],
    );
  }

  bool _sameReferences(GalleryJson previous) =>
      previous.length == _references.length &&
      previous.entries.every((entry) {
        final current = _references[entry.key] as GalleryJson?;
        if (current == null) return false;
        return (entry.value as GalleryJson).entries.every(
          (value) => value.key == 'authors'
              ? listEquals(value.value as List, current['authors'] as List)
              : value.value == current[value.key],
        );
      });

  /// References, the instruction and its button, always at the bottom.
  Widget _composerBar() => ConstrainedBox(
    constraints: BoxConstraints(
      maxHeight: MediaQuery.sizeOf(context).height * 0.5,
    ),
    child: DecoratedBox(
      decoration: BoxDecoration(
        border: Border(top: BorderSide(color: context.colors.divider)),
      ),
      child: SingleChildScrollView(
        reverse: true,
        padding: EdgeInsets.symmetric(
          horizontal: context.pageMargin,
          vertical: Space.x12,
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _referenceList(),
            const SizedBox(height: Space.x16),
            LabeledField(label: '描きたい内容・変えたいところ', child: TextField(
              controller: _composer,
              minLines: 1,
              maxLines: 4,
              maxLength: 4000,
              decoration: const InputDecoration(
                label: FieldLabel('描きたい内容・変えたいところ'),
                hintText: '例：猫耳の女の子を夕暮れの海辺で描いて',
                counterText: '',
              ),
            )),
            const SizedBox(height: Space.x12),
            FilledButton.icon(
              onPressed: _canEdit ? _send : null,
              icon: const Icon(Icons.auto_awesome),
              label: const Text('生成案を作成'),
            ),
          ],
        ),
      ),
    ),
  );

  @override
  Widget build(BuildContext context) {
    final turns = _turns;
    return Scaffold(
      appBar: AppBar(
        title: const Text('画像生成'),
        actions: [
          IconButton(
            tooltip: '会話履歴',
            icon: const Icon(Icons.history),
            onPressed: !_initialized || _busy ? null : _showHistory,
          ),
          IconButton(
            tooltip: '作者タグとLoRA',
            icon: const Icon(Icons.link),
            onPressed: !_initialized || _busy
                ? null
                : () => Navigator.of(context).push<void>(
                    MaterialPageRoute(
                      builder: (_) => GenerationChatLorasPage(
                        repo: _repo!,
                        loadArtists: widget.loadArtists,
                        connectComfy: () async {
                          await _service.start();
                        },
                      ),
                    ),
                  ),
          ),
          IconButton(
            tooltip: '手動で画像生成',
            icon: const Icon(Icons.tune),
            onPressed: _images == null ? null : _manual,
          ),
          if (widget.viewImages != null)
            IconButton(
              tooltip: 'ホストの生成画像',
              icon: const Icon(Icons.photo_library_outlined),
              onPressed: widget.viewImages,
            ),
          IconButton(
            tooltip: '会話を更新',
            icon: const Icon(Icons.refresh),
            onPressed: _busy ? null : (_initialized ? _refresh : _initialize),
          ),
        ],
      ),
      body: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 960),
            child: Column(
              children: [
                if (_busy) const LinearProgressIndicator(),
                if (!_initialized && _busy)
                  const ListTile(title: Text('このPCの生成サービスを準備中…')),
                if (_connectingComfy)
                  const ListTile(title: Text('ComfyUIを起動・接続中…')),
                if (_error case final error?)
                  ListTile(
                    leading: const Icon(Icons.error_outline),
                    title: Text(error),
                  ),
                Expanded(
                  child: ListView.builder(
                    controller: _scroll,
                    padding: const EdgeInsets.fromLTRB(Space.x12, Space.x12, Space.x12, Space.x24),
                    itemCount: turns.isEmpty ? 1 : turns.length,
                    itemBuilder: (context, index) => turns.isEmpty
                        ? (_initialized
                              ? const Center(child: Text('描きたい画像を日本語で伝えてください。'))
                              : const SizedBox.shrink())
                        : _turn(turns[index], index == turns.length - 1),
                  ),
                ),
                if (_initialized) _composerBar(),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _ReferenceDialog extends StatefulWidget {
  final GenerationChatReference reference;
  final List<GalleryJson>? recent;
  final String? currentId;

  const _ReferenceDialog({
    required this.reference,
    this.recent,
    this.currentId,
  });

  @override
  State<_ReferenceDialog> createState() => _ReferenceDialogState();
}

class _ReferenceDialogState extends State<_ReferenceDialog> {
  String _role = 'character';
  String _target = '';
  late String _selected = widget.currentId ?? '';
  late final Future<Uint8List> _preview = widget.reference.image();

  @override
  Widget build(BuildContext context) {
    return FutureBuilder<Uint8List>(
      future: _preview,
      builder: (context, snapshot) => AlertDialog(
        title: const Text('参照画像を追加'),
        content: SizedBox(
          width: 440,
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('${widget.reference.title} · ${widget.reference.page}ページ'),
                if (snapshot.hasData)
                  Center(
                    child: Image.memory(
                      snapshot.data!,
                      height: 160,
                      fit: BoxFit.contain,
                      cacheWidth: 440,
                      errorBuilder: (_, _, _) => const Text('画像のプレビューを表示できません'),
                    ),
                  )
                else if (snapshot.hasError)
                  const Text('参照画像を読み込めませんでした')
                else
                  const LinearProgressIndicator(),
                if (widget.recent case final recent? when recent.isNotEmpty)
                  LabeledField(label: '追加先の会話', child: DropdownButtonFormField<String>(
                    style: context.text.bodyLarge,
                    isExpanded: true,
                    initialValue: _selected,
                    decoration: const InputDecoration(label: FieldLabel('追加先の会話')),
                    items: [
                      const DropdownMenuItem(value: '', child: Text('新しい会話')),
                      for (final session in recent)
                        DropdownMenuItem(
                          value: session['id'] as String,
                          child: Text(
                            session['title'] as String,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                    ],
                    onChanged: (value) {
                      if (value != null) _selected = value;
                    },
                  )),
                const SizedBox(height: Space.x24),
                LabeledField(label: '使い方', child: DropdownButtonFormField<String>(
                  isExpanded: true,
                  style: context.text.bodyLarge,
                  initialValue: _role,
                  decoration: const InputDecoration(label: FieldLabel('使い方')),
                  items: [
                    for (final entry in generationReferenceRoles.entries)
                      DropdownMenuItem(
                        value: entry.key,
                        child: Text(entry.value),
                      ),
                  ],
                  onChanged: (value) {
                    if (value != null) _role = value;
                  },
                )),
                const SizedBox(height: Space.x24),
                LabeledField(label: '参照する対象（任意）', child: TextField(
                  maxLength: 300,
                  decoration: const InputDecoration(
                    label: FieldLabel('参照する対象（任意）'),
                    hintText: '例：左の黒髪の人物',
                  ),
                  onChanged: (value) => _target = value.trim(),
                )),
              ],
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('キャンセル'),
          ),
          FilledButton(
            onPressed: !snapshot.hasData
                ? null
                : () => Navigator.pop(context, (
                    role: _role,
                    target: _target,
                    sessionId: widget.recent == null ? null : _selected,
                    image: snapshot.data!,
                  )),
            child: const Text('この参照を使う'),
          ),
        ],
      ),
    );
  }
}

class _ConversationHistory extends StatefulWidget {
  final GenerationChatRepository repo;
  final String? currentId;
  const _ConversationHistory({required this.repo, required this.currentId});

  @override
  State<_ConversationHistory> createState() => _ConversationHistoryState();
}

class _ConversationHistoryState extends State<_ConversationHistory> {
  final _items = <GalleryJson>[];
  bool _loading = false;
  bool _more = true;
  String? _error;

  @override
  void initState() {
    super.initState();
    _next();
  }

  Future<void> _next() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final before = (_items.lastOrNull?['updated'] as num?)?.toDouble();
      final page = await widget.repo.sessions(before: before);
      if (mounted) {
        setState(() {
          _items.addAll(page);
          _more = page.length == 50;
        });
      }
    } catch (error) {
      if (mounted) setState(() => _error = generationChatError(error));
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: const Text('会話履歴'),
    content: SizedBox(
      width: 500,
      height: 360,
      child: ListView(
        children: [
          for (final item in _items)
            ListTile(
              title: Text(
                item['title'] as String,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
              ),
              selected: item['id'] == widget.currentId,
              onTap: () => Navigator.pop(context, item['id']),
            ),
          if (_loading) const LinearProgressIndicator(),
          if (_error case final error?) Text(error),
          if (!_loading && _more)
            TextButton(
              onPressed: _next,
              child: Text(_error == null ? '以前の会話を読み込む' : '再試行'),
            ),
          if (!_loading && !_more && _items.isEmpty)
            const Text('保存された会話はありません'),
        ],
      ),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('閉じる'),
      ),
      FilledButton.icon(
        onPressed: () => Navigator.pop(context, ''),
        icon: const Icon(Icons.add),
        label: const Text('新しい会話'),
      ),
    ],
  );
}

class _ChatImage extends StatefulWidget {
  final GeneratedMediaRepository repo;
  final String id;
  const _ChatImage({required this.repo, required this.id});

  @override
  State<_ChatImage> createState() => _ChatImageState();
}

class _ChatImageState extends State<_ChatImage> {
  late final Future<Uint8List> _thumbnail = widget.repo.thumbnail(widget.id);

  void _open() {
    final original = widget.repo.originalBytes(widget.id);
    showDialog<void>(
      context: context,
      builder: (context) => Dialog(
        child: FutureBuilder<Uint8List>(
          future: original,
          builder: (context, snapshot) {
            if (snapshot.hasError) {
              return const Padding(
                padding: EdgeInsets.all(Space.x24),
                child: Text('完成画像を開けませんでした'),
              );
            }
            if (!snapshot.hasData) {
              return const SizedBox.square(
                dimension: 160,
                child: Center(child: CircularProgressIndicator()),
              );
            }
            return InteractiveViewer(child: Image.memory(snapshot.data!));
          },
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) => ClipRRect(
    borderRadius: BorderRadius.circular(Corner.x12),
    child: FutureBuilder<Uint8List>(
      future: _thumbnail,
      builder: (context, snapshot) => snapshot.hasData
          ? InkWell(
              onTap: _open,
              child: Image.memory(
                snapshot.data!,
                fit: BoxFit.fitWidth,
                semanticLabel: '完成した画像',
              ),
            )
          : ColoredBox(
              color: context.colors.surface,
              child: SizedBox(
                height: 240,
                child: Center(
                  child: snapshot.hasError
                      ? const Icon(Icons.broken_image_outlined)
                      : const SizedBox.square(
                          dimension: 20,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        ),
                ),
              ),
            ),
    ),
  );
}
