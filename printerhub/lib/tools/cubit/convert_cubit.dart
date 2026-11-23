import 'dart:async';
import 'dart:io';

import 'package:bloc/bloc.dart';
import 'package:documents_repository/documents_repository.dart';
import 'package:printerhub/documents/document_sources.dart';
import 'package:printerhub/library/library.dart';
import 'package:printerhub/print/documents.dart';
import 'package:printerhub/tools/cubit/tool_state.dart';

/// Makes a PDF of a Word, Excel, PowerPoint or text file the person
/// chooses, on the server.
class ConvertCubit extends Cubit<ToolState> {
  new({
    required this._picker,
    required this._documentsRepository,
    required this._organizationId,
    required this._keep,
    required this._agree,
  }) : super(const ToolState());

  final DocumentPicker _picker;
  final DocumentsRepository _documentsRepository;
  final String _organizationId;
  final KeepFile _keep;

  /// Asks whether the file may leave the phone; false when it may not.
  final Future<bool> Function() _agree;
  bool _busy = false;

  /// Asks for a file and makes a PDF of it.
  Future<void> choose() async {
    if (_busy) return;
    _busy = true;
    try {
      await _work(await _picker.pick());
    } finally {
      _busy = false;
    }
  }

  /// Works on a document that is already open, with nothing to choose.
  Future<void> start(PickedDocument document) async {
    if (_busy) return;
    _busy = true;
    try {
      await _work(document);
    } finally {
      _busy = false;
    }
  }

  Future<void> _work(PickedDocument? document) async {
    if (document == null || isClosed) return;
    final name = nameWithoutEnding(document.name);
    if (!document.isOffice) {
      emit(ToolState(name: name, failure: 'tools.not_office'));
      return;
    }
    if (!await _agree() || isClosed) return;
    emit(ToolState(status: ToolStatus.working, name: name));

    ConversionProgress? last;
    try {
      await for (final progress in _documentsRepository.convertToPdf(
        organizationId: _organizationId,
        file: File(document.path),
        name: document.name,
        mimeType: document.mimeType,
      )) {
        last = progress;
      }
    } on Object {
      last = const ConversionFailed('conversion.failed');
    }
    if (isClosed) return;
    if (last case ConversionDone(:final pdf)) {
      emit(ToolState(status: ToolStatus.done, name: name, files: [pdf]));
      // Another file can be chosen while this one is being kept.
      _busy = false;
      try {
        await _keep(
          pdf,
          mimeType: 'application/pdf',
          source: DocumentSources.convertedPdf,
        );
      } on Object {
        // The PDF is still on the phone, and shown.
      }
    } else {
      emit(
        ToolState(
          name: name,
          failure: last is ConversionFailed ? last.code : 'conversion.failed',
        ),
      );
    }
  }
}
