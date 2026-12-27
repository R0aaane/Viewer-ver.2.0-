import 'dart:async';

import 'package:flutter/material.dart';

import '../app/design_tokens.dart';
import 'design_parts.dart';

final _tokenBeforeCursor = RegExp(r'\S+$');
final _tokenAfterCursor = RegExp(r'^\S+');

const defaultHitomiSearchOrdering = 'orderby:popular orderbykey:week';

bool isHitomiOrderingTerm(String term) {
  final key = term.split(':').first.toLowerCase();
  return const {
    'orderby',
    'sortby',
    'orderbykey',
    'sortbykey',
    'orderkey',
    'sortkey',
    'orderbydirection',
    'sortbydirection',
  }.contains(key);
}

String hitomiQueryWithOrdering(String raw, String ordering) {
  final query = raw.trim();
  if (query.isEmpty || query.split(RegExp(r'\s+')).any(isHitomiOrderingTerm)) {
    return query;
  }
  return '$ordering $query';
}

class HitomiSearchField<T extends Object> extends StatelessWidget {
  const HitomiSearchField({
    super.key,
    required this.controller,
    required this.focusNode,
    required this.suggestions,
    required this.queryFor,
    required this.labelFor,
    required this.onSearch,
    this.iconFor,
    this.namespaceFor,
    this.countFor,
  });

  final TextEditingController controller;
  final FocusNode focusNode;
  final FutureOr<Iterable<T>> Function(String token) suggestions;
  final String Function(T) queryFor;
  final String Function(T) labelFor;
  final VoidCallback onSearch;
  final IconData Function(T)? iconFor;
  final String? Function(T)? namespaceFor;
  final int? Function(T)? countFor;

  @override
  Widget build(BuildContext context) {
    var selectedOnSubmit = false;
    TextEditingValue? beforeSelection;
    return RawAutocomplete<({T suggestion, TextEditingValue source})>(
      textEditingController: controller,
      focusNode: focusNode,
      displayStringForOption: (_) {
        // RawAutocomplete writes this string before it calls onSelected.
        beforeSelection = controller.value;
        return controller.text;
      },
      optionsBuilder: (value) async {
        final match = _activeToken(value);
        if (match == null) return [];
        final options = await suggestions(match.group(0)!.toLowerCase());
        return [
          for (final option in options) (suggestion: option, source: value),
        ];
      },
      onSelected: (option) {
        selectedOnSubmit = true;
        final value = beforeSelection!;
        final token = _activeToken(value);
        if (token == null ||
            token.group(0) != _activeToken(option.source)?.group(0) ||
            (value.isComposingRangeValid && !value.composing.isCollapsed)) {
          controller.value = value;
          return;
        }
        final suffix = value.text.substring(token.end);
        final end = _tokenAfterCursor.firstMatch(suffix)?.end ?? 0;
        controller.value = _completeQuery(
          value.text.substring(0, token.start),
          queryFor(option.suggestion),
          suffix.substring(end),
        );
      },
      fieldViewBuilder: (context, controller, focusNode, submitOption) {
        return LabeledField(label: '検索タグ', child: TextField(
          controller: controller,
          focusNode: focusNode,
          maxLines: 3,
          minLines: 1,
          decoration: const InputDecoration(
            prefixIcon: Icon(Icons.search),
            label: FieldLabel('検索タグ'),
            hintText: 'artist:名前 language:japanese',
          ),
          textInputAction: TextInputAction.search,
          onEditingComplete: () {
            selectedOnSubmit = false;
            submitOption();
            if (!selectedOnSubmit) onSearch();
          },
        ));
      },
      optionsViewBuilder: (context, onSelected, options) {
        final highlighted = AutocompleteHighlightedOption.of(context);
        final values = options.toList(growable: false);
        return Align(
          alignment: Alignment.topLeft,
          child: Material(
            elevation: 6,
            borderRadius: BorderRadius.circular(Corner.x8),
            clipBehavior: Clip.antiAlias,
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 520, maxHeight: 240),
              child: ListView.builder(
                padding: EdgeInsets.zero,
                shrinkWrap: true,
                itemCount: values.length,
                itemBuilder: (context, index) {
                  final option = values[index];
                  final suggestion = option.suggestion;
                  final namespace = namespaceFor?.call(suggestion);
                  final count = countFor?.call(suggestion);
                  return ListTile(
                    selected: index == highlighted,
                    selectedTileColor: Theme.of(
                      context,
                    ).colorScheme.secondaryContainer,
                    leading: Icon(
                      iconFor?.call(suggestion) ?? Icons.sell_outlined,
                    ),
                    title: Text(labelFor(suggestion)),
                    subtitle: namespace == null ? null : Text(namespace),
                    trailing: count == null ? null : Text('$count'),
                    onTap: () => onSelected(option),
                  );
                },
              ),
            ),
          ),
        );
      },
    );
  }

  Match? _activeToken(TextEditingValue value) {
    final cursor = value.selection.isValid
        ? value.selection.baseOffset.clamp(0, value.text.length)
        : value.text.length;
    return _tokenBeforeCursor.firstMatch(value.text.substring(0, cursor));
  }

  TextEditingValue _completeQuery(String before, String tag, String after) {
    final leading = '$before$tag';
    return TextEditingValue(
      text: after.isEmpty ? '$leading ' : '$leading$after',
      selection: TextSelection.collapsed(offset: leading.length + 1),
    );
  }
}

