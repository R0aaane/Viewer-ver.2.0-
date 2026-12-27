// ignore_for_file: deprecated_member_use

import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';

import '../../app/design_tokens.dart';
import '../../widgets/cover_parts.dart';
import '../domain/models/feed_mode.dart';
import '../domain/models/media_post.dart';
import '../domain/models/post_image.dart';

class PostMediaCard extends StatelessWidget {
  const PostMediaCard({
    super.key,
    required this.post,
    required this.image,
    required this.onPreview,
    required this.onSave,
    required this.onOpenPost,
    required this.isSaved,
    this.isSelected = false,
  });

  final MediaPost post;
  final PostImage image;
  final VoidCallback onPreview;
  final VoidCallback onSave;
  final VoidCallback onOpenPost;
  final bool isSaved;
  final bool isSelected;

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    return AnimatedContainer(
      duration: Motion.press,
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(Corner.x12),
        border: Border.all(
          color: isSelected ? colorScheme.secondary : Colors.transparent,
          width: isSelected ? 2 : 0,
        ),
      ),
      child: Material(
        color: Colors.transparent,
        child: Stack(
          children: [
            Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(
                  child: ClipRRect(
                  borderRadius: BorderRadius.circular(Corner.x12),
                  child: Stack(
                    fit: StackFit.expand,
                    children: [
                      CachedNetworkImage(
                        imageUrl: image.imageUrl,
                        fit: BoxFit.cover,
                        width: double.infinity,
                        placeholder: (context, url) => const Center(
                          child: CircularProgressIndicator(),
                        ),
                        errorWidget: (context, url, error) => ColoredBox(
                          color: context.colors.surface,
                          child: Center(child: Icon(Icons.broken_image_outlined)),
                        ),
                      ),
                      Material(
                        color: Colors.transparent,
                        child: InkWell(
                          onTap: onPreview,
                        ),
                      ),
                    ],
                  ),
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: Space.x8),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        post.authorName,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: Theme.of(context).textTheme.titleSmall,
                      ),
                      const SizedBox(height: Space.x4),
                      Text(
                        '@${post.authorUsername}',
                        style: Theme.of(context).textTheme.bodySmall,
                      ),
                      const SizedBox(height: Space.x8),
                      Wrap(
                        spacing: Space.x8,
                        runSpacing: Space.x8,
                        children: [
                          _MetaChip(label: post.sourceType.shortLabel),
                          if ((post.reposterUsername ?? '').isNotEmpty)
                            _MetaChip(
                              label: 'Reposted by @${post.reposterUsername}',
                            ),
                        ],
                      ),
                    ],
                  ),
                ),
                Padding(
                  padding: EdgeInsets.zero,
                  child: Row(
                    children: [
                      Expanded(
                        child: OutlinedButton.icon(
                          onPressed: onSave,
                          icon: Icon(isSaved ? Icons.check : Icons.download_rounded),
                          label: Text(isSaved ? 'Saved' : 'Save'),
                        ),
                      ),
                      const SizedBox(width: Space.x8),
                      IconButton(
                        onPressed: onOpenPost,
                        icon: const Icon(Icons.open_in_new_rounded),
                        tooltip: 'Open original post',
                      ),
                    ],
                  ),
                ),
              ],
            ),
            if (isSelected)
              Positioned.fill(
                child: IgnorePointer(
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      color: colorScheme.secondary.withOpacity(0.18),
                    ),
                  ),
                ),
              ),
            if (isSelected)
              const Positioned(
                top: Space.x8,
                right: Space.x8,
                child: IgnorePointer(child: CoverCheck(selected: true)),
              ),
          ],
        ),
      ),
    );
  }
}

class _MetaChip extends StatelessWidget {
  const _MetaChip({required this.label});

  final String label;

  @override
  Widget build(BuildContext context) {
    return DecoratedBox(
      decoration: BoxDecoration(
        color: Theme.of(context).colorScheme.surfaceContainerHighest,
        borderRadius: BorderRadius.circular(Corner.full),
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: Space.x8, vertical: Space.x4),
        child: Text(
          label,
          style: Theme.of(context).textTheme.labelSmall,
        ),
      ),
    );
  }
}
