import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:printerhub/documents/documents.dart';

void main() {
  test('a file’s kind is told from its name', () {
    expect(mimeTypeOfName('Scan.pdf'), 'application/pdf');
    expect(mimeTypeOfName('Photo.JPG'), 'image/jpeg');
    expect(mimeTypeOfName('Photo.jpeg'), 'image/jpeg');
    expect(mimeTypeOfName('Page.png'), 'image/png');
    expect(mimeTypeOfName('Words.txt'), 'text/plain');
    expect(mimeTypeOfName('Nothing'), 'application/octet-stream');
    expect(mimeTypeOfName('Odd.xyz'), 'application/octet-stream');
    expect(
      mimeTypeOfName('Budget.XLSX'),
      'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet',
    );
  });

  test('a document opened here is the same kind on the print screen', () {
    for (final name in ['Budget.docx', 'Slides.odp', 'Notes.csv', 'a.zip']) {
      final opened = OpenDocument(
        file: File('/nowhere/$name'),
        name: name,
        mimeType: mimeTypeOfName(name),
      );
      expect(opened.picked.mimeType, opened.mimeType, reason: name);
    }
  });

  test('an Office document is told from what the phone draws', () {
    OpenDocument of(String name) => OpenDocument(
      file: File('/nowhere/$name'),
      name: name,
      mimeType: mimeTypeOfName(name),
    );
    for (final name in ['Budget.docx', 'Notes.txt', 'Slides.odp']) {
      expect(of(name).isOffice, isTrue, reason: name);
    }
    for (final name in ['a.pdf', 'a.jpg', 'a.png', 'a.zip']) {
      expect(of(name).isOffice, isFalse, reason: name);
    }
  });
}
