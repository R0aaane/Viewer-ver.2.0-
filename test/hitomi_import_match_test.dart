import 'package:flutter_test/flutter_test.dart';
import 'package:pdf_viewer/repository/mediaRepository.dart';

void main() {
  test('bulk import passes every selected gallery URL', () {
    const urls = [
      'https://hitomi.la/galleries/12345.html',
      'https://hitomi.la/galleries/67890.html',
    ];
    expect(
      const UrlImportOptions(
        convertHitomiToPdf: true,
      ).collectSourceUrls(urls.join('\n')),
      urls,
    );
  });
}
