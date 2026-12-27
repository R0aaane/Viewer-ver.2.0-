import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:pdfx/pdfx.dart';

import '../../app/design_tokens.dart';
import '../../services/pdf_document_cache.dart';
import '../../services/pdf_range_bookmark_store.dart';
import '../../widgets/cover_parts.dart';
import '../../widgets/design_parts.dart';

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
  required Future<Uint8List> Function(int) loadPage,
  Future<Uint8List> Function()? readSource,
}) async {
  final form = GlobalKey<FormState>();
  var page = currentPage.clamp(1, totalPages);
  var preview = loadPage(page);
  var title = '';
  int? first;
  int? last;
  var saving = false;
  var saveFailed = false;

  final saved = await showDialog<bool>(
    context: context,
    builder: (context) => StatefulBuilder(
      builder: (context, setState) {
        final minimum = first ?? 1;
        final choosingStart = first == null;
        final choosingPages = last == null;
        final step = choosingStart ? '開始ページを選択' : '終了ページを選択';
        void showPage(int value) {
          if (value == page) return;
          setState(() {
            page = value;
            preview = loadPage(page);
          });
        }

        return AlertDialog(
          title: Text(choosingPages ? step : '題名を付けて保存'),
          scrollable: true,
          content: Form(
            key: form,
            child: SizedBox(
              width: 440,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (choosingPages) ...[
                    if (first != null) Text('開始ページ ${first!}'),
                    SizedBox(
                      height: MediaQuery.sizeOf(context).height * .36,
                      child: _BookmarkImage(bytes: preview),
                    ),
                    Row(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        IconButton(
                          tooltip: '前のページ',
                          onPressed: page > minimum
                              ? () => showPage(page - 1)
                              : null,
                          icon: const Icon(Icons.chevron_left),
                        ),
                        Text('$page / $totalPages ページ'),
                        IconButton(
                          tooltip: '次のページ',
                          onPressed: page < totalPages
                              ? () => showPage(page + 1)
                              : null,
                          icon: const Icon(Icons.chevron_right),
                        ),
                      ],
                    ),
                    if (minimum < totalPages)
                      _BookmarkPageSlider(
                        key: ValueKey((page, minimum)),
                        page: page,
                        minimum: minimum,
                        maximum: totalPages,
                        onSelected: showPage,
                      ),
                  ] else ...[
                    Text('$first〜$lastページをコピーします'),
                    LabeledField(label: '題名', child: TextFormField(
                      autofocus: true,
                      enabled: !saving,
                      decoration: const InputDecoration(label: FieldLabel('題名')),
                      initialValue: title,
                      onChanged: (value) => title = value,
                      validator: (value) =>
                          (value ?? '').trim().isEmpty ? '題名を入力してください' : null,
                    )),
                  ],
                  if (saveFailed) const Text('保存に失敗しました'),
                ],
              ),
            ),
          ),
          actions: [
            TextButton(
              onPressed: saving ? null : () => Navigator.of(context).pop(),
              child: const Text('キャンセル'),
            ),
            if (!choosingStart)
              TextButton(
                onPressed: saving
                    ? null
                    : () => setState(() {
                        if (choosingPages) {
                          first = null;
                        } else {
                          last = null;
                        }
                        saveFailed = false;
                      }),
                child: const Text('戻る'),
              ),
            FilledButton(
              onPressed: saving
                  ? null
                  : () async {
                      if (choosingPages) {
                        setState(() {
                          if (choosingStart) {
                            first = page;
                          } else {
                            last = page;
                          }
                        });
                        return;
                      }
                      if (!form.currentState!.validate()) return;
                      setState(() => saving = true);
                      try {
                        await store.save(
                          mediaId: mediaId,
                          folder: folder,
                          sourceTitle: sourceTitle,
                          title: title,
                          firstPage: first!,
                          lastPage: last!,
                          readSource: readSource,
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
              child: Text(
                choosingPages
                    ? (choosingStart ? '開始ページにする' : '終了ページにする')
                    : '保存',
              ),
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

class _BookmarkPageSlider extends StatefulWidget {
  const _BookmarkPageSlider({
    super.key,
    required this.page,
    required this.minimum,
    required this.maximum,
    required this.onSelected,
  });

  final int page;
  final int minimum;
  final int maximum;
  final ValueChanged<int> onSelected;

  @override
  State<_BookmarkPageSlider> createState() => _BookmarkPageSliderState();
}

class _BookmarkPageSliderState extends State<_BookmarkPageSlider> {
  late double _value = widget.page.toDouble();

  @override
  Widget build(BuildContext context) => Slider(
    min: widget.minimum.toDouble(),
    max: widget.maximum.toDouble(),
    divisions: widget.maximum - widget.minimum,
    value: _value,
    label: '${_value.round()}ページ',
    onChanged: (value) => setState(() => _value = value),
    onChangeEnd: (value) => widget.onSelected(value.round()),
  );
}

Future<Uint8List> renderBookmarkCover(Uint8List bytes) async {
  final document = await PdfDocument.openData(bytes);
  try {
    return await _renderBookmarkPage(document, 1, 320);
  } finally {
    await document.close();
  }
}

Future<Uint8List> _renderBookmarkPage(
  PdfDocument document,
  int number,
  double width,
) async {
  final page = await document.getPage(number);
  try {
    final scale = (width / page.width).clamp(0.0, width * 3 / page.height);
    final image = await page.render(
      width: (page.width * scale).clamp(1.0, width),
      height: (page.height * scale).clamp(1.0, width * 3),
      format: PdfPageImageFormat.png,
      backgroundColor: '#ffffff',
    );
    if (image == null) throw StateError('Bookmark page render failed');
    return image.bytes;
  } finally {
    await page.close();
  }
}

Future<void> showBookmarkDetails(
  BuildContext context,
  PdfRangeBookmark bookmark, {
  required Future<void> Function()? openSource,
}) async {
  final open = await showDialog<bool>(
    context: context,
    builder: (context) => AlertDialog(
      title: Text(bookmark.title),
      content: Text('${bookmark.sourceTitle}\n${bookmark.pageLabel}'),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(false),
          child: const Text('閉じる'),
        ),
        if (openSource != null)
          FilledButton(
            onPressed: () => Navigator.of(context).pop(true),
            child: const Text('元の作品を開く'),
          ),
      ],
    ),
  );
  if (open != true || !context.mounted) return;
  try {
    await openSource?.call();
  } catch (_) {
    if (context.mounted) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(errorSnackBar('元の作品を開けませんでした'));
    }
  }
}

class SavedBookmarkReader extends StatefulWidget {
  const SavedBookmarkReader({
    super.key,
    required this.bookmark,
    required this.bytes,
    required this.openSource,
  });

  final PdfRangeBookmark bookmark;
  final Uint8List bytes;
  final Future<void> Function(BuildContext)? openSource;

  @override
  State<SavedBookmarkReader> createState() => _SavedBookmarkReaderState();
}

Future<void> openSavedBookmark(
  BuildContext context,
  PdfRangeBookmark bookmark, {
  required Future<Uint8List> Function() loadPdf,
  Future<void> Function(BuildContext)? openSource,
}) async {
  await Navigator.of(context).push<void>(
    MaterialPageRoute(
      builder: (_) => _LoadingSavedBookmark(
        bookmark: bookmark,
        loadPdf: loadPdf,
        openSource: openSource,
      ),
    ),
  );
}

class _LoadingSavedBookmark extends StatefulWidget {
  const _LoadingSavedBookmark({
    required this.bookmark,
    required this.loadPdf,
    required this.openSource,
  });

  final PdfRangeBookmark bookmark;
  final Future<Uint8List> Function() loadPdf;
  final Future<void> Function(BuildContext)? openSource;

  @override
  State<_LoadingSavedBookmark> createState() => _LoadingSavedBookmarkState();
}

class _LoadingSavedBookmarkState extends State<_LoadingSavedBookmark> {
  late final _bytes = widget.loadPdf();

  @override
  Widget build(BuildContext context) => FutureBuilder(
    future: _bytes,
    builder: (context, snapshot) {
      final bytes = snapshot.data;
      if (bytes != null) {
        return SavedBookmarkReader(
          bookmark: widget.bookmark,
          bytes: bytes,
          openSource: widget.openSource,
        );
      }
      final source = widget.openSource;
      return Scaffold(
        appBar: AppBar(
          title: Text(widget.bookmark.title),
          actions: [
            if (snapshot.hasError)
              IconButton(
                tooltip: 'ブックマーク詳細',
                onPressed: () => showBookmarkDetails(
                  context,
                  widget.bookmark,
                  openSource: source == null ? null : () => source(context),
                ),
                icon: const Icon(Icons.info_outline),
              ),
          ],
        ),
        body: Center(
          child: snapshot.hasError
              ? const Text('ブックマークのPDFを開けませんでした')
              : const CircularProgressIndicator(),
        ),
      );
    },
  );
}

class _SavedBookmarkReaderState extends State<SavedBookmarkReader> {
  final _documents = PdfDocumentCache(maxEntries: 1);
  int _page = 1;
  int _count = 0;
  late Future<Uint8List> _preview = _loadPage(1);

  Future<Uint8List> _loadPage(int page) => _documents.use(
    widget.bookmark.key,
    () => PdfDocument.openData(widget.bytes),
    (document) {
      if (mounted && _count == 0) {
        setState(() => _count = document.pagesCount);
      }
      return _renderBookmarkPage(document, page, 1600);
    },
  );

  void _turnPage(int change) {
    final next = _page + change;
    if (next < 1 || next > _count) return;
    setState(() {
      _page = next;
      _preview = _loadPage(next);
    });
  }

  @override
  void dispose() {
    unawaited(_documents.dispose());
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final source = widget.openSource;
    return Scaffold(
      appBar: AppBar(
        title: Text(widget.bookmark.title),
        actions: [
          IconButton(
            tooltip: 'ブックマーク詳細',
            icon: const Icon(Icons.info_outline),
            onPressed: () => showBookmarkDetails(
              context,
              widget.bookmark,
              openSource: source == null ? null : () => source(context),
            ),
          ),
        ],
      ),
      body: Column(
        children: [
          Expanded(
            child: CallbackShortcuts(
              bindings: {
                const SingleActivator(LogicalKeyboardKey.arrowLeft): () =>
                    _turnPage(-1),
                const SingleActivator(LogicalKeyboardKey.arrowRight): () =>
                    _turnPage(1),
              },
              child: Focus(
                autofocus: true,
                child: InteractiveViewer(
                  key: ValueKey(_page),
                  child: _BookmarkImage(bytes: _preview),
                ),
              ),
            ),
          ),
          SafeArea(
            top: false,
            child: Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                IconButton(
                  tooltip: '前のページ',
                  icon: const Icon(Icons.chevron_left),
                  onPressed: _page > 1 ? () => _turnPage(-1) : null,
                ),
                Text(_count > 0 ? '$_page / $_count ページ' : ''),
                IconButton(
                  tooltip: '次のページ',
                  icon: const Icon(Icons.chevron_right),
                  onPressed: _page < _count ? () => _turnPage(1) : null,
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class PdfRangeBookmarkShelf extends StatefulWidget {
  const PdfRangeBookmarkShelf({
    super.key,
    required this.scope,
    required this.load,
    required this.onOpenList,
    required this.itemBuilder,
    required this.height,
  });

  final Object scope;
  final Future<List<PdfRangeBookmark>> Function() load;
  final Future<void> Function() onOpenList;
  final Widget Function(BuildContext, PdfRangeBookmark) itemBuilder;
  final double height;

  @override
  State<PdfRangeBookmarkShelf> createState() => _PdfRangeBookmarkShelfState();
}

class _PdfRangeBookmarkShelfState extends State<PdfRangeBookmarkShelf> {
  late Future<List<PdfRangeBookmark>> _items = widget.load();

  @override
  void didUpdateWidget(covariant PdfRangeBookmarkShelf oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.scope != widget.scope) _items = widget.load();
  }

  @override
  Widget build(BuildContext context) => FutureBuilder(
    future: _items,
    builder: (context, snapshot) {
      final items = snapshot.connectionState == ConnectionState.done
          ? snapshot.data?.take(12).toList() ?? const <PdfRangeBookmark>[]
          : const <PdfRangeBookmark>[];
      return Column(
        children: [
          SectionTitle(
            pdfRangeBookmarksLabel,
            onShowAll: () async {
              await widget.onOpenList();
              if (mounted) setState(() => _items = widget.load());
            },
          ),
          if (items.isNotEmpty)
            SizedBox(
              height: widget.height,
              child: ListView.separated(
                scrollDirection: Axis.horizontal,
                clipBehavior: Clip.none,
                itemCount: items.length,
                itemBuilder: (context, index) =>
                    widget.itemBuilder(context, items[index]),
                separatorBuilder: (_, _) => const SizedBox(width: Space.x16),
              ),
            ),
        ],
      );
    },
  );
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
        _showMessage('元のPDFが見つかりません', error: true);
      }
    } catch (_) {
      if (mounted) _showMessage('PDFを開けませんでした', error: true);
    } finally {
      if (mounted) {
        setState(() {
          _busy = false;
          _bookmarks = widget.store.list();
        });
      }
    }
  }

  void _showMessage(String message, {bool error = false}) {
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(
      error ? errorSnackBar(message) : SnackBar(content: Text(message)),
    );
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
            style: dangerButtonStyle(context),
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
      if (mounted) _showMessage('範囲ブックマークを削除できませんでした', error: true);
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
            return SingleChildScrollView(
            padding: EdgeInsets.all(context.pageMargin),
            child: const SkeletonList(label: 'ブックマークを読み込み中'),
          );
          }
          if (bookmarks.isEmpty) {
            return const Center(child: Text('範囲ブックマークはまだありません'));
          }
          return ListView.builder(
            padding: const EdgeInsets.all(Space.x12),
            itemCount: bookmarks.length,
            itemBuilder: (context, index) {
              final bookmark = bookmarks[index];
              return Card(
                child: ListTile(
                  leading: SizedBox(
                    width: 48,
                    height: 64,
                    child: BookmarkCover(
                      key: ValueKey((bookmark.key, bookmark.hasCopy)),
                      load: () => widget.loadThumbnail(bookmark),
                    ),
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

class BookmarkCover extends StatefulWidget {
  const BookmarkCover({super.key, required this.load});

  final Future<Uint8List> Function() load;

  @override
  State<BookmarkCover> createState() => _BookmarkCoverState();
}

class _BookmarkCoverState extends State<BookmarkCover> {
  late final _bytes = widget.load();

  @override
  Widget build(BuildContext context) => _BookmarkImage(bytes: _bytes);
}

class _BookmarkImage extends StatelessWidget {
  const _BookmarkImage({required this.bytes});

  final Future<Uint8List> bytes;

  @override
  Widget build(BuildContext context) => FutureBuilder(
    future: bytes,
    builder: (context, snapshot) {
      final image = snapshot.connectionState == ConnectionState.done
          ? snapshot.data
          : null;
      if (image == null || image.isEmpty) {
        return Center(
          child: snapshot.connectionState == ConnectionState.waiting
              ? const Icon(Icons.image_outlined)
              : const Icon(Icons.picture_as_pdf_outlined),
        );
      }
      return Image.memory(
        image,
        fit: BoxFit.contain,
        errorBuilder: (_, _, _) => const Icon(Icons.picture_as_pdf_outlined),
      );
    },
  );
}
