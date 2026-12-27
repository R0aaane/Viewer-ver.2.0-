import 'dart:typed_data';

import 'package:flutter/material.dart';

import '../app/design_tokens.dart';
import '../repository/generated_media_repository.dart';

class GenerationComparisonPage extends StatefulWidget {
  final GeneratedMediaRepository repo;
  final Map<String, String> images;
  final VoidCallback? viewImages;

  const GenerationComparisonPage({
    super.key,
    required this.repo,
    required this.images,
    this.viewImages,
  });

  @override
  State<GenerationComparisonPage> createState() => _GenerationComparisonPageState();
}

class _GenerationComparisonPageState extends State<GenerationComparisonPage> {
  late final selected = widget.images.keys.take(2).toList();
  late final imageIds = widget.images.keys.toList();

  void toggle(String id) {
    setState(() {
      if (selected.remove(id)) return;
      if (selected.length == 2) selected.removeAt(0);
      selected.add(id);
    });
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('生成結果を比較'),
        actions: [
          if (widget.viewImages != null)
            IconButton(
              tooltip: 'ホストの生成画像',
              icon: const Icon(Icons.photo_library_outlined),
              onPressed: widget.viewImages,
            ),
        ],
      ),
      body: SafeArea(
        child: Column(
          children: [
            Expanded(
              child: selected.isEmpty
                  ? const Center(child: Text('下の候補から画像を選んでください'))
                  : Row(
                      children: [
                        for (final id in selected)
                          Expanded(
                            key: ValueKey(id),
                            child: Column(
                              children: [
                                Padding(
                                  padding: const EdgeInsets.all(Space.x8),
                                  child: Text(
                                    widget.images[id]!,
                                    textAlign: TextAlign.center,
                                  ),
                                ),
                                Expanded(
                                  child: InteractiveViewer(
                                    maxScale: 8,
                                    child: SizedBox.expand(
                                      child: Image.network(
                                        widget.repo.originalUrl(id),
                                        headers: widget.repo.headers,
                                        fit: BoxFit.contain,
                                        errorBuilder: (_, _, _) => const Center(
                                          child: Padding(
                                            padding: EdgeInsets.all(Space.x8),
                                            child: Text(
                                              '画像を表示できません',
                                              textAlign: TextAlign.center,
                                            ),
                                          ),
                                        ),
                                      ),
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ),
                      ],
                    ),
            ),
            const Padding(
              padding: EdgeInsets.all(Space.x8),
              child: Text('候補を選択（最大2枚）'),
            ),
            SizedBox(
              height: 88,
              child: ListView.builder(
                scrollDirection: Axis.horizontal,
                padding: const EdgeInsets.symmetric(horizontal: Space.x8),
                itemCount: imageIds.length,
                itemBuilder: (context, index) {
                  final id = imageIds[index];
                  return Padding(
                    padding: const EdgeInsets.all(Space.x4),
                    child: FilterChip(
                      padding: const EdgeInsets.all(Space.x4),
                      labelPadding: const EdgeInsets.symmetric(horizontal: Space.x4),
                      shape: const RoundedRectangleBorder(
                        borderRadius: BorderRadius.all(Radius.circular(Corner.x12)),
                      ),
                      showCheckmark: false,
                      avatar: Icon(
                        selected.contains(id)
                            ? Icons.check_circle
                            : Icons.circle_outlined,
                        size: IconSize.x20,
                      ),
                      avatarBoxConstraints: const BoxConstraints(minWidth: 24),
                      tooltip: widget.images[id],
                      label: SizedBox(
                        width: 64,
                        height: 64,
                        child: GenerationThumbnail(repo: widget.repo, id: id),
                      ),
                      selected: selected.contains(id),
                      onSelected: (_) => toggle(id),
                    ),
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

class GenerationThumbnail extends StatelessWidget {
  final GeneratedMediaRepository repo;
  final String id;

  const GenerationThumbnail({super.key, required this.repo, required this.id});

  @override
  Widget build(BuildContext context) => FutureBuilder<Uint8List>(
    future: repo.thumbnail(id),
    builder: (context, snapshot) => snapshot.hasData
        ? ClipRRect(
            borderRadius: BorderRadius.circular(Corner.x8),
            child: Image.memory(
              snapshot.data!,
              fit: BoxFit.cover,
              errorBuilder: (_, _, _) => const Icon(Icons.broken_image_outlined),
            ),
          )
        : Icon(
            snapshot.hasError
                ? Icons.image_not_supported_outlined
                : Icons.image_outlined,
          ),
  );
}
