import 'package:flutter/material.dart';

import '../app/design_tokens.dart';
import '../repository/generated_media_repository.dart';
import '../repository/generation_chat_repository.dart';
import '../widgets/design_parts.dart';

class GenerationChatLorasPage extends StatefulWidget {
  final GenerationChatRepository repo;
  final Future<List<String>> Function()? loadArtists;
  final Future<void> Function() connectComfy;

  const GenerationChatLorasPage({
    super.key,
    required this.repo,
    this.loadArtists,
    required this.connectComfy,
  });

  @override
  State<GenerationChatLorasPage> createState() =>
      _GenerationChatLorasPageState();
}

class _GenerationChatLorasPageState extends State<GenerationChatLorasPage> {
  GalleryJson? _data;
  List<String> _artists = [];
  bool _busy = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _run(widget.repo.loras);
    _loadArtists();
  }

  Future<void> _loadArtists() async {
    try {
      final artists = await widget.loadArtists?.call();
      if (mounted && artists != null) setState(() => _artists = artists);
    } catch (_) {
      // The exact author tag can still be entered manually.
    }
  }

  Future<void> _run(Future<GalleryJson> Function() operation) async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final value = await operation();
      if (mounted) setState(() => _data = value);
    } catch (error) {
      if (mounted) setState(() => _error = generationChatError(error));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _edit([GalleryJson? mapping]) async {
    final value = await showDialog<GalleryJson>(
      context: context,
      builder: (_) => _LoraEditor(
        options: _data!['options'] as GalleryJson,
        mapping: mapping,
        artists: _artists,
      ),
    );
    if (mounted && value != null) await _run(() => widget.repo.saveLora(value));
  }

  @override
  Widget build(BuildContext context) {
    final mappings =
        (_data?['items'] as List?)?.cast<GalleryJson>() ?? const [];
    final hasChoices = (_data?['options'] as GalleryJson?)?.isNotEmpty ?? false;
    return Scaffold(
      appBar: AppBar(title: const Text('作者タグとLoRA')),
      body: ListView(
        padding: EdgeInsets.all(context.pageMargin),
        children: [
          Wrap(
            spacing: Space.x12,
            runSpacing: Space.x8,
            children: [
              FilledButton.icon(
                onPressed: _busy || !hasChoices ? null : () => _edit(),
                icon: const Icon(Icons.add),
                label: const Text('関連付けを追加'),
              ),
              OutlinedButton.icon(
                onPressed: _busy
                    ? null
                    : () => _run(() async {
                        await widget.connectComfy();
                        return widget.repo.loras();
                      }),
                icon: const Icon(Icons.sync),
                label: const Text('ComfyUIからLoRAを読み込む'),
              ),
            ],
          ),
          if (_busy) const LinearProgressIndicator(),
          if (_error case final error?)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: Space.x12),
              child: Text(
                error,
                style: TextStyle(color: context.colors.danger),
              ),
            ),
          if (!_busy && _data != null && !hasChoices)
            const ListTile(title: Text('使用できるLoRAがありません')),
          for (final mapping in mappings)
            ListTile(
              title: Text('${mapping['artist']} · ${mapping['family']}'),
              subtitle: Text(
                '${mapping['lora']}\nモデル ${mapping['modelStrength']} · CLIP ${mapping['clipStrength']}',
              ),
              onTap: _busy ? null : () => _edit(mapping),
              trailing: IconButton(
                tooltip: '関連付けを解除',
                onPressed: _busy
                    ? null
                    : () => _run(() => widget.repo.removeLora(mapping)),
                icon: const Icon(Icons.link_off),
              ),
            ),
        ],
      ),
    );
  }
}

class _LoraEditor extends StatefulWidget {
  final GalleryJson options;
  final GalleryJson? mapping;
  final List<String> artists;

  const _LoraEditor({
    required this.options,
    required this.mapping,
    required this.artists,
  });

  @override
  State<_LoraEditor> createState() => _LoraEditorState();
}

class _LoraEditorState extends State<_LoraEditor> {
  final _form = GlobalKey<FormState>();
  late String _artist = widget.mapping?['artist'] as String? ?? '';
  late String? _family =
      widget.mapping?['family'] as String? ?? widget.options.keys.firstOrNull;
  late String? _lora = widget.mapping?['lora'] as String?;
  late String _trigger = widget.mapping?['trigger'] as String? ?? '';
  late double _model =
      (widget.mapping?['modelStrength'] as num?)?.toDouble() ?? 0.8;
  late double _clip =
      (widget.mapping?['clipStrength'] as num?)?.toDouble() ?? 0.8;

