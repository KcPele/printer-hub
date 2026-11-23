import 'package:flutter_test/flutter_test.dart';

import '../helpers/helpers.dart';

void main() {
  group('PickedDocument', () {
    test('knows a Word file by its ending, however it is written', () {
      final document = pickedPdf(name: 'REPORT.DOCX');

      expect(
        document.mimeType,
        'application/vnd.openxmlformats-officedocument.wordprocessingml.document',
      );
      expect(document.isOffice, isTrue);
      expect(document.drawable, isFalse);
    });

    test('knows every kind that can be converted', () {
      const kinds = {
        'a.doc': 'application/msword',
        'a.odt': 'application/vnd.oasis.opendocument.text',
        'a.rtf': 'application/rtf',
        'a.txt': 'text/plain',
        'a.xls': 'application/vnd.ms-excel',
        'a.xlsx':
            'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet',
        'a.ods': 'application/vnd.oasis.opendocument.spreadsheet',
        'a.csv': 'text/csv',
        'a.ppt': 'application/vnd.ms-powerpoint',
        'a.pptx': 'application/vnd.openxmlformats-officedocument.presentationml.presentation',
        'a.odp': 'application/vnd.oasis.opendocument.presentation',
      };
      for (final MapEntry(:key, :value) in kinds.entries) {
        final document = pickedPdf(name: key);
        expect(document.mimeType, value, reason: key);
        expect(document.isOffice, isTrue, reason: key);
        expect(document.drawable, isFalse, reason: key);
      }
    });

    test('draws a PDF and a picture, which are not converted', () {
      for (final name in ['a.pdf', 'a.JPG', 'a.jpeg', 'a.png']) {
        final document = pickedPdf(name: name);
        expect(document.drawable, isTrue, reason: name);
        expect(document.isOffice, isFalse, reason: name);
      }
      expect(pickedPdf(name: 'a.pdf').mimeType, 'application/pdf');
      expect(pickedPdf(name: 'a.jpg').mimeType, 'image/jpeg');
      expect(pickedPdf(name: 'a.png').mimeType, 'image/png');
    });

    test('is a plain stream of bytes when the kind is not known', () {
      for (final name in ['notes', 'archive.zip']) {
        final document = pickedPdf(name: name);
        expect(document.mimeType, 'application/octet-stream', reason: name);
        expect(document.isOffice, isFalse, reason: name);
        expect(document.drawable, isFalse, reason: name);
      }
    });
  });
}
