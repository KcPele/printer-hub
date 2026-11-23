import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mocktail/mocktail.dart';
import 'package:printerhub/convert/convert.dart';

import '../../helpers/helpers.dart';

void main() {
  group('askToConvert', () {
    Future<BuildContext> host(
      WidgetTester tester,
      MockPreferencesRepository preferences,
    ) async {
      late BuildContext context;
      await tester.pumpApp(
        Builder(
          builder: (c) {
            context = c;
            return const SizedBox();
          },
        ),
        preferencesRepository: preferences,
      );
      return context;
    }

    testWidgets('explains and remembers only Convert', (tester) async {
      final preferences = emptyPreferences();
      final context = await host(tester, preferences);
      final future = askToConvert(context, inPrint: true);
      await tester.pumpAndSettle();

      expect(find.text('Make a PDF on our server?'), findsOneWidget);
      expect(find.textContaining('deleted within an hour'), findsOneWidget);
      await tester.tap(find.text('Convert'));
      await tester.pumpAndSettle();

      expect(await future, ConvertAnswer.convert);
      verify(preferences.agreeToConvert).called(1);
    });

    testWidgets('Send as it is is not remembered', (tester) async {
      final preferences = emptyPreferences();
      final context = await host(tester, preferences);
      final future = askToConvert(context, inPrint: true);
      await tester.pumpAndSettle();

      await tester.tap(find.text('Send as it is'));
      await tester.pumpAndSettle();

      expect(await future, ConvertAnswer.asIs);
      verifyNever(preferences.agreeToConvert);
    });

    testWidgets('outside print the other button cancels', (tester) async {
      final preferences = emptyPreferences();
      final context = await host(tester, preferences);
      final future = askToConvert(context, inPrint: false);
      await tester.pumpAndSettle();

      expect(find.text('Send as it is'), findsNothing);
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();

      expect(await future, isNull);
      verifyNever(preferences.agreeToConvert);
    });
  });
}
