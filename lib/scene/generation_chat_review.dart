import 'package:flutter/material.dart';

import '../app/design_tokens.dart';
import '../repository/generated_media_repository.dart';
import '../widgets/design_parts.dart';

const generationReferenceRoles = {
  'character': 'キャラクター',
  'style': '画風',
  'pose': 'ポーズ・構図',
  'scene': '背景・演出',
  'constraints': '維持する特徴',
};

class GenerationChatReview extends StatefulWidget {
  final GalleryJson plan;
  final GalleryJson draftEdits;
  final bool enabled;
  final String? disabledReason;
  final ValueChanged<GalleryJson> approve;

  const GenerationChatReview({
    super.key,
    required this.plan,
    this.draftEdits = const {},
    required this.enabled,
    this.disabledReason,
    required this.approve,
  });

  @override
  State<GenerationChatReview> createState() => _GenerationChatReviewState();
}

class _GenerationChatReviewState extends State<GenerationChatReview> {
  final _form = GlobalKey<FormState>();
  late final _edits = Map<String, dynamic>.of(widget.draftEdits);

  dynamic _parse(GalleryJson field, String text) => switch (field['type']) {
    'integer' => int.tryParse(text.trim()),
    'number' => double.tryParse(text.trim()),
    _ => text,
  };

  String? _validate(String key, GalleryJson field, String text) {
    final value = _parse(field, text);
    if (key == 'positive' && text.trim().isEmpty) return 'プロンプトを入力してください';
    if (field['type'] == 'integer' || field['type'] == 'number') {
      if (value is! num ||
          !value.isFinite ||
          value < field['min'] ||
          value > field['max']) {
        return '${field['min']}〜${field['max']}の値を入力してください';
      }
      final step = field['step'] as num?;
      if (step != null) {
        final units = (value - (field['min'] as num)) / step;
        if ((units - units.round()).abs() > 0.000001) {
          return '$step 刻みで入力してください';
        }
      }
    }
    return null;
  }

  Widget _field(String key, GalleryJson spec, dynamic value) {
    final label = spec['label'] as String? ?? key;
    final choices = (spec['choices'] as List?)?.cast<String>();
    if (choices != null) {
      return LabeledField(label: label, child: DropdownButtonFormField<String>(
        style: context.text.bodyLarge,
        initialValue: (_edits[key] ?? value) as String?,
        decoration: InputDecoration(label: FieldLabel(label)),
        isExpanded: true,
        items: [
          for (final choice in choices)
            DropdownMenuItem(
              value: choice,
              child: Text(choice, overflow: TextOverflow.ellipsis),
            ),
        ],
        onChanged: widget.enabled ? (choice) => _edits[key] = choice : null,
      ));
    }
    final text = spec['type'] == 'text';
    return LabeledField(label: label, child: TextFormField(
      initialValue: (_edits[key] ?? value)?.toString() ?? '',
      decoration: InputDecoration(label: FieldLabel(label)),
      enabled: widget.enabled,
      minLines: text ? 2 : 1,
      maxLines: text ? 5 : 1,
      maxLength: spec['maxLength'] as int? ?? (text ? 8192 : null),
      keyboardType: text
          ? TextInputType.multiline
          : const TextInputType.numberWithOptions(decimal: true, signed: true),
      validator: (input) => _validate(key, spec, input ?? ''),
      onChanged: (input) => _edits[key] = _parse(spec, input),
    ));
  }

  @override
  Widget build(BuildContext context) {
    final plan = widget.plan;
    final parameters = plan['parameters'] as GalleryJson;
    final editable = plan['editable'] as GalleryJson;
    final conditions = plan['conditions'] as GalleryJson;
    final techniques = plan['techniques'] as GalleryJson;
    final lora = plan['lora'] as GalleryJson?;
    final size = parameters['width'] == null || parameters['height'] == null
        ? ''
        : ' · ${parameters['width']} × ${parameters['height']}';
    return Card(
      margin: const EdgeInsets.symmetric(vertical: Space.x8),
      child: Padding(
        padding: EdgeInsets.all(context.cardPadding),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              '${plan['name']}$size',
              style: Theme.of(context).textTheme.titleMedium,
            ),
            if (lora != null) Text('LoRA  ${lora['lora']}（${lora['artist']}）'),
            if (techniques.isNotEmpty)
              Wrap(
                spacing: Space.x8,
                children: [
                  for (final entry in techniques.entries)
                    Chip(
                      label: Text(
                        '${generationReferenceRoles[entry.key]} · ${switch (entry.value) {
                          'controlnet' => 'ControlNet',
                          'ip_adapter' => 'IP-Adapter',
                          'image' => '画像入力',
                          _ => 'VLMの記述',
                        }}',
                      ),
                    ),
                ],
              ),
            Form(
              key: _form,
              child: ExpansionTile(
                key: const PageStorageKey('generation-chat-settings'),
                maintainState: true,
                tilePadding: EdgeInsets.zero,
                title: const Text('プロンプトと詳細設定'),
                children: [
                  for (final entry in conditions.entries)
                    if ((entry.value as String).isNotEmpty)
                      Align(
                        alignment: Alignment.centerLeft,
                        child: Padding(
                          padding: const EdgeInsets.only(bottom: Space.x4),
                          child: Text(
                            '${generationReferenceRoles[entry.key]}  ${entry.value}',
                          ),
                        ),
                      ),
                  for (final key in [
                    'positive',
                    'negative',
                    ...editable.keys.where(
                      (key) => key != 'positive' && key != 'negative',
                    ),
                  ])
                    if (editable[key] is GalleryJson)
                      Padding(
                        padding: const EdgeInsets.only(top: Space.x8),
                        child: _field(
                          key,
                          editable[key] as GalleryJson,
                          parameters[key],
                        ),
                      ),
                ],
              ),
            ),
            if (widget.disabledReason case final reason?) Text(reason),
            FilledButton.icon(
              onPressed: widget.enabled
                  ? () {
                      if (_form.currentState?.validate() ?? true) {
                        widget.approve(Map.of(_edits));
                      }
                    }
                  : null,
              icon: const Icon(Icons.auto_awesome),
              label: const Text('この内容で生成する'),
            ),
          ],
        ),
      ),
    );
  }
}
