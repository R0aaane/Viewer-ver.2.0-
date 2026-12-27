import 'dart:async';

import 'package:flutter/material.dart';

import '../app/design_tokens.dart';
import '../database/tag_service.dart';
import '../models/mediaItem.dart';
import '../models/tag.dart' as model;
import 'widgets/scene_ui.dart';
import '../widgets/design_parts.dart';

class TagAssignAfterImportPage extends StatefulWidget {
  final List<MediaItem> items;
  final TagService tagService;
  final String? title;
  final String? applyLabel;

  const TagAssignAfterImportPage({
    super.key,
    required this.items,
    required this.tagService,
    this.title,
    this.applyLabel,
  });

  @override
  State<TagAssignAfterImportPage> createState() => _TagAssignAfterImportPageState();
}

class _TagAssignAfterImportPageState extends State<TagAssignAfterImportPage> {
  model.TagCategory _selectedCategory = model.TagCategory.artist;
  final TextEditingController _tagController = TextEditingController();

  final List<model.Tag> _pending = <model.Tag>[];
  List<TagWithId> _master = <TagWithId>[];

  bool _loadingMaster = false;
  bool _saving = false;
  Timer? _debounce;

  @override
  void initState() {
    super.initState();
    _refreshMaster();
    _tagController.addListener(_handleTagTextChanged);
  }

  @override
  void dispose() {
    _debounce?.cancel();
    _tagController
      ..removeListener(_handleTagTextChanged)
      ..dispose();
    super.dispose();
  }