  Widget _strength(String label, double value, ValueChanged<double> changed) =>
      Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('$label  ${value.toStringAsFixed(2)}'),
          Slider(
            value: value,
            min: -2,
            max: 2,
            divisions: 80,
            label: value.toStringAsFixed(2),
            onChanged: changed,
          ),
        ],
      );

  @override
  Widget build(BuildContext context) {
    final choices =
        (widget.options[_family] as List?)?.cast<String>() ?? const <String>[];
    return AlertDialog(
      title: Text(widget.mapping == null ? '作者タグをLoRAに関連付ける' : 'LoRAの関連付けを編集'),
      content: SizedBox(
        width: 500,
        child: Form(
          key: _form,
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (widget.mapping == null)
                  Autocomplete<String>(
                    initialValue: TextEditingValue(text: _artist),
                    optionsBuilder: (input) => input.text.isEmpty
                        ? const Iterable<String>.empty()
                        : widget.artists
                              .where(
                                (artist) => artist.toLowerCase().contains(
                                  input.text.toLowerCase(),
                                ),
                              )
                              .take(12),
                    onSelected: (value) => _artist = value,
                    fieldViewBuilder: (context, controller, focus, submit) =>
                        LabeledField(label: '作者タグ', child: TextFormField(
                          controller: controller,
                          focusNode: focus,
                          maxLength: 160,
                          decoration: const InputDecoration(label: FieldLabel('作者タグ')),
                          onChanged: (value) => _artist = value,
                          onFieldSubmitted: (_) => submit(),
                          validator: (value) => (value?.trim().isEmpty ?? true)
                              ? '作者タグを入力してください'
                              : null,
                        )),
                  )
                else
                  ListTile(
                    contentPadding: EdgeInsets.zero,
                    title: Text('$_artist · $_family'),
                  ),
                if (widget.mapping == null)
                  LabeledField(label: 'モデル系列', child: DropdownButtonFormField<String>(
                    isExpanded: true,
                    style: context.text.bodyLarge,
                    initialValue: _family,
                    decoration: const InputDecoration(label: FieldLabel('モデル系列')),
                    items: [
                      for (final family in widget.options.keys)
                        DropdownMenuItem(value: family, child: Text(family)),
                    ],
                    onChanged: (family) => setState(() {
                      _family = family;
                      _lora = null;
                    }),
                  )),
                const SizedBox(height: Space.x24),
                LabeledField(label: 'LoRA', child: DropdownButtonFormField<String>(
                  style: context.text.bodyLarge,
                  key: ValueKey(_family),
                  initialValue: choices.contains(_lora) ? _lora : null,
                  isExpanded: true,
                  decoration: const InputDecoration(label: FieldLabel('LoRA')),
                  items: [
                    for (final name in choices)
                      DropdownMenuItem(
                        value: name,
                        child: Text(name, overflow: TextOverflow.ellipsis),
                      ),
                  ],
                  onChanged: (value) => setState(() => _lora = value),
                  validator: (value) =>
                      value == null ? '利用できるLoRAを選んでください' : null,
                )),
                const SizedBox(height: Space.x24),
                LabeledField(label: 'トリガーワード', child: TextFormField(
                  initialValue: _trigger,
                  maxLength: 400,
                  decoration: const InputDecoration(label: FieldLabel('トリガーワード')),
                  onChanged: (value) => _trigger = value,
                )),
                _strength(
                  'モデル強度',
                  _model,
                  (value) => setState(() => _model = value),
                ),
                _strength(
                  'CLIP強度',
                  _clip,
                  (value) => setState(() => _clip = value),
                ),
              ],
            ),
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('キャンセル'),
        ),
        FilledButton(
          onPressed: () {
            if (!_form.currentState!.validate() || _family == null) return;
            Navigator.pop(context, {
              'artist': _artist.trim(),
              'family': _family,
              'lora': _lora,
              'trigger': _trigger.trim(),
              'modelStrength': _model,
              'clipStrength': _clip,
            });
          },
          child: const Text('保存'),
        ),
      ],
    );
  }
}
