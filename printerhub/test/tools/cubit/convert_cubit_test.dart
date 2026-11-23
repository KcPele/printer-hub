import 'package:flutter_test/flutter_test.dart';
import 'package:printerhub/library/library.dart';
import 'package:printerhub/tools/tools.dart';

import '../../helpers/helpers.dart';

const _org = '0198c0de-0000-7000-8000-00000000000b';

void main() {
  late TestBackend backend;
  late KeptFiles kept;
  var agreed = true;
  var asked = 0;

  setUp(() async {
    backend = TestBackend();
    await backend.signedInBefore();
    kept = KeptFiles();
    agreed = true;
    asked = 0;
    backend.picker.next = pickedPdfFile(backend.scans, name: 'Budget.docx');
  });
  tearDown(() => backend.close());

  ConvertCubit build({KeepFile? keep}) {
    final cubit = ConvertCubit(
      picker: backend.picker,
      documentsRepository: backend.documentsKept,
      organizationId: _org,
      keep: keep ?? kept.keep,
      agree: () async {
        asked++;
        return agreed;
      },
    );
    addTearDown(cubit.close);
    return cubit;
  }

  test('makes a PDF of the file and keeps it as converted_pdf', () async {
    final cubit = build();

    await cubit.choose();

    expect(cubit.state.status, ToolStatus.done);
    expect(cubit.state.name, 'Budget');
    expect(cubit.state.files, hasLength(1));
    expect(kept.kept.single.file.path, cubit.state.files.single.path);
    expect(kept.kept.single.mimeType, 'application/pdf');
    expect(kept.kept.single.source, 'converted_pdf');
  });

  test('works on a document that is already open, one at a time', () async {
    final cubit = build();
    final document = pickedPdfFile(backend.scans, name: 'Notes.txt');

    final first = cubit.start(document);
    await cubit.start(document);
    await first;

    expect(cubit.state.status, ToolStatus.done);
    expect(backend.picker.opened, 0);
    expect(backend.conversionList, hasLength(1));
  });

  test('fails a file that is not an Office file, without asking', () async {
    backend.picker.next = pickedPdfFile(backend.scans);
    final cubit = build();

    await cubit.choose();

    expect(cubit.state.status, ToolStatus.idle);
    expect(cubit.state.failure, 'tools.not_office');
    expect(asked, 0);
    expect(backend.conversionList, isEmpty);
  });

  test('stays idle when the file may not leave the phone', () async {
    agreed = false;
    final cubit = build();

    await cubit.choose();

    expect(asked, 1);
    expect(cubit.state, const ToolState());
    expect(backend.conversionList, isEmpty);
  });

  test('says why a conversion failed', () async {
    backend.conversionFails = 'conversion.password_protected';
    final cubit = build();

    await cubit.choose();

    expect(cubit.state.status, ToolStatus.idle);
    expect(cubit.state.failure, 'conversion.password_protected');
    expect(kept.kept, isEmpty);
  });

  test('is not troubled by a PDF that could not be kept', () async {
    final cubit = build(
      keep: (
        file, {
        required mimeType,
        pageCount,
        source = 'upload',
        printerId,
        text,
      }) => throw StateError('no room'),
    );

    await cubit.choose();

    expect(cubit.state.status, ToolStatus.done);
  });

  test('changes nothing when no file is chosen', () async {
    backend.picker.next = null;
    final cubit = build();

    await cubit.choose();

    expect(cubit.state, const ToolState());
  });

  group('while the workspace converts', () {
    /// Longer than the repository waits before it asks how it went.
    const pastAPoll = Duration(milliseconds: 1700);

    /// Until the file is on the server and the conversion has started.
    Future<void> started() async {
      while (backend.conversionList.firstOrNull?['status'] != 'queued') {
        await Future<void>.delayed(const Duration(milliseconds: 5));
      }
    }

    test('is cancelled, back to choosing, and asks no more', () async {
      final cubit = build();
      final making = cubit.choose();
      await started();

      await cubit.cancel();
      await making;

      expect(cubit.state, const ToolState());
      await Future<void>.delayed(pastAPoll);
      expect(backend.conversionList.single['status'], 'queued');
      expect(kept.kept, isEmpty);
    });

    test('stops when the screen closes', () async {
      final cubit = build();
      final making = cubit.choose();
      await started();

      await cubit.close();
      await making;

      await Future<void>.delayed(pastAPoll);
      expect(backend.conversionList.single['status'], 'queued');
      expect(kept.kept, isEmpty);
    });

    test('a cancel with nothing running changes nothing', () async {
      final cubit = build();

      await cubit.cancel();

      expect(cubit.state, const ToolState());
    });
  });

  test('says nothing once the screen has gone', () async {
    final cubit = build();
    final making = cubit.choose();
    await pumpEventQueue(times: 2);
    await cubit.close();
    await making;

    expect(cubit.state.files, isEmpty);
    expect(kept.kept, isEmpty);

    final closedFirst = build();
    final choosing = closedFirst.choose();
    await closedFirst.close();
    await choosing;
  });
}
