import 'package:flutter/material.dart';

import '../../../../../app/design_tokens.dart';
import '../models/saved_media_filter_state.dart';
import '../../../../../widgets/cover_parts.dart';
import '../../../../../widgets/design_parts.dart';

class SavedMediaFilterBar extends StatelessWidget {
  const SavedMediaFilterBar({
    super.key,
    required this.filter,
    required this.authors,
    required this.suggestedTags,
    required this.tagQueryController,
    required this.onSelectAuthor,
    required this.onToggleFavoritesOnly,
    required this.onTagQueryChanged,
    required this.onClearFilters,
  });

  final SavedMediaFilterState filter;
  final List<String> authors;
  final List<String> suggestedTags;
  final TextEditingController tagQueryController;
  final ValueChanged<String?> onSelectAuthor;
  final VoidCallback onToggleFavoritesOnly;
  final ValueChanged<String> onTagQueryChanged;
  final VoidCallback onClearFilters;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: double.infinity,
      padding: EdgeInsets.fromLTRB(context.pageMargin, Space.x12, context.pageMargin, 0),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          ChipRow(
            children: [
              ActionChip(
                avatar: const Icon(
                  Icons.person_search_rounded,
                  size: IconSize.x20,
                ),
                label: Text(
                  filter.authorUsername == null
                      ? 'All authors'
                      : '@${filter.authorUsername}',
                ),
                backgroundColor: filter.authorUsername == null
                    ? null
                    : context.colors.selected,
                onPressed: () => _showAuthorPicker(context),
              ),
              FilterChip(
                selected: filter.onlyFavorites,
                onSelected: (_) => onToggleFavoritesOnly(),
                label: const Text('Favorites only'),
                showCheckmark: false,
                avatar: Icon(
                  filter.onlyFavorites ? Icons.favorite : Icons.favorite_border,
                  size: IconSize.x20,
                ),
              ),
              if (filter.hasActiveFilters)
                ActionChip(
                  onPressed: onClearFilters,
                  avatar: const Icon(Icons.clear_rounded, size: IconSize.x20),
                  label: const Text('Clear'),
                ),
              for (final tag in suggestedTags.take(12))
                FilterChip(
                  selected: filter.tagQuery == tag,
                  showCheckmark: false,
                  onSelected: (selected) =>
                      onTagQueryChanged(selected ? tag : ''),
                  label: Text('#$tag'),
                ),
            ],
          ),
          const SizedBox(height: Space.x12),
          LabeledField(label: 'Search tag', child: TextFormField(
            controller: tagQueryController,
            decoration: const InputDecoration(
              label: FieldLabel('Search tag'),
              hintText: 'art, ref, memo...',
              prefixIcon: Icon(Icons.tag_rounded),
            ),
            onChanged: onTagQueryChanged,
          )),
        ],
      ),
    );
  }

  Future<void> _showAuthorPicker(BuildContext context) async {
    final grouped = groupAuthors(authors);
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (context) {
        final theme = Theme.of(context);
        return SafeArea(
          child: SizedBox(
            height: MediaQuery.sizeOf(context).height * 0.72,
            child: Column(
              children: [
                ListTile(
                  leading: const Icon(Icons.people_alt_rounded),
                  title: const Text('Authors'),
                  subtitle: const Text('Sorted alphabetically'),
                  trailing: TextButton(
                    onPressed: () {
                      Navigator.of(context).pop();
                      onSelectAuthor(null);
                    },
                    child: const Text('All'),
                  ),
                ),
                const Divider(height: 1),
                Expanded(
                  child: ListView.builder(
                    itemCount: grouped.entries.length,
                    itemBuilder: (context, index) {
                      final section = grouped.entries.elementAt(index);
                      return Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Container(
                            width: double.infinity,
                            padding: EdgeInsets.fromLTRB(context.pageMargin, Space.x12, context.pageMargin, Space.x12),
                            color: theme.colorScheme.secondaryContainer,
                            child: Text(
                              section.key,
                              style: theme.textTheme.titleSmall?.copyWith(
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                          ),
                          ...section.value.map((author) {
                            return ListTile(
                              leading: const Icon(Icons.person_outline_rounded),
                              title: Text(
                                '@$author',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                              ),
                              selected: filter.authorUsername == author,
                              onTap: () {
                                Navigator.of(context).pop();
                                onSelectAuthor(author);
                              },
                            );
                          }),
                        ],
                      );
                    },
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}

Map<String, List<String>> groupAuthors(List<String> authors) {
  final sorted = [...authors]
    ..sort((a, b) => a.toLowerCase().compareTo(b.toLowerCase()));
  final grouped = <String, List<String>>{};

  for (final author in sorted) {
    final key = getAuthorSectionKey(author);
    grouped.putIfAbsent(key, () => <String>[]).add(author);
  }

  return grouped;
}

String getAuthorSectionKey(String name) {
  final trimmed = name.trim();
  if (trimmed.isEmpty) {
    return '#';
  }
  final first = trimmed[0].toUpperCase();
  final isAsciiLetter = RegExp(r'^[A-Z]$').hasMatch(first);
  return isAsciiLetter ? first : '#';
}
