import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pdf_viewer/widgets/design_parts.dart';
import 'package:pdf_viewer/scene/generation_chat_review.dart';

void main() {
  testWidgets('reviews conditioning and submits validated manual changes', (
    tester,
  ) async {
    Map<String, dynamic>? edits;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(
            child: GenerationChatReview(
              plan: const {
                'name': 'SDXL',
                'parameters': {'positive': 'girl at the shore', 'steps': 20},
                'conditions': {'character': 'girl'},
                'techniques': {'character': 'ip_adapter', 'pose': 'controlnet'},
                'editable': {
                  'positive': {'label': 'プロンプト', 'type': 'text'},
                  'steps': {
                    'label': 'ステップ数',
                    'type': 'integer',
                    'min': 1,
                    'max': 40,
                  },
                },
              },
              draftEdits: const {'steps': 25},
              enabled: true,
              approve: (value) => edits = value,
            ),
          ),
        ),
      ),
    );

    expect(find.textContaining('IP-Adapter'), findsOneWidget);
    expect(find.textContaining('ControlNet'), findsOneWidget);
    await tester.tap(find.text('プロンプトと詳細設定'));
    await tester.pumpAndSettle();
    final steps = find.descendant(
      of: find.widgetWithText(LabeledField, 'ステップ数'),
      matching: find.byType(TextFormField),
    );
    final generate = find.widgetWithText(FilledButton, 'この内容で生成する');
    expect(find.text('25'), findsOneWidget);
    await tester.enterText(steps, '99');
    await tester.ensureVisible(generate);
    await tester.tap(generate);
    await tester.pumpAndSettle();
    expect(edits, isNull);
    expect(find.text('1〜40の値を入力してください'), findsOneWidget);

    await tester.enterText(steps, '28');
    await tester.ensureVisible(generate);
    await tester.tap(generate);
    expect(edits, {'steps': 28});
  });
}
