import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pdf_viewer/scene/widgets/pdf_range_bookmarks.dart';
import 'package:pdf_viewer/services/pdf_range_bookmark_store.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  testWidgets('saves a titled PDF page range and opens it from the list', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({});
    const store = LocalPdfRangeBookmarkStore();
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
    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle();
    expect(find.text('題名を入力してください'), findsOneWidget);

    final fields = find.byType(TextFormField);
    await tester.enterText(fields.at(0), '見返す場面');
    await tester.enterText(fields.at(2), '5');
    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle();
    expect(find.text('開始ページ以降を指定してください'), findsOneWidget);
    await tester.enterText(fields.at(2), '18');
    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle();

    await tester.tap(find.text('一覧'));
    await tester.pumpAndSettle();
    expect(find.text('元のPDF · 6〜18ページ'), findsOneWidget);
    await tester.tap(find.text('見返す場面'));
    await tester.pumpAndSettle();
    expect(opened?.mediaId, 'fixture');
    expect(opened?.firstPage, 6);
    expect(opened?.lastPage, 18);
  });
}
