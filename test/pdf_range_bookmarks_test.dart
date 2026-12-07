import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pdf_viewer/scene/widgets/pdf_range_bookmarks.dart';
import 'package:pdf_viewer/services/pdf_range_bookmark_store.dart';
import 'package:pdfx/pdfx.dart';
import 'package:pdfx/src/renderer/interfaces/platform.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/fake_pdf.dart';

class _BookmarkPdfPlatform extends FakePdfPlatform {
  @override
  Future<PdfDocument> openData(
    FutureOr<Uint8List> data, {
    String? password,
  }) async {
    final document = FakePdfDocument();
    documents.add(document);
    return document;
  }
}

class _BookmarkFiles implements LocalBookmarkFiles {
  final _copies = <String, Uint8List>{};

  @override
  Future<Uint8List?> read(String key) async => _copies[key];

  @override
  Future<Uint8List> copy(
    String key,
    Uint8List source,
    int first,
    int last,
  ) async => _copies[key] = Uint8List.fromList([first, last]);

  @override
  Future<void> remove(String key) async {
    _copies.remove(key);
  }
}

void main() {
  testWidgets('the saved copy links to the source only from bookmark details', (
    tester,
  ) async {
    final original = PdfxPlatform.instance;
    final platform = _BookmarkPdfPlatform();
    PdfxPlatform.instance = platform;
    addTearDown(() => PdfxPlatform.instance = original);
    var sourceOpens = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: SavedBookmarkReader(
          bookmark: const PdfRangeBookmark(
            key: 'copy',
            mediaId: 'source',
            folder: 'fixture',
            sourceTitle: '元のPDF',
            title: '保存した場面',
            firstPage: 6,
            lastPage: 15,
            hasCopy: true,
          ),
          bytes: Uint8List(0),
          openSource: (_) async {
            sourceOpens++;
          },
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('1 / 10 ページ'), findsOneWidget);
    expect(find.text('元の作品を開く'), findsNothing);
    await tester.tap(find.byTooltip('ブックマーク詳細'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('元の作品を開く'));
    await tester.pumpAndSettle();
    expect(sourceOpens, 1);
    await tester.pumpWidget(const SizedBox());
    await tester.pumpAndSettle();
    expect(platform.documents.single.closeCount, 1);
  });

  testWidgets('saves a titled PDF page range and opens it from the list', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({});
    final store = LocalPdfRangeBookmarkStore(_BookmarkFiles());
    final previewPages = <int>[];
    PdfRangeBookmark? opened;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => Column(
              children: [
                TextButton(
                  onPressed: () => showPdfRangeBookmarkDialog(
                    context,
                    store: store,
                    mediaId: 'fixture',
                    folder: 'library',
                    sourceTitle: '元のPDF',
                    currentPage: 6,
                    totalPages: 20,
                    loadPage: (page) async {
                      previewPages.add(page);
                      return Uint8List(0);
                    },
                    readSource: () async => Uint8List(0),
                  ),
                  child: const Text('追加'),
                ),
                TextButton(
                  onPressed: () => Navigator.of(context).push<void>(
                    MaterialPageRoute(
                      builder: (_) => PdfRangeBookmarksPage(
                        store: store,
                        loadThumbnail: (_) async => Uint8List(0),
                        onOpenBookmark: (_, bookmark) async {
                          opened = bookmark;
                          return true;
                        },
                      ),
                    ),
                  ),
                  child: const Text('一覧'),
                ),
              ],
            ),
          ),
        ),
      ),
    );

    await tester.tap(find.text('追加'));
    await tester.pumpAndSettle();
    expect(previewPages, [6]);
    await tester.tap(find.text('開始ページにする'));
    await tester.pumpAndSettle();
    expect(find.text('開始ページ 6'), findsOneWidget);
    final previous = find.byWidgetPredicate(
      (widget) => widget is IconButton && widget.tooltip == '前のページ',
    );
    expect(tester.widget<IconButton>(previous).onPressed, isNull);
    await tester.tap(find.byTooltip('次のページ'));
    await tester.pumpAndSettle();
    expect(previewPages, [6, 7]);
    await tester.tap(find.text('終了ページにする'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle();
    expect(find.text('題名を入力してください'), findsOneWidget);

    await tester.enterText(find.byType(TextFormField), '見返す場面');
    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle();

    await tester.tap(find.text('一覧'));
    await tester.pumpAndSettle();
    expect(find.text('元のPDF · 6〜7ページ'), findsOneWidget);
    await tester.tap(find.text('見返す場面'));
    await tester.pumpAndSettle();
    expect(opened?.mediaId, 'fixture');
    expect(opened?.firstPage, 6);
    expect(opened?.lastPage, 7);
    expect(opened?.hasCopy, true);
    expect(await store.readPdf(opened!), [6, 7]);
  });
}
