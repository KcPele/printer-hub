import 'dart:async';
import 'dart:io';

import 'package:api_client/api_client.dart';
import 'package:api_client/testing.dart';
import 'package:bloc_test/bloc_test.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jobs_repository/jobs_repository.dart';
import 'package:printer_protocols/printer_protocols.dart';
import 'package:printerhub/print/print.dart';
import 'package:printers_repository/printers_repository.dart';

import '../../helpers/helpers.dart';

const _org = '0198c0de-0000-7000-8000-00000000000b';

void main() {
  late TestBackend backend;
  late KeptFiles kept;
  final printer = PrinterRead.fromJson(printerBody().cast());

  setUp(() async {
    backend = TestBackend()
      ..printerList = [printerBody()]
      ..plugInPrinter();
    await backend.signedInBefore();
    kept = KeptFiles();
  });
  tearDown(() => backend.close());

  PrintCubit build({bool canConvert = false, Job? retryOf}) => PrintCubit(
    printersRepository: backend.printers,
    jobsRepository: backend.jobs,
    documentsRepository: backend.documentsKept,
    documents: backend.documents,
    keep: kept.keep,
    organizationId: _org,
    printer: printer,
    canConvert: canConvert,
    retryOf: retryOf,
  );

  TypeMatcher<PrintState> on(PrintStep step) =>
      isA<PrintState>().having((s) => s.step, 'step', step);

  List<String> recorded() => [
    for (final event in backend.jobEvents.values.single)
      event['status'] as String,
  ];

  test('starts with nothing chosen', () {
    final cubit = build();
    addTearDown(cubit.close);

    expect(cubit.state, const PrintState());
    expect(cubit.state.step, PrintStep.choosing);
    expect(cubit.state.canUseSystemPrint, isFalse);
  });

  group('choose', () {
    blocTest<PrintCubit, PrintState>(
      'reads the chosen file',
      build: build,
      act: (cubit) => cubit.choose(),
      expect: () => [
        on(PrintStep.reading)
            .having((s) => s.document!.name, 'name', 'Report.pdf'),
        on(PrintStep.ready)
            .having((s) => s.preview!.pageCount, 'pages', 2)
            .having((s) => s.choices, 'choices', const PrintChoices()),
      ],
    );

    blocTest<PrintCubit, PrintState>(
      'does nothing when nothing is chosen',
      setUp: () => backend.picker.next = null,
      build: build,
      act: (cubit) => cubit.choose(),
      expect: () => <PrintState>[],
    );

    blocTest<PrintCubit, PrintState>(
      'takes a file the phone cannot draw to send as it is, with no preview',
      setUp: () => backend.picker.next = pickedPdf(name: 'Budget.xlsx'),
      build: build,
      act: (cubit) => cubit.choose(),
      expect: () => [
        on(PrintStep.reading),
        on(PrintStep.ready)
            .having((s) => s.document!.name, 'name', 'Budget.xlsx')
            .having((s) => s.preview, 'preview', isNull)
            .having((s) => s.asIs, 'as it is', isTrue)
            .having((s) => s.converted, 'converted', isNull),
      ],
    );

    blocTest<PrintCubit, PrintState>(
      'says when the file cannot be read',
      setUp: () => backend.renderer.unreadable = true,
      build: build,
      act: (cubit) => cubit.choose(),
      skip: 1,
      expect: () => [const PrintState(problem: PrintProblem.unreadableFile)],
    );

    blocTest<PrintCubit, PrintState>(
      'keeps the choices when another file is chosen',
      build: build,
      act: (cubit) async {
        await cubit.choose();
        cubit.change(const PrintChoices(copies: 3));
        backend.picker.next = pickedPdf(name: 'Photo.jpg');
        await cubit.choose();
      },
      skip: 4,
      expect: () => [
        on(PrintStep.ready)
            .having((s) => s.document!.mimeType, 'type', 'image/jpeg')
            .having((s) => s.choices.copies, 'copies', 3),
      ],
    );

    test('does not open the file browser while a file is being read', () async {
      final cubit = build();
      addTearDown(cubit.close);

      final first = cubit.choose();
      await cubit.choose();
      await first;

      expect(backend.picker.opened, 1);
    });

    test('says nothing once the screen has gone', () async {
      final cubit = build();
      final choosing = cubit.choose();
      await cubit.close();

      await choosing;

      expect(cubit.state.step, PrintStep.choosing);
    });
  });

  group('open', () {
    blocTest<PrintCubit, PrintState>(
      'reads a document handed to it, without the file browser',
      build: build,
      act: (cubit) => cubit.open(pickedPdf(name: 'Scan today.pdf')),
      expect: () => [
        on(PrintStep.reading)
            .having((s) => s.document!.name, 'name', 'Scan today.pdf'),
        on(PrintStep.ready).having((s) => s.preview!.pageCount, 'pages', 2),
      ],
      verify: (_) => expect(backend.picker.opened, 0),
    );

    test('a file on the phone is a document to print', () async {
      final file = File('${backend.scans.path}/Scan%20today.pdf')
        ..writeAsStringSync('%PDF-1.7 a scan');

      final document = PickedDocument.fromFile(file);

      expect(document.name, 'Scan today.pdf');
      expect(document.mimeType, 'application/pdf');
      expect(document.length, 15);
      expect(document.path, file.path);
      expect(
        String.fromCharCodes(await document.open().expand((b) => b).toList()),
        '%PDF-1.7 a scan',
      );
    });
  });

  test('choices only change once there is a document', () async {
    final cubit = build();
    addTearDown(cubit.close);

    cubit.change(const PrintChoices(copies: 5));
    expect(cubit.state.choices.copies, 1);

    await cubit.choose();
    cubit.change(const PrintChoices(copies: 5));
    expect(cubit.state.choices.copies, 5);
  });

  group('convert', () {
    PickedDocument office([String name = 'Budget.docx']) =>
        pickedPdfFile(backend.scans, name: name);

    blocTest<PrintCubit, PrintState>(
      'stops to ask before an Office file is converted',
      setUp: () => backend.picker.next = office(),
      build: () => build(canConvert: true),
      act: (cubit) => cubit.choose(),
      expect: () => [
        on(PrintStep.reading),
        on(PrintStep.deciding)
            .having((s) => s.document!.name, 'name', 'Budget.docx')
            .having((s) => s.preview, 'preview', isNull),
      ],
      verify: (_) => expect(backend.conversionList, isEmpty),
    );

    blocTest<PrintCubit, PrintState>(
      'sends an Office file as it is where the workspace converts nothing',
      setUp: () => backend.picker.next = office(),
      build: build,
      act: (cubit) => cubit.choose(),
      expect: () => [
        on(PrintStep.reading),
        on(PrintStep.ready)
            .having((s) => s.asIs, 'as it is', isTrue)
            .having((s) => s.converted, 'converted', isNull),
      ],
    );

    blocTest<PrintCubit, PrintState>(
      'sends a file that is not an Office one straight as it is',
      setUp: () => backend.picker.next = office('Photos.zip'),
      build: () => build(canConvert: true),
      act: (cubit) => cubit.choose(),
      expect: () => [
        on(PrintStep.reading),
        on(PrintStep.ready)
            .having((s) => s.document!.name, 'name', 'Photos.zip')
            .having((s) => s.asIs, 'as it is', isTrue),
      ],
      verify: (_) => expect(backend.conversionList, isEmpty),
    );

    blocTest<PrintCubit, PrintState>(
      'makes a PDF of an Office file, keeps it, and goes on as for a PDF',
      setUp: () => backend.picker.next = office(),
      build: () => build(canConvert: true),
      act: (cubit) async {
        await cubit.choose();
        await cubit.convert();
      },
      skip: 2,
      expect: () => [
        on(PrintStep.converting)
            .having((s) => s.document!.name, 'name', 'Budget.docx'),
        on(PrintStep.ready)
            .having((s) => s.document!.name, 'name', 'Budget.pdf')
            .having((s) => s.document!.mimeType, 'type', 'application/pdf')
            .having((s) => s.preview!.pageCount, 'pages', 2)
            .having((s) => s.asIs, 'as it is', isFalse)
            .having((s) => s.converted, 'converted', isNull),
      ],
      verify: (cubit) {
        final conversion = backend.conversionList.single;
        expect(conversion['file_name'], 'Budget.docx');
        expect(
          conversion['mime_type'],
          'application/vnd.openxmlformats-officedocument'
          '.wordprocessingml.document',
        );
        final pdf = kept.kept.single;
        expect(pdf.source, 'converted_pdf');
        expect(pdf.mimeType, 'application/pdf');
        expect(pdf.pageCount, 2);
        expect(pdf.file.path, cubit.state.document!.path);
        expect(pdf.file.readAsStringSync(), '%PDF-1.7 made');
      },
    );

    blocTest<PrintCubit, PrintState>(
      'sends the file as it is when it cannot be converted, saying why',
      setUp: () {
        backend
          ..picker.next = office()
          ..conversionFails = 'conversion.password_protected';
      },
      build: () => build(canConvert: true),
      act: (cubit) async {
        await cubit.choose();
        await cubit.convert();
      },
      skip: 3,
      expect: () => [
        on(PrintStep.ready)
            .having((s) => s.document!.name, 'name', 'Budget.docx')
            .having((s) => s.preview, 'preview', isNull)
            .having((s) => s.asIs, 'as it is', isTrue)
            .having(
              (s) => s.converted,
              'converted',
              'conversion.password_protected',
            ),
      ],
      verify: (_) => expect(kept.kept, isEmpty),
    );

    blocTest<PrintCubit, PrintState>(
      'sends the file as it is when conversions are switched off mid-way',
      setUp: () {
        backend
          ..picker.next = office()
          ..fail(
            'POST /organizations/$_org/conversions/conversion-1/start',
            403,
            'conversion.disabled',
          );
      },
      build: () => build(canConvert: true),
      act: (cubit) async {
        await cubit.choose();
        await cubit.convert();
      },
      skip: 3,
      expect: () => [
        on(PrintStep.ready)
            .having((s) => s.asIs, 'as it is', isTrue)
            .having((s) => s.converted, 'converted', 'conversion.disabled'),
      ],
    );

    blocTest<PrintCubit, PrintState>(
      'sends the file as it is when the PDF made cannot be read',
      setUp: () => backend.picker.next = office(),
      build: () => build(canConvert: true),
      act: (cubit) async {
        await cubit.choose();
        backend.renderer.unreadable = true;
        await cubit.convert();
      },
      skip: 3,
      expect: () => [
        on(PrintStep.ready)
            .having((s) => s.document!.name, 'name', 'Budget.docx')
            .having((s) => s.asIs, 'as it is', isTrue)
            .having((s) => s.converted, 'converted', 'conversion.unreadable')
            .having((s) => s.problem, 'problem', isNull),
      ],
      verify: (_) => expect(kept.kept, isEmpty),
    );

    test('goes on when the PDF cannot be kept', () async {
      backend.picker.next = office();
      final cubit = PrintCubit(
        printersRepository: backend.printers,
        jobsRepository: backend.jobs,
        documentsRepository: backend.documentsKept,
        documents: backend.documents,
        keep: (
          file, {
          required mimeType,
          pageCount,
          source = '',
          printerId,
          text,
        }) async => throw const FileSystemException('full'),
        organizationId: _org,
        printer: printer,
        canConvert: true,
      );
      addTearDown(cubit.close);
      await cubit.choose();

      await cubit.convert();

      expect(cubit.state.step, PrintStep.ready);
      expect(cubit.state.document!.name, 'Budget.pdf');
    });

    test('sends it as it is instead, when asked to, at once or while it is '
        'being converted', () async {
      backend.picker.next = office();
      final cubit = build(canConvert: true);
      addTearDown(cubit.close);
      await cubit.choose();

      cubit.sendAsIs();
      expect(cubit.state.step, PrintStep.ready);
      expect(cubit.state.asIs, isTrue);
      expect(cubit.state.document!.name, 'Budget.docx');

      await cubit.choose();
      final started = cubit.stream.firstWhere(
        (s) => s.step == PrintStep.converting,
      );
      final converting = cubit.convert();
      await started;
      cubit.sendAsIs();
      await converting;

      expect(cubit.state.step, PrintStep.ready);
      expect(cubit.state.asIs, isTrue);
      expect(cubit.state.converted, isNull);
      expect(kept.kept, isEmpty);
    });

    test('keeps settings applied while it was being converted', () async {
      backend.picker.next = office();
      final cubit = build(canConvert: true);
      addTearDown(cubit.close);
      await cubit.choose();

      final started = cubit.stream.firstWhere(
        (s) => s.step == PrintStep.converting,
      );
      final converting = cubit.convert();
      await started;
      cubit.startFrom(const PrintChoices(copies: 4));
      await converting;

      expect(cubit.state.step, PrintStep.ready);
      expect(cubit.state.document!.name, 'Budget.pdf');
      expect(cubit.state.choices.copies, 4);
    });

    test('keeps settings applied while it was being converted, when it '
        'could not be', () async {
      backend
        ..picker.next = office()
        ..conversionFails = 'conversion.unreadable';
      final cubit = build(canConvert: true);
      addTearDown(cubit.close);
      await cubit.choose();

      final started = cubit.stream.firstWhere(
        (s) => s.step == PrintStep.converting,
      );
      final converting = cubit.convert();
      await started;
      cubit.use(const PrintChoices(copies: 3, color: 'monochrome'));
      await converting;

      expect(cubit.state.asIs, isTrue);
      expect(cubit.state.converted, 'conversion.unreadable');
      expect(cubit.state.choices.copies, 3);
      expect(cubit.state.choices.color, 'monochrome');
    });

    test('sends it as it is when asked to while the PDF is being read, and '
        'does not then show the PDF', () async {
      final asked = Completer<void>();
      final read = Completer<DocumentPreview>();
      backend
        ..picker.next = office()
        ..documents = PrintDocuments(
          picker: backend.picker,
          renderer: _HeldRenderer(asked, read.future),
        );
      final cubit = build(canConvert: true);
      addTearDown(cubit.close);
      await cubit.choose();

      final converting = cubit.convert();
      await asked.future;
      expect(cubit.state.step, PrintStep.converting);
      cubit.sendAsIs();
      read.complete(const DocumentPreview(pageCount: 2));
      await converting;

      expect(cubit.state.step, PrintStep.ready);
      expect(cubit.state.asIs, isTrue);
      expect(cubit.state.document!.name, 'Budget.docx');
      expect(kept.kept, isEmpty);
    });

    test('converts nothing and sends nothing as it is when not asked '
        'about a file', () async {
      final cubit = build(canConvert: true);
      addTearDown(cubit.close);

      await cubit.convert();
      cubit.sendAsIs();
      expect(cubit.state, const PrintState());

      await cubit.choose();
      await cubit.convert();
      cubit.sendAsIs();
      expect(cubit.state.step, PrintStep.ready);
      expect(cubit.state.asIs, isFalse);
      expect(backend.conversionList, isEmpty);
    });

    test('stops converting when another file is chosen', () async {
      backend.picker.next = office();
      final cubit = build(canConvert: true);
      addTearDown(cubit.close);
      await cubit.choose();

      final started = cubit.stream.firstWhere(
        (s) => s.step == PrintStep.converting,
      );
      final converting = cubit.convert();
      await started;
      backend.picker.next = pickedPdf();
      await cubit.choose();
      await converting;

      expect(cubit.state.step, PrintStep.ready);
      expect(cubit.state.document!.name, 'Report.pdf');
      expect(kept.kept, isEmpty);
    });

    test('says nothing once the screen has gone', () async {
      backend.picker.next = office();
      final cubit = build(canConvert: true);
      await cubit.choose();
      final states = <PrintState>[];
      cubit.stream.listen(states.add);

      final started = cubit.stream.firstWhere(
        (s) => s.step == PrintStep.converting,
      );
      final converting = cubit.convert();
      await started;
      await cubit.close();
      await converting;

      expect(states.map((s) => s.step), [PrintStep.converting]);
      expect(kept.kept, isEmpty);
    });
  });

  group('print', () {
    test('sends the document, follows it, and keeps its record', () async {
      final cubit = build();
      addTearDown(cubit.close);
      await cubit.choose();
      cubit.change(
        const PrintChoices(copies: 2, color: 'monochrome', pageRanges: '1'),
      );

      await cubit.print();

      expect(cubit.state.step, PrintStep.finished);
      expect(cubit.state.progress!.stage, PrintStage.completed);
      // The printer got the file, named so it can be found again.
      final sent = backend.printed.single;
      expect(String.fromCharCodes(sent.data), '%PDF-1.7 a report');
      final jobName =
          sent.message.group(IppGroupTag.operation)!['job-name']!.first!
              as String;
      final job = backend.jobList.single;
      expect(jobName, 'Report.pdf [${(job['id']! as String).substring(0, 8)}]');
      expect(sent.message.group(IppGroupTag.job)!['copies']!.first, 2);
      // The backend has the job, how it was to be printed, and how it went.
      expect(job['title'], 'Report.pdf');
      expect(job['page_count'], 2);
      expect((job['settings']! as Map)['copies'], 2);
      expect(job['status'], 'completed');
      expect(job['connection_id'], 'connection-ipp-1');
      expect(recorded(), ['processing', 'printing', 'completed']);
      expect(backend.jobEvents.values.single[1]['printer_job_ref'], '1');
    });

    test('sends a file as it is, untouched, with no page count', () async {
      backend.picker.next = pickedPdfFile(backend.scans, name: 'Notes.zip');
      final cubit = build(canConvert: true);
      addTearDown(cubit.close);
      await cubit.choose();
      cubit.change(const PrintChoices(pageRanges: '1-2'));

      await cubit.print();

      expect(cubit.state.progress!.stage, PrintStage.completed);
      final sent = backend.printed.single;
      expect(String.fromCharCodes(sent.data), '%PDF-1.7 a report');
      final operation = sent.message.group(IppGroupTag.operation)!;
      expect(operation['document-format']!.first, 'application/octet-stream');
      // No pages to choose from in a file that cannot be read.
      expect(sent.message.group(IppGroupTag.job)!['page-ranges'], isNull);
      final job = backend.jobList.single;
      expect(job['title'], 'Notes.zip');
      expect(job['page_count'], isNull);
      expect(backend.renderer.drawn, 0);
    });

    test('draws the pages for a printer that does not read the file', () async {
      backend.plugInPrinter(formats: const ['image/pwg-raster']);
      final cubit = build();
      addTearDown(cubit.close);
      await cubit.choose();

      await cubit.print();

      expect(cubit.state.progress!.stage, PrintStage.completed);
      expect(backend.renderer.drawn, 2);
      expect(String.fromCharCodes(backend.printed.single.data.take(4)), 'RaS2');
    });

    test('records why a print failed', () async {
      backend.printerRefuses = IppStatus.clientErrorNotPossible;
      final cubit = build();
      addTearDown(cubit.close);
      await cubit.choose();

      await cubit.print();

      expect(cubit.state.progress!.stage, PrintStage.failed);
      expect(recorded(), ['processing', 'failed']);
      expect(
        backend.jobList.single['error_code'],
        'ipp.client-error-not-possible',
      );
    });

    test('records each connection tried, once', () async {
      backend.unplugPrinter();
      final cubit = build();
      addTearDown(cubit.close);
      await cubit.choose();

      await cubit.print();

      expect(cubit.state.progress!.errorCode, 'print.unreachable');
      expect(recorded(), ['processing', 'failed']);
    });

    test('prints while the API is out of reach, and syncs later', () async {
      final cubit = build();
      addTearDown(cubit.close);
      await cubit.choose();
      backend.offline = true;

      await cubit.print();

      expect(cubit.state.progress!.stage, PrintStage.completed);
      expect(backend.printed, hasLength(1));
      expect(backend.jobList, isEmpty);

      backend.offline = false;
      expect(await backend.jobs.sync(_org), 0);
      expect(backend.jobList.single['status'], 'completed');
    });

    test('stays on the document when the backend will not record it', () async {
      backend.fail('POST /organizations/$_org/jobs', 403, 'permission.denied');
      final cubit = build();
      addTearDown(cubit.close);
      await cubit.choose();

      await cubit.print();

      expect(cubit.state.step, PrintStep.ready);
      expect(cubit.state.error, isA<ApiProblem>());
      expect(backend.printed, isEmpty);
    });

    test(
      'does nothing before a document is chosen, or twice at once',
      () async {
        final cubit = build();
        addTearDown(cubit.close);

        await cubit.print();
        expect(backend.jobList, isEmpty);

        await cubit.choose();
        final first = cubit.print();
        await cubit.print();
        await first;
        expect(backend.jobList, hasLength(1));
      },
    );

    test('can be cancelled on the printer', () async {
      backend.printerJobState = 5;
      final cubit = build();
      addTearDown(cubit.close);
      await cubit.choose();

      final printing = cubit.print();
      await cubit.stream.firstWhere(
        (state) => state.progress?.stage == PrintStage.printing,
      );
      await cubit.cancel();
      await printing;

      expect(cubit.state.progress!.stage, PrintStage.cancelled);
      expect(recorded().last, 'cancelled');
    });

    test('cancelling with nothing printing does nothing', () async {
      final cubit = build();
      addTearDown(cubit.close);

      await cubit.cancel();

      expect(cubit.state, const PrintState());
    });

    test('finishes quietly when the screen has gone', () async {
      final cubit = build();
      await cubit.choose();

      final printing = cubit.print();
      await pumpEventQueue(times: 2);
      await cubit.close();
      await printing;

      // The document still went, and its record is still kept.
      expect(backend.printed, hasLength(1));
      expect(backend.jobList.single['status'], 'completed');
    });
  });

  group('saved settings', () {
    test('are fitted to what the printer offers', () {
      const saved = PrintChoices(
        copies: 5000,
        color: 'color',
        sides: 'two_sided_short_edge',
        mediaSize: 'iso_a3_297x420mm',
        tray: 'tray-9',
        quality: 'photo',
      );

      final fitted = PrintCubit.fitted(saved, printer);

      expect(fitted.copies, 999);
      expect(fitted.color, 'color');
      expect(fitted.sides, 'one_sided');
      expect(fitted.mediaSize, isNull);
      expect(fitted.tray, isNull);
      expect(fitted.quality, isNull);
    });

    test('keep everything the printer does offer', () {
      const saved = PrintChoices(
        copies: 2,
        color: 'monochrome',
        sides: 'two_sided_long_edge',
        mediaSize: 'iso_a4_210x297mm',
        tray: 'tray-1',
        quality: 'draft',
      );

      expect(PrintCubit.fitted(saved, printer), saved);
    });

    test('lose colour on a printer without it, and are left alone on one '
        'that has not said what it offers', () {
      final body = printerBody();
      final capabilities = body['capabilities']! as Map<String, Object?>;
      final mono = PrinterRead.fromJson(
        {
          ...body,
          'capabilities': {
            ...capabilities,
            'print': {
              ...capabilities['print']! as Map<String, Object?>,
              'color': false,
              'max_copies': null,
            },
          },
        }.cast(),
      );
      final unknown = PrinterRead.fromJson(
        {...body, 'capabilities': null}.cast(),
      );
      const saved = PrintChoices(copies: 150, color: 'color', tray: 'tray-9');

      expect(PrintCubit.fitted(saved, mono).color, 'auto');
      expect(PrintCubit.fitted(saved, mono).copies, 99);
      expect(
        PrintCubit.fitted(const PrintChoices(color: 'monochrome'), mono).color,
        'monochrome',
      );
      expect(PrintCubit.fitted(saved, unknown), saved);
    });

    test('take the place of the choices, but not of which pages', () async {
      final cubit = build();
      addTearDown(cubit.close);
      await cubit.choose();
      cubit
        ..change(const PrintChoices(pageRanges: '1'))
        ..use(const PrintChoices(copies: 4, tray: 'tray-9'));

      expect(cubit.state.choices.copies, 4);
      expect(cubit.state.choices.tray, isNull);
      expect(cubit.state.choices.pageRanges, '1');
      expect(cubit.state.document, isNotNull);
      expect(cubit.state.step, PrintStep.ready);
    });

    test('are what a print starts from, until choices are made', () async {
      final cubit = build();
      addTearDown(cubit.close);

      cubit.startFrom(const PrintChoices(copies: 2));
      expect(cubit.state.choices.copies, 2);

      await cubit.choose();
      cubit
        ..change(const PrintChoices(copies: 3))
        ..startFrom(const PrintChoices(copies: 2));
      expect(cubit.state.choices.copies, 3);
    });

    test('are not what a print starts from once some were used', () {
      final cubit = build();
      addTearDown(cubit.close);

      cubit
        ..use(const PrintChoices(copies: 6))
        ..startFrom(const PrintChoices(copies: 2));

      expect(cubit.state.choices.copies, 6);
    });

    test('change nothing once a print is over', () async {
      final cubit = build();
      addTearDown(cubit.close);
      await cubit.choose();
      await cubit.print();

      cubit
        ..startFrom(const PrintChoices(copies: 2))
        ..use(const PrintChoices(copies: 6));

      expect(cubit.state.step, PrintStep.finished);
      expect(cubit.state.choices.copies, 1);
    });

    test('change nothing while a print is on its way', () async {
      backend.printerJobState = 5;
      final cubit = build();
      addTearDown(cubit.close);
      await cubit.choose();
      final printing = cubit.print();
      await cubit.stream.firstWhere(
        (state) => state.progress?.stage == PrintStage.printing,
      );

      cubit
        ..startFrom(const PrintChoices(copies: 2))
        ..use(const PrintChoices(copies: 6));
      expect(cubit.state.choices.copies, 1);

      await cubit.cancel();
      await printing;
    });
  });

  group('trying again', () {
    Future<PrintCubit> failedOnce() async {
      backend.printerRefuses = IppStatus.clientErrorNotPossible;
      final cubit = build();
      addTearDown(cubit.close);
      await cubit.choose();
      await cubit.print();
      backend.printerRefuses = null;
      cubit.again();
      return cubit;
    }

    test('the same document the same way is another try of the job that '
        'failed', () async {
      final cubit = await failedOnce();
      final failed = backend.jobList.single['id'];

      await cubit.print();

      expect(cubit.state.progress!.stage, PrintStage.completed);
      expect(backend.jobList, hasLength(2));
      expect(backend.jobList.first['retry_of_job_id'], failed);
      expect(backend.jobList.first['status'], 'completed');
      expect(backend.printed, hasLength(1));
    });

    test('printed another way, it is a job of its own', () async {
      final cubit = await failedOnce();
      cubit.change(const PrintChoices(copies: 2));

      await cubit.print();

      expect(backend.jobList, hasLength(2));
      expect(backend.jobList.first['retry_of_job_id'], isNull);
    });

    test('another document is a job of its own', () async {
      final cubit = await failedOnce();
      backend.picker.next = pickedPdf(name: 'Other.pdf');
      await cubit.choose();

      await cubit.print();

      expect(backend.jobList.first['title'], 'Other.pdf');
      expect(backend.jobList.first['retry_of_job_id'], isNull);
    });

    test('is its own job when it cannot be recorded as a try', () async {
      final cubit = await failedOnce();
      backend.fail(
        'POST /organizations/$_org/jobs/${backend.jobList.single['id']}/retry',
        409,
        'job.not_retryable',
      );

      await cubit.print();

      expect(cubit.state.progress!.stage, PrintStage.completed);
      expect(backend.jobList, hasLength(2));
      expect(backend.jobList.first['retry_of_job_id'], isNull);
    });

    test('a print that worked is not tried again: the next is new', () async {
      final cubit = build();
      addTearDown(cubit.close);
      await cubit.choose();
      await cubit.print();
      cubit.again();

      await cubit.print();

      expect(backend.jobList, hasLength(2));
      expect(backend.jobList.first['retry_of_job_id'], isNull);
    });

    test('starts from a job in the history, with its choices', () async {
      backend.jobList = [jobBody(status: 'failed', copies: 3)];
      final cubit = build(retryOf: Job.fromJson(backend.jobList.single.cast()));
      addTearDown(cubit.close);
      expect(cubit.state.choices.copies, 3);

      await cubit.choose();
      await cubit.print();

      expect(backend.jobList.first['retry_of_job_id'], 'job-1');
      expect(backend.jobList.first['status'], 'completed');
    });

    test('starts from a scan in the history with nothing chosen', () {
      final cubit = build(retryOf: Job.fromJson(jobBody(type: 'scan').cast()));
      addTearDown(cubit.close);

      expect(cubit.state.choices, const PrintChoices());
    });
  });

  group('afterwards', () {
    test('goes back to the document to print it again', () async {
      final cubit = build();
      addTearDown(cubit.close);
      cubit.again();
      expect(cubit.state.step, PrintStep.choosing);

      await cubit.choose();
      await cubit.print();
      cubit.again();

      expect(cubit.state.step, PrintStep.ready);
      expect(cubit.state.progress, isNull);
      expect(cubit.state.document, isNotNull);
    });

    test(
      'offers the phone’s print dialog when the printer cannot take a PDF',
      () async {
        backend.plugInPrinter(formats: const ['application/postscript']);
        final cubit = build();
        addTearDown(cubit.close);
        await cubit.useSystemPrint();
        await cubit.choose();
        await cubit.print();
        expect(cubit.state.progress!.errorCode, 'print.format_not_supported');
        expect(cubit.state.canUseSystemPrint, isTrue);

        await cubit.useSystemPrint();

        expect(backend.renderer.systemPrinted.single.name, 'Report.pdf');
        expect(cubit.state.handedToSystem, isTrue);
        expect(cubit.state.canUseSystemPrint, isFalse);
      },
    );

    test('says so when the phone’s print dialog was dismissed', () async {
      backend
        ..plugInPrinter(formats: const ['application/postscript'])
        ..renderer.systemAccepts = false;
      final cubit = build();
      addTearDown(cubit.close);
      await cubit.choose();
      await cubit.print();

      await cubit.useSystemPrint();

      expect(cubit.state.handedToSystem, isFalse);
      expect(cubit.state.canUseSystemPrint, isTrue);
    });

    test('does not offer it for a picture, or after another failure', () async {
      backend
        ..plugInPrinter(formats: const ['application/postscript'])
        ..picker.next = pickedPdf(name: 'Photo.png');
      final cubit = build();
      addTearDown(cubit.close);
      await cubit.choose();
      await cubit.print();

      expect(cubit.state.canUseSystemPrint, isFalse);
    });
  });

  group('documents', () {
    test('a file is known by its ending', () {
      String typeOf(String name) => pickedPdf(name: name).mimeType;

      expect(typeOf('a.PDF'), 'application/pdf');
      expect(typeOf('a.jpg'), 'image/jpeg');
      expect(typeOf('a.jpeg'), 'image/jpeg');
      expect(typeOf('a.png'), 'image/png');
      expect(typeOf('a.docx'), contains('wordprocessingml'));
      expect(typeOf('README'), 'application/octet-stream');
    });

    test('documents and previews compare by value', () {
      expect(pickedPdf(), pickedPdf());
      expect(pickedPdf(), isNot(pickedPdf(name: 'Other.pdf')));
      DocumentPreview pages(int count) => DocumentPreview(pageCount: count);
      expect(pages(2), pages(2));
      expect(pages(2), isNot(pages(3)));
    });
  });
}

/// A renderer that says when a preview is asked for, and gives it when the
/// test says.
class _HeldRenderer extends FakePageRenderer {
  new(this._asked, this._preview);

  final Completer<void> _asked;
  final Future<DocumentPreview> _preview;

  @override
  Future<DocumentPreview> preview(PickedDocument document) {
    _asked.complete();
    return _preview;
  }
}