  void _handleTagTextChanged() {
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 250), () {
      if (mounted) {
        _refreshMaster();
      }
    });
  }

  Future<void> _refreshMaster() async {
    if (_saving) return;
    setState(() => _loadingMaster = true);
    try {
      final contains = _tagController.text.trim();
      final rows = await widget.tagService.listTagMasterByCategory(
        _selectedCategory,
        contains: contains.isEmpty ? null : contains,
        limit: 200,
      );
      if (!mounted) return;
      setState(() => _master = rows);
    } finally {
      if (mounted) {
        setState(() => _loadingMaster = false);
      }
    }
  }

  bool _isPending(model.Tag tag) {
    return _pending.any(
      (entry) => entry.category == tag.category && entry.name == tag.name,
    );
  }

  void _addExisting(model.Tag tag) {
    final next = model.Tag(name: tag.name, category: tag.category);
    if (_isPending(next)) {
      return;
    }
    setState(() => _pending.add(next));
  }

  String? _normalizeTag(String input) {
    var value = input.trim();
    if (value.isEmpty) return null;
    if (value.startsWith('#')) value = value.substring(1);
    value = value.trim();
    if (value.isEmpty || value.contains(RegExp(r'\s'))) {
      return null;
    }
    return value;
  }

  void _addPendingTag() {
    final name = _normalizeTag(_tagController.text);
    if (name == null) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('タグが無効です。空白を含まない 1 語で入力してください。'),
        ),
      );
      return;
    }

    final tag = model.Tag(name: name, category: _selectedCategory);
    if (_isPending(tag)) {
      _tagController.clear();
      return;
    }

    setState(() {
      _pending.add(tag);
      _tagController.clear();
    });
    _refreshMaster();
  }

  Future<void> _save() async {
    if (_pending.isEmpty) {
      if (mounted) {
        Navigator.pop(context, false);
      }
      return;
    }

    setState(() => _saving = true);
    try {
      for (final tag in _pending) {
        await widget.tagService.addTagToItems(widget.items, tag);
      }
      if (!mounted) return;
      Navigator.pop(context, true);
    } catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        errorSnackBar('タグ付けに失敗しました: $error'),
      );
    } finally {
      if (mounted) {
        setState(() => _saving = false);
      }
    }
  }

  String _categoryLabel(model.TagCategory category) {
    switch (category) {
      case model.TagCategory.artist:
        return '作家';
      case model.TagCategory.series:
        return 'シリーズ';
      case model.TagCategory.mediaType:
        return '種別';
      case model.TagCategory.character:
        return 'キャラ';
      case model.TagCategory.free:
        return '自由';
    }
  }

  @override
  Widget build(BuildContext context) {
    final count = widget.items.length;
    final title = widget.title ?? 'タグ付け（$count件）';
    final applyLabel = widget.applyLabel ?? '$count件にタグを付ける';

    return Scaffold(
      appBar: AppBar(
        title: Text(title),
        actions: [
          TextButton(
            onPressed: _saving ? null : () => Navigator.pop(context, false),
            child: const Text('閉じる'),
          ),
          const SizedBox(width: Space.x8),
        ],
      ),
      body: SafeArea(
        child: Padding(
          padding: EdgeInsets.all(context.pageMargin),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Expanded(
                child: LayoutBuilder(
                  builder: (context, constraints) {
                    // Without room for two panes the page scrolls as a whole.
                    final compact =
                        constraints.maxWidth < Breakpoint.medium ||
                        constraints.maxHeight <
                            MediaQuery.textScalerOf(context).scale(480);
                    Widget fill(Widget child) =>
                        compact ? child : Expanded(child: child);
                    final form = SceneSurfaceCard(
                child: LayoutBuilder(
                  builder: (context, constraints) {
                    final compact = constraints.maxWidth < Breakpoint.medium;
                    final categoryField = LabeledField(label: 'カテゴリ', child: DropdownButtonFormField<model.TagCategory>(
                      style: context.text.bodyLarge,
                      value: _selectedCategory,
                      isExpanded: true,
                      decoration: const InputDecoration(
                        label: FieldLabel('カテゴリ'),
                      ),
                      onChanged: _saving
                          ? null
                          : (value) {
                              if (value == null) return;
                              setState(() => _selectedCategory = value);
                              _refreshMaster();
                            },
                      items: model.TagCategory.values
                          .map(
                            (category) => DropdownMenuItem(
                              value: category,
                              child: Text(_categoryLabel(category)),
                            ),
                          )
                          .toList(growable: false),
                    ));

                    final inputField = TextField(
                      controller: _tagController,
                      enabled: !_saving,
                      decoration: const InputDecoration(
                        label: FieldLabel('タグ名'),
                        hintText: '#タグを入力',
                      ),
                      onSubmitted: (_) => _addPendingTag(),
                    );

                    final addButton = OutlinedButton.icon(
                      onPressed: _saving ? null : _addPendingTag,
                      icon: const Icon(Icons.add),
                      label: const Text('追加'),
                    );

                    if (compact) {
                      return Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          categoryField,
                          const SizedBox(height: Space.x24),
                          LabeledField(label: 'タグ名', child: inputField),
                          const SizedBox(height: Space.x12),
                          addButton,
                        ],
                      );
                    }

                    return Row(
                      crossAxisAlignment: CrossAxisAlignment.end,
                      children: [
                        SizedBox(width: 180, child: categoryField),
                        const SizedBox(width: Space.x12),
                        Expanded(child: LabeledField(label: 'タグ名', child: inputField)),
                        const SizedBox(width: Space.x12),
                        addButton,
                      ],
                    );
                  },
                ),
              );
                    final masterPanel = SceneSurfaceCard(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          SceneSectionHeader(
                            title: '既存タグ候補',
                            trailing: _loadingMaster
                                ? const SizedBox(
                                    width: 20,
                                    height: 20,
                                    child: CircularProgressIndicator(strokeWidth: 2),
                                  )
                                : null,
                          ),
                          fill(
                            _master.isEmpty
                                ? const SceneEmptyState(
                                    icon: Icons.label_outline,
                                    title: '候補がありません',
                                    message: '入力中の文字列やカテゴリに一致する既存タグが見つかりません。',
                                  )
                                : ListView.separated(
                                    shrinkWrap: compact,
                                    physics: compact
                                        ? const NeverScrollableScrollPhysics()
                                        : null,
                                    itemCount: _master.length,
                                    separatorBuilder: (_, __) => const Divider(height: 1),
                                    itemBuilder: (context, index) {
                                      final tag = _master[index].tag;
                                      final pending = _isPending(tag);
                                      return ListTile(
                                        contentPadding: const EdgeInsets.symmetric(horizontal: Space.x4),
                                        title: Text(
                                          tag.name,
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                        ),
                                        trailing: Icon(
                                          pending ? Icons.check : Icons.add,
                                          size: IconSize.x20,
                                        ),
                                        onTap: _saving || pending ? null : () => _addExisting(tag),
                                      );
                                    },
                                  ),
                          ),
                        ],
                      ),
                    );

                    final pendingPanel = SceneSurfaceCard(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          const SceneSectionHeader(title: '追加予定'),
                          fill(
                            _pending.isEmpty
                                ? const SceneEmptyState(
                                    icon: Icons.sell_outlined,
                                    title: 'まだタグは選ばれていません',
                                    message: '既存タグをタップするか、新しいタグ名を入力して追加してください。',
                                  )
                                : SingleChildScrollView(
                                    child: Wrap(
                                      spacing: Space.x8,
                                      runSpacing: Space.x8,
                                      children: _pending
                                          .map(
                                            (tag) => InputChip(
                                              label: Text(
                                                '${_categoryLabel(tag.category)}: ${tag.name}',
                                              ),
                                              onDeleted: _saving
                                                  ? null
                                                  : () => setState(() => _pending.remove(tag)),
                                            ),
                                          )
                                          .toList(growable: false),
                                    ),
                                  ),
                          ),
                        ],
                      ),
                    );

                    if (compact) {
                      return SingleChildScrollView(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            form,
                            const SizedBox(height: Space.x16),
                            pendingPanel,
                            const SizedBox(height: Space.x16),
                            masterPanel,
                          ],
                        ),
                      );
                    }

                    return Column(
                      children: [
                        form,
                        const SizedBox(height: Space.x16),
                        Expanded(
                          child: Row(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              Expanded(child: masterPanel),
                              const SizedBox(width: Space.x16),
                              Expanded(child: pendingPanel),
                            ],
                          ),
                        ),
                      ],
                    );
                  },
                ),
              ),
              const SizedBox(height: Space.x16),
              FilledButton.icon(
                onPressed: _saving ? null : _save,
                icon: _saving
                    ? const SizedBox(
                        width: 20,
                        height: 20,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(Icons.sell),
                label: Text(_saving ? '保存中...' : applyLabel),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
