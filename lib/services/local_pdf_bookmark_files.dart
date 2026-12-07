import 'dart:io';
import 'dart:typed_data';

import 'package:path/path.dart' as p;
import 'package:syncfusion_flutter_pdf/pdf.dart';

import 'app_storage_paths.dart';
import 'pdf_range_bookmark_store.dart';

class AppLocalBookmarkFiles implements LocalBookmarkFiles {
  const AppLocalBookmarkFiles();

  Future<File> _file(String key) async {
    if (!RegExp(r'^pdfRangeBookmarks\.v1\.local\.\d+\.\d+$').hasMatch(key)) {
      throw ArgumentError.value(key, 'key');
    }
    final root = await getAppStorageDirectory();
    return File(p.join(root.path, 'pdf_bookmarks', '$key.pdf'));
  }

  @override
  Future<Uint8List?> read(String key) async {
    final file = await _file(key);
    return await file.exists() ? file.readAsBytes() : null;
  }

  @override
  Future<Uint8List> copy(
    String key,
    Uint8List source,
    int first,
    int last,
  ) async {
    final document = PdfDocument(inputBytes: source);
    final Uint8List bytes;
    try {
      if (first < 1 || last < first || last > document.pages.count) {
        throw RangeError('Bookmark range is outside the source PDF');
      }
      for (var index = document.pages.count - 1; index >= last; index--) {
        document.pages.removeAt(index);
      }
      for (var index = first - 2; index >= 0; index--) {
        document.pages.removeAt(index);
      }
      bytes = Uint8List.fromList(await document.save());
    } finally {
      document.dispose();
    }
    final file = await _file(key);
    await file.parent.create(recursive: true);
    final scratch = await file.parent.createTemp('writing-');
    try {
      final temporary = File(p.join(scratch.path, 'copy.pdf'));
      await temporary.writeAsBytes(bytes, flush: true);
      await temporary.rename(file.path);
    } finally {
      await scratch.delete(recursive: true);
    }
    return bytes;
  }

  @override
  Future<void> remove(String key) async {
    final file = await _file(key);
    if (await file.exists()) await file.delete();
  }
}
