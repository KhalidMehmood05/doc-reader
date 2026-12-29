import 'package:doc_reader/main.dart';
import 'package:doc_reader/samples.dart';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:offline_document_viewer/offline_document_viewer.dart';

void main() {
  group('format helpers', () {
    test('extensionOf handles normal and odd names', () {
      expect(extensionOf('Report.PDF'), 'pdf');
      expect(extensionOf('my.file.docx'), 'docx');
      expect(extensionOf('README'), '');
      expect(extensionOf('trailing.'), '');
    });

    test('supported formats include Office, PDF and text', () {
      for (final name in <String>[
        'a.pdf',
        'a.doc',
        'a.docx',
        'a.ppt',
        'a.pptx',
        'a.xls',
        'a.xlsx',
        'a.csv',
        'a.rtf',
        'a.txt',
      ]) {
        expect(isSupported(name), isTrue, reason: name);
      }
      expect(isSupported('a.zip'), isFalse);
      expect(isSupported('a.exe'), isFalse);
    });

    test('formatLabel groups extensions by family', () {
      expect(formatLabel('a.docx'), 'Word');
      expect(formatLabel('a.pptx'), 'Slides');
      expect(formatLabel('a.xlsx'), 'Excel');
      expect(formatLabel('a.pdf'), 'PDF');
      expect(formatLabel('a.txt'), 'Text');
    });

    test('formatBytes is human readable', () {
      expect(formatBytes(512), '512 B');
      expect(formatBytes(2048), '2.0 KB');
      expect(formatBytes(5 * 1024 * 1024), '5.0 MB');
    });
  });

  group('DocumentEntry', () {
    test('round-trips through JSON', () {
      final entry = DocumentEntry(
        path: '/data/documents/x_Report.pdf',
        name: 'Report.pdf',
        size: 12345,
        lastOpenedMs: 1700000000000,
        favorite: true,
        lastPosition: 4,
      );
      final restored = DocumentEntry.fromJson(entry.toJson());
      expect(restored.path, entry.path);
      expect(restored.name, entry.name);
      expect(restored.size, entry.size);
      expect(restored.favorite, isTrue);
      expect(restored.lastPosition, 4);
    });
  });

  group('bundled samples', () {
    test('all four samples pass document preflight', () {
      const samples = <String, String>{
        'Welcome to DocReader.pdf': samplePdfBase64,
        'Sample Word Document.docx': sampleDocxBase64,
        'Sample Presentation.pptx': samplePptxBase64,
        'Sample Spreadsheet.xlsx': sampleXlsxBase64,
      };
      for (final entry in samples.entries) {
        final report = DocumentPreflight.inspect(
          bytes: base64Decode(entry.value),
          fileName: entry.key,
        );
        expect(report, isNot(isA<DocumentFailure>()), reason: entry.key);
      }
    });
  });

  group('LibraryStore', () {
    test('deduplicates the same file imported twice', () {
      final store = LibraryStore();
      final first = store.addImported(<dynamic, dynamic>{
        'path': '/data/documents/a_Report.pdf',
        'name': 'Report.pdf',
        'size': 100,
      });
      first.favorite = true;
      final second = store.addImported(<dynamic, dynamic>{
        'path': '/data/documents/b_Report.pdf',
        'name': 'Report.pdf',
        'size': 100,
      });
      expect(store.entries.length, 1);
      expect(second.path, '/data/documents/b_Report.pdf');
      expect(second.favorite, isTrue);
    });
  });
}
