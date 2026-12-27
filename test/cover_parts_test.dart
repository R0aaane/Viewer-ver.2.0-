import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pdf_viewer/app/app_theme.dart';
import 'package:pdf_viewer/widgets/cover_parts.dart';
import 'package:pdf_viewer/widgets/reader_controls.dart';

Future<void> _show(WidgetTester tester, Widget child, {double width = 390}) {
  tester.view.physicalSize = Size(width, 800);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  return tester.pumpWidget(
    MaterialApp(
      theme: buildAppTheme(),
      home: Scaffold(bottomNavigationBar: child),
    ),
  );
}

ReaderControls _controls({
  bool rightToLeft = false,
  ValueChanged<int>? onPage,
  VoidCallback? onNext,
}) => ReaderControls(
  page: 3,
  firstPage: 1,
  lastPage: 11,
  onPage: onPage ?? (_) {},
  labelOf: (page) => '$pageページ',
  onPrevious: () {},
  onNext: onNext ?? () {},
  actions: const [],
  pageSelector: const Text('3 / 11'),
  rightToLeft: rightToLeft,
);

void main() {
  for (final width in [390.0, 1200.0]) {
    testWidgets('reader controls follow the reading direction at $width', (
      tester,
    ) async {
      double x(String tooltip) => tester.getCenter(find.byTooltip(tooltip)).dx;

      await _show(tester, _controls(), width: width);
      expect(x('次のページ'), greaterThan(x('前のページ')));
      // The bar must not cover the page it controls.
      expect(tester.getSize(find.byType(ReaderControls)).height, lessThan(160));

      await _show(tester, _controls(rightToLeft: true), width: width);
      expect(x('次のページ'), lessThan(x('前のページ')));
    });
  }

  testWidgets('the slider loads a page only when it is let go', (tester) async {
    final pages = <int>[];
    await _show(tester, _controls(onPage: pages.add));
    final gesture = await tester.startGesture(
      tester.getCenter(find.byType(Slider)),
    );
    await gesture.moveBy(const Offset(40, 0));
    await gesture.moveBy(const Offset(20, 0));
    await tester.pump();
    expect(pages, isEmpty);
    await gesture.up();
    await tester.pump();
    expect(pages, hasLength(1));
  });

  testWidgets('a choice chip lists the choices and reports the one pressed', (
    tester,
  ) async {
    String? picked;
    await _show(
      tester,
      Center(
        heightFactor: 1,
        child: ChoiceMenuChip<String>(
          value: 'new',
          labels: const {'new': '新しい順', 'old': '古い順'},
          tooltip: '並び順',
          onSelected: (value) => picked = value,
        ),
      ),
    );
    expect(find.text('古い順'), findsNothing);
    await tester.tap(find.byType(ActionChip));
    await tester.pumpAndSettle();
    await tester.tap(find.text('古い順'));
    await tester.pumpAndSettle();
    expect(picked, 'old');
  });

  test('the site of a URL is named', () {
    expect(importSiteName('https://hitomi.la/cg/1.html'), 'Hitomi');
    expect(importSiteName('https://kemono.cr/x'), 'Kemono');
    expect(importSiteName('https://example.com/a'), 'example.com');
    expect(importSiteName('abc'), 'URL');
  });
}
