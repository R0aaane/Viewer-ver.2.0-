import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pdf_viewer/widgets/hitomi_search_controls.dart';

void main() {
  testWidgets('completing a tag keeps surrounding search terms', (
    tester,
  ) async {
    final controller = TextEditingController();
    final focusNode = FocusNode();
    addTearDown(controller.dispose);
    addTearDown(focusNode.dispose);
    var searches = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: HitomiSearchField<String>(
            controller: controller,
            focusNode: focusNode,
            suggestions: (token) => switch (token) {
              'art' => ['artist:example'],
              'type:man' => ['type:manga'],
              _ => [],
            },
            queryFor: (value) => value,
            labelFor: (value) => value,
            onSearch: () => searches++,
          ),
        ),
      ),
    );
    await tester.showKeyboard(find.byType(TextField));
    const original = 'language:japanese artist:old -tag:exclude';
    tester.testTextInput.updateEditingValue(
      const TextEditingValue(
        text: original,
        selection: TextSelection.collapsed(
          offset: 'language:japanese art'.length,
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('artist:example'));
    await tester.pumpAndSettle();
    expect(controller.text, 'language:japanese artist:example -tag:exclude');
    expect(
      controller.selection.baseOffset,
      'language:japanese artist:example '.length,
    );

    await tester.enterText(
      find.byType(TextField),
      '${controller.text} type:man',
    );
    await tester.pumpAndSettle();
    await tester.testTextInput.receiveAction(TextInputAction.search);
    await tester.pumpAndSettle();
    expect(
      controller.text,
      'language:japanese artist:example -tag:exclude type:manga ',
    );
    expect(searches, 0);
    await tester.testTextInput.receiveAction(TextInputAction.search);
    expect(searches, 1);
  });

  testWidgets('pager can jump beyond page five to the last page', (
    tester,
  ) async {
    int? target;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: HitomiSearchPager(
            page: 4,
            pageSize: 10,
            itemCount: 10,
            total: 72,
            onPageChanged: (page) => target = page,
          ),
        ),
      ),
    );
    expect(find.text('72件中 41〜50件を表示'), findsOneWidget);
    await tester.tap(find.byTooltip('次のページ'));
    expect(target, 5);
    await tester.tap(find.byTooltip('最後のページ'));
    expect(target, 7);
  });
}