class HitomiSearchPager extends StatelessWidget {
  const HitomiSearchPager({
    super.key,
    required this.page,
    required this.pageSize,
    required this.itemCount,
    required this.total,
    required this.onPageChanged,
  });

  final int page;
  final int pageSize;
  final int itemCount;
  final int total;
  final ValueChanged<int>? onPageChanged;

  @override
  Widget build(BuildContext context) {
    final start = page * pageSize;
    final pages = (total + pageSize - 1) ~/ pageSize;
    final theme = Theme.of(context);
    return Card(
      margin: const EdgeInsets.only(bottom: Space.x8),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: Space.x12, vertical: Space.x4),
        child: Wrap(
          alignment: WrapAlignment.spaceBetween,
          crossAxisAlignment: WrapCrossAlignment.center,
          spacing: Space.x12,
          children: [
            Text(
              '${total}件中 ${start + 1}〜${start + itemCount}件を表示',
              style: theme.textTheme.titleSmall,
            ),
            if (pages > 1)
              Wrap(
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  IconButton(
                    tooltip: '最初のページ',
                    onPressed: page == 0 ? null : _goTo(0),
                    icon: const Icon(Icons.first_page),
                  ),
                  IconButton(
                    tooltip: '前のページ',
                    onPressed: page == 0 ? null : _goTo(page - 1),
                    icon: const Icon(Icons.chevron_left),
                  ),
                  TextButton(
                    onPressed: onPageChanged == null
                        ? null
                        : () => _choosePage(context, pages),
                    child: Text('${page + 1} / $pages ページ'),
                  ),
                  IconButton(
                    tooltip: '次のページ',
                    onPressed: page + 1 >= pages ? null : _goTo(page + 1),
                    icon: const Icon(Icons.chevron_right),
                  ),
                  IconButton(
                    tooltip: '最後のページ',
                    onPressed: page + 1 >= pages ? null : _goTo(pages - 1),
                    icon: const Icon(Icons.last_page),
                  ),
                ],
              ),
          ],
        ),
      ),
    );
  }

  VoidCallback? _goTo(int target) =>
      onPageChanged == null ? null : () => onPageChanged!(target);

  Future<void> _choosePage(BuildContext context, int pages) async {
    final formKey = GlobalKey<FormState>();
    var destination = 0;
    final nextPage = await showDialog<int>(
      context: context,
      builder: (dialogContext) {
        void submit() {
          if (formKey.currentState!.validate()) {
            Navigator.pop(dialogContext, destination - 1);
          }
        }

        return AlertDialog(
          title: const Text('ページへ移動'),
          content: Form(
            key: formKey,
            child: LabeledField(label: 'ページ番号（1〜$pages）', child: TextFormField(
              autofocus: true,
              keyboardType: TextInputType.number,
              decoration: InputDecoration(label: FieldLabel('ページ番号（1〜$pages）')),
              onChanged: (value) => destination = int.tryParse(value) ?? 0,
              onFieldSubmitted: (_) => submit(),
              validator: (_) => destination >= 1 && destination <= pages
                  ? null
                  : '1〜$pages のページ番号を入力してください。',
            )),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogContext),
              child: const Text('キャンセル'),
            ),
            FilledButton(onPressed: submit, child: const Text('移動')),
          ],
        );
      },
    );
    if (context.mounted && nextPage != null && nextPage != page) {
      onPageChanged?.call(nextPage);
    }
  }
}
