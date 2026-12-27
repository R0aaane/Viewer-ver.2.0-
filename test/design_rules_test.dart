import 'dart:io';
import 'dart:math';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pdf_viewer/app/design_tokens.dart';

double _contrast(Color a, Color b) {
  final x = a.computeLuminance() + 0.05;
  final y = b.computeLuminance() + 0.05;
  return max(x, y) / min(x, y);
}

void main() {
  for (final (name, c) in [
    ('light', AppColors.light),
    ('dark', AppColors.dark),
  ]) {
    test('$name colours are readable on every background', () {
      final low = <String>[];
      void check(String pair, Color a, Color b, double minimum) {
        final ratio = _contrast(a, b);
        if (ratio < minimum) low.add('$pair ${ratio.toStringAsFixed(2)}');
      }

      final backgrounds = {
        'bg': c.bg,
        'surface': c.surface,
        'raised': c.raised,
        'selected': c.selected,
      };
      final texts = {
        'text': c.text,
        'textSub': c.textSub,
        'primaryText': c.primaryText,
        'danger': c.danger,
        'success': c.success,
        'warning': c.warning,
        'rating': c.rating,
        'tagArtist': c.tagArtist,
        'tagSeries': c.tagSeries,
        'tagCharacter': c.tagCharacter,
        'tagMediaType': c.tagMediaType,
        'tagFree': c.tagFree,
      };
      backgrounds.forEach((background, color) {
        texts.forEach(
          (text, value) => check('$text/$background', value, color, 4.5),
        );
        check('border/$background', c.border, color, 3);
      });
      check('onPrimary/primary', c.onPrimary, c.primary, 4.5);
      check('onDanger/danger', c.onDanger, c.danger, 4.5);
      check('primary/bg', c.primary, c.bg, 3);
      check('primary/surface', c.primary, c.surface, 3);
      expect(low, isEmpty);
    });
  }

  test('labels on pictures stay readable over a white page', () {
    final behind = Color.alphaBlend(Scrim.bg, const Color(0xFFFFFFFF));
    expect(_contrast(Scrim.text, behind), greaterThanOrEqualTo(4.5));
    expect(_contrast(Paper.text, Paper.bg), greaterThanOrEqualTo(4.5));
  });

  test('screens take sizes and colours from the shared scale', () {
    final rules = {
      'raw colour': RegExp(
        r'\bColor\(0x|\bColor\.fromARGB|\bColors\.(?!transparent\b)\w+',
      ),
      'raw font size': RegExp(r'fontSize: *[\d.]'),
      'font weight': RegExp(r'FontWeight\.(?!w400|w700)\w+'),
      'raw radius': RegExp(r'(?:BorderRadius|Radius)\.circular\( *[\d.]'),
      // The button fill is too light for text and icons; use primaryText.
      'primary as text': RegExp(r'cheme\.primary\b'),
      'faint outline': RegExp(r'(?:Border\.all|BorderSide)\([^;]{0,80}?\.with(?:Opacity|Values)\('),
      'small target': RegExp(
        r'\bdense: true|MaterialTapTargetSize\.shrinkWrap|VisualDensity\.compact',
      ),
      'raw offset': RegExp(r'\b(?:top|right|left|bottom): *[1-9]'),
      'raw spacing': RegExp(r'EdgeInsets\.\w+\([^)]*?(?<![\w.])[1-9]\d*(?:\.\d+)?(?![\w.])'),
    };
    final found = <String>[];
    for (final directory in ['app', 'scene', 'web', 'widgets', 'xviewer']) {
      for (final file in Directory('lib/$directory').listSync(recursive: true)) {
        if (file is! File || !file.path.endsWith('.dart')) continue;
        final path = file.path.replaceAll(r'\', '/');
        if (path.endsWith('app/design_tokens.dart')) continue;
        final source = file.readAsStringSync();
        // PDF documents have their own units and paper colours.
        if (source.contains("package:pdf/")) continue;
        rules.forEach((rule, pattern) {
          for (final match in pattern.allMatches(source)) {
            final line = '\n'.allMatches(source.substring(0, match.start)).length + 1;
            found.add('$path:$line $rule: ${match[0]!.replaceAll(RegExp(r'\s+'), ' ')}');
          }
        });
      }
    }
    expect(found, isEmpty, reason: found.join('\n'));
  });
}
