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

  /// The conversion under way, and what ends the wait for it: true when
  /// it was stopped.
  StreamSubscription<ConversionProgress>? _conversion;
  Completer<bool>? _ended;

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

  /// Stops the conversion under way and goes back to choosing a file.
  Future<void> cancel() async {
    if (await _stop() && !isClosed) emit(const ToolState());
  }

  /// Stops the conversion under way, if there is one. True when there was.
  Future<bool> _stop() async {
    if (_conversion == null) return false;
    // The repository stops asking, and starts nothing more on the server.
    final cancelling = _conversion!.cancel();
    _conversion = null;
    _end(stopped: true);
    await cancelling;
    return true;
  }

  void _end({bool stopped = false}) {
    final ended = _ended;
    if (ended != null && !ended.isCompleted) ended.complete(stopped);
  }

  @override
  Future<void> close() async {
    await _stop();
    await super.close();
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
    final ended = _ended = Completer<bool>();
    _conversion = _documentsRepository
        .convertToPdf(
          organizationId: _organizationId,
          file: File(document.path),
          name: document.name,
          mimeType: document.mimeType,
        )
        .listen(
          (progress) => last = progress,
          onError: (Object _) {
            last = const ConversionFailed('conversion.failed');
            _end();
          },
          onDone: _end,
          cancelOnError: true,
        );
    // Cancelled, or the screen went: the conversion was stopped there.
    if (await ended.future || isClosed) return;
    _conversion = null;
    final outcome = last;
    if (outcome case ConversionDone(:final pdf)) {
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
          failure: outcome is ConversionFailed
              ? outcome.code
              : 'conversion.failed',
        ),
      );
    }
  }
}
