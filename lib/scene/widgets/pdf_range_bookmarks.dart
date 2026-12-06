import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../services/pdf_range_bookmark_store.dart';

const pdfRangeBookmarksLabel = '範囲ブックマーク';
const addPdfRangeBookmarkLabel = '範囲をブックマーク';

Future<void> showPdfRangeBookmarkDialog(
  BuildContext context, {
  required PdfRangeBookmarkStore store,
  required String mediaId,
  required String folder,
  required String sourceTitle,
  required int currentPage,
  required int totalPages,
}) async {
  final form = GlobalKey<FormState>();
  final current = currentPage.clamp(1, totalPages);
  var title = '';
  var first = '$current';
  var last = '$current';
  var saving = false;
  var saveFailed = false;

  final saved = await showDialog<bool>(
    context: context,
    builder: (context) => StatefulBuilder(
      builder: (context, setState) {
        String? validatePage(String? value) {
          final page = int.tryParse(value ?? '');
          return page == null || page < 1 || page > totalPages
              ? '1〜$totalPagesのページ番号を入力してください'
              : null;
        }

        return AlertDialog(
          title: const Text(addPdfRangeBookmarkLabel),
          scrollable: true,
          content: Form(
            key: form,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                TextFormField(
                  autofocus: true,
                  enabled: !saving,
                  decoration: const InputDecoration(labelText: '題名'),
                  onChanged: (value) => title = value,
                  validator: (value) =>
                      (value ?? '').trim().isEmpty ? '題名を入力してください' : null,
                ),
                for (final isFirst in [true, false])
                  TextFormField(
                    enabled: !saving,
                    initialValue: '$current',
                    decoration: InputDecoration(
                      labelText: isFirst ? '開始ページ' : '終了ページ',
                    ),
                    keyboardType: TextInputType.number,
                    inputFormatters: [FilteringTextInputFormatter.digitsOnly],
                    onChanged: (value) {
                      if (isFirst) {
                        first = value;
                      } else {
                        last = value;
                      }
                    },
                    validator: (value) {
                      final error = validatePage(value);
                      if (error != null || isFirst) return error;
                      final start = int.tryParse(first);
                      return start != null && int.parse(value!) < start
                          ? '開始ページ以降を指定してください'
                          : null;
                    },
                  ),
                if (saveFailed) const Text('保存に失敗しました'),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: saving ? null : () => Navigator.of(context).pop(),
              child: const Text('キャンセル'),
            ),
            FilledButton(
              onPressed: saving
                  ? null
                  : () async {
                      if (!form.currentState!.validate()) return;
                      setState(() => saving = true);
                      try {
                        await store.save(
                          mediaId: mediaId,
                          folder: folder,
                          sourceTitle: sourceTitle,
                          title: title,
                          firstPage: int.parse(first),
                          lastPage: int.parse(last),
                        );
                        if (context.mounted) Navigator.of(context).pop(true);
                      } catch (_) {
                        if (!context.mounted) return;
                        setState(() {
                          saving = false;
                          saveFailed = true;
                        });
                      }
                    },
              child: const Text('保存'),
            ),
          ],
        );
      },
    ),
  );
  if (saved == true && context.mounted) {
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(const SnackBar(content: Text('範囲ブックマークを保存しました')));
  }
}

class PdfRangeBookmarksPage extends StatefulWidget {
  const PdfRangeBookmarksPage({
    super.key,
    required this.store,
    required this.onOpenBookmark,
    required this.loadThumbnail,
  });

  final PdfRangeBookmarkStore store;
  final Future<bool> Function(BuildContext, PdfRangeBookmark) onOpenBookmark;
  final Future<Uint8List> Function(PdfRangeBookmark) loadThumbnail;

  @override
  State<PdfRangeBookmarksPage> createState() => _PdfRangeBookmarksPageState();
}

class _PdfRangeBookmarksPageState extends State<PdfRangeBookmarksPage> {
  late Future<List<PdfRangeBookmark>> _bookmarks = widget.store.list();
  bool _busy = false;

  Future<void> _open(PdfRangeBookmark bookmark) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      if (!await widget.onOpenBookmark(context, bookmark) && mounted) {
        _showMessage('元のPDFが見つかりません');
      }
    } catch (_) {
      if (mounted) _showMessage('PDFを開けませんでした');
    } finally {
      if (mounted) {
        setState(() {
          _busy = false;
          _bookmarks = widget.store.list();
        });
      }
    }
  }

  void _showMessage(String message) {
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(SnackBar(content: Text(message)));
  }

  Future<void> _remove(PdfRangeBookmark bookmark) async {
    if (_busy) return;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('範囲ブックマークを削除'),
        content: Text(bookmark.title),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('キャンセル'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(context).pop(true),
            child: const Text('削除'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    try {
      await widget.store.remove(bookmark);
      if (mounted) setState(() => _bookmarks = widget.store.list());
    } catch (_) {
      if (mounted) _showMessage('範囲ブックマークを削除できませんでした');
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text(pdfRangeBookmarksLabel)),
      body: FutureBuilder(
        future: _bookmarks,
        builder: (context, snapshot) {
          if (snapshot.hasError) {
            return const Center(child: Text('一覧を読み込めませんでした'));
          }
          final bookmarks = snapshot.data;
          if (bookmarks == null) {
            return const Center(child: CircularProgressIndicator());
          }
          if (bookmarks.isEmpty) {
            return const Center(child: Text('範囲ブックマークはまだありません'));
          }
          return ListView.builder(
            padding: const EdgeInsets.all(12),
            itemCount: bookmarks.length,
            itemBuilder: (context, index) {
              final bookmark = bookmarks[index];
              return Card(
                child: ListTile(
                  leading: _PdfRangeBookmarkThumbnail(
                    key: ValueKey(bookmark.key),
                    load: () => widget.loadThumbnail(bookmark),
                  ),
                  title: Text(bookmark.title),
                  subtitle: Text(
                    '${bookmark.sourceTitle} · ${bookmark.pageLabel}',
                  ),
                  onTap: _busy ? null : () => _open(bookmark),
                  trailing: IconButton(
                    tooltip: '範囲ブックマークを削除',
                    onPressed: _busy ? null : () => _remove(bookmark),
                    icon: const Icon(Icons.delete_outline),
                  ),
                ),
              );
            },
          );
        },
      ),
    );
  }
}

class _PdfRangeBookmarkThumbnail extends StatefulWidget {
  const _PdfRangeBookmarkThumbnail({super.key, required this.load});

  final Future<Uint8List> Function() load;

  @override
  State<_PdfRangeBookmarkThumbnail> createState() =>
      _PdfRangeBookmarkThumbnailState();
}

class _PdfRangeBookmarkThumbnailState
    extends State<_PdfRangeBookmarkThumbnail> {
  late final _bytes = widget.load();

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: 44,
      height: 54,
      child: FutureBuilder(
        future: _bytes,
        builder: (context, snapshot) {
          final bytes = snapshot.data;
          return bytes != null && bytes.isNotEmpty
              ? Image.memory(
                  bytes,
                  fit: BoxFit.contain,
                  errorBuilder: (_, _, _) =>
                      const Icon(Icons.picture_as_pdf_outlined),
                )
              : const Icon(Icons.picture_as_pdf_outlined);
        },
      ),
    );
  }
}
