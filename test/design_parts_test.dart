import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pdf_viewer/app/app_theme.dart';
import 'package:pdf_viewer/widgets/design_parts.dart';

void main() {
  testWidgets('a label sits 8 above its field and names it', (tester) async {
    final semantics = tester.ensureSemantics();
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(),
        home: const Scaffold(
          body: LabeledField(
            label: '題名',
            child: TextField(
              decoration: InputDecoration(
                label: FieldLabel('題名'),
                hintText: '例: 旅行',
              ),
            ),
          ),
        ),
      ),
    );
    final field = tester.getRect(find.byType(TextField));
    expect(field.top - tester.getRect(find.text('題名')).bottom, 8);
    expect(field.height, 48);
    expect(
      tester.getSemantics(find.byType(EditableText)).label,
      contains('題名'),
    );
    semantics.dispose();
  });

  testWidgets('an error stays until the next message replaces it', (
    tester,
  ) async {
    late BuildContext context;
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(),
        builder: (_, child) => AppMessenger(child: child!),
        home: Scaffold(
          body: Builder(
            builder: (c) {
              context = c;
              return const SizedBox();
            },
          ),
        ),
      ),
    );
    ScaffoldMessenger.of(context).showSnackBar(errorSnackBar('保存できません'));
    await tester.pumpAndSettle();
    await tester.pump(const Duration(minutes: 1));
    await tester.pumpAndSettle();
    expect(find.text('保存できません'), findsOneWidget);
    expect(find.byIcon(Icons.error_outline), findsOneWidget);

    ScaffoldMessenger.of(
      context,
    ).showSnackBar(const SnackBar(content: Text('保存しました')));
    await tester.pumpAndSettle();
    expect(find.text('保存できません'), findsNothing);
    expect(find.text('保存しました'), findsOneWidget);
    await tester.pump(const Duration(seconds: 5));
    await tester.pumpAndSettle();
    expect(find.text('保存しました'), findsNothing);
  });
}
