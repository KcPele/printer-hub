import 'dart:io';

import 'package:equatable/equatable.dart';
import 'package:printerhub/print/documents.dart';

export 'package:printerhub/print/documents.dart' show mimeTypeOfName;

/// A document that is open on the phone: its file, and what it is called.
///
/// Anything that has a file can open it by handing one of these to
/// `AppRoutes.documentView`: a kept document, a scan just saved, a page a
/// tool made. What can be done with it is decided there, in one place.
class OpenDocument extends Equatable {
  const new({
    required this.file,
    required this.name,
    required this.mimeType,
    this.source,
  });

  final File file;

  /// Its file name, such as `Receipts.pdf`.
  final String name;
  final String mimeType;

  /// What made it, as `DocumentSources` names it, when that is known. A
  /// picture changed from it is kept as that tool's too, so it is found
  /// where the one it came from is.
  final String? source;

  bool get isPdf => mimeType == 'application/pdf';

  /// A kind the API makes a PDF of: not one the phone draws itself, and
  /// not one the app does not know.
  bool get isOffice =>
      !isPdf &&
      mimeType != 'image/jpeg' &&
      mimeType != 'image/png' &&
      mimeType != 'application/octet-stream';
  bool get isPicture => mimeType.startsWith('image/');

  /// This, as the print screen and the tools take a file.
  PickedDocument get picked => PickedDocument(
    name: name,
    path: file.path,
    length: file.existsSync() ? file.lengthSync() : 0,
    open: file.openRead,
  );

  @override
  List<Object?> get props => [file.path, name, mimeType, source];
}
