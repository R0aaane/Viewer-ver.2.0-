import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pdf_viewer/services/controller_navigation_service.dart';

void main() {
  for (final sheet in [false, true]) {
    for (final typing in [false, true]) {
      testWidgets(
        'Escape closes a ${sheet ? 'sheet' : 'dialog'}, typing: $typing',
        (tester) async {
          await tester.pumpWidget(
            MaterialApp(
              builder: (_, child) => ControllerNavigationShell(child: child!),
              home: Builder(
                builder: (context) => TextButton(
                  onPressed: () {
                    Widget body(BuildContext _) => Material(
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          const Text('panel'),
                          TextField(autofocus: typing),
                          TextButton(
                            autofocus: !typing,
                            onPressed: () {},
                            child: const Text('inside'),
                          ),
                        ],
                      ),
                    );
                    if (sheet) {
                      showModalBottomSheet<void>(
                        context: context,
                        builder: body,
                      );
                    } else {
                      showDialog<void>(
                        context: context,
                        builder: (context) => Dialog(child: body(context)),
                      );
                    }
                  },
                  child: const Text('open'),
                ),
              ),
            ),
          );
          await tester.tap(find.text('open'));
          await tester.pumpAndSettle();
          expect(find.text('panel'), findsOneWidget);
          await tester.sendKeyEvent(LogicalKeyboardKey.escape);
          await tester.pumpAndSettle();
          expect(find.text('panel'), findsNothing);
        },
      );
    }
  }

  testWidgets('Escape leaves a panel that must stay open', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        builder: (_, child) => ControllerNavigationShell(child: child!),
        home: Builder(
          builder: (context) => TextButton(
            onPressed: () => showDialog<void>(
              context: context,
              barrierDismissible: false,
              builder: (_) => const AlertDialog(title: Text('running')),
            ),
            child: const Text('open'),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(find.text('running'), findsOneWidget);
  });
}
