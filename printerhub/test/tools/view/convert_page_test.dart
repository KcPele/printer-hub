import 'package:api_client/testing.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:printerhub/documents/documents.dart';
import 'package:printerhub/tools/tools.dart';

import '../../helpers/helpers.dart';

void main() {
  late TestBackend backend;

  setUp(() async {
    backend = TestBackend();
    backend.picker.next = pickedPdfFile(backend.scans, name: 'Budget.docx');
    await backend.signedInBefore();
  });
  tearDown(() => backend.close());

  /// Lets the file move to the server and the PDF come back.
  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 200; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pump(const Duration(milliseconds: 500));
      if (find.byType(CircularProgressIndicator).evaluate().isEmpty) break;
    }
    await tester.pumpAndSettle();
  }

  testWidgets('asks once, then makes a PDF and shows it as a card', (
    tester,
  ) async {
    final preferences = emptyPreferences();
    await tester.pumpApp(
      const ConvertPage(),
      backend: backend,
      preferencesRepository: preferences,
    );

    expect(find.text('To PDF'), findsOneWidget);
    await tester.tap(find.text('Choose a file'));
    await tester.pumpAndSettle();
    expect(find.text('Make a PDF on our server?'), findsOneWidget);
    await tester.tap(find.text('Convert'));
    await settle(tester);

    expect(preferences.convertAgreed, isTrue);
    expect(find.text('Your PDF is ready'), findsOneWidget);
    expect(find.byType(MadeFiles), findsOneWidget);

    // Not asked again.
    await tester.tap(find.text('Choose another'));
    await tester.pump();
    await settle(tester);
    expect(find.text('Make a PDF on our server?'), findsNothing);
    expect(backend.conversionList, hasLength(2));
  });

  testWidgets('stays as it was when the question is cancelled', (tester) async {
    await tester.pumpApp(const ConvertPage(), backend: backend);

    await tester.tap(find.text('Choose a file'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();

    expect(find.text('Make a PDF on our server?'), findsNothing);
    expect(find.text('Choose a file'), findsOneWidget);
    expect(backend.conversionList, isEmpty);
  });

  testWidgets('offers Cancel while it works, which goes back to choosing', (
    tester,
  ) async {
    await tester.pumpApp(
      const ConvertPage(),
      backend: backend,
      preferencesRepository: emptyPreferences(convertAgreed: true),
    );
    expect(find.text('Cancel'), findsNothing);

    await tester.tap(find.text('Choose a file'));
    await tester.pump();
    await tester.tap(find.text('Cancel'));
    await settle(tester);

    expect(find.text('Cancel'), findsNothing);
    expect(find.text('Your PDF is ready'), findsNothing);
    expect(find.text('Choose a file'), findsOneWidget);
  });

  testWidgets('says what to choose when it is not an Office file', (
    tester,
  ) async {
    backend.picker.next = pickedPdfFile(backend.scans);
    await tester.pumpApp(const ConvertPage(), backend: backend);

    await tester.tap(find.text('Choose a file'));
    await tester.pumpAndSettle();

    expect(
      find.text('Choose a Word, Excel, PowerPoint or text file.'),
      findsOneWidget,
    );
  });

  testWidgets('says why a conversion failed', (tester) async {
    backend.conversionFails = 'conversion.password_protected';
    await tester.pumpApp(
      const ConvertPage(),
      backend: backend,
      preferencesRepository: emptyPreferences(convertAgreed: true),
    );

    await tester.tap(find.text('Choose a file'));
    await settle(tester);

    expect(find.textContaining('password'), findsOneWidget);
  });

  testWidgets('opens on a document, with nothing to choose', (tester) async {
    await tester.pumpApp(
      ConvertPage(document: pickedPdfFile(backend.scans, name: 'Notes.txt')),
      backend: backend,
      preferencesRepository: emptyPreferences(convertAgreed: true),
    );
    await settle(tester);

    expect(find.text('Your PDF is ready'), findsOneWidget);
    expect(backend.picker.opened, 0);
  });

  testWidgets('shows what the tool made before, below the button', (
    tester,
  ) async {
    backend.documentList = [
      documentBody(name: 'Old.pdf', source: 'converted_pdf'),
    ];
    await tester.pumpApp(const ConvertPage(), backend: backend);
    await settle(tester);

    expect(find.text('Made here lately'), findsOneWidget);
    expect(find.text('Old.pdf'), findsOneWidget);
  });
}
