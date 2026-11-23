import 'package:app_ui/app_ui.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:material_ui/material_ui.dart';
import 'package:preferences_repository/preferences_repository.dart';
import 'package:printerhub/l10n/l10n.dart';

/// What the person answered when asked to convert a file on the server.
enum ConvertAnswer {
  /// The file may go to the server to be made into a PDF.
  convert,

  /// The file is sent to the printer as it is.
  asIs,
}

/// Asks, before a file first leaves the phone for conversion, whether that
/// is all right.
///
/// "Convert" is remembered on this phone and the question is not asked
/// again; any other answer is not. With [inPrint] false there is nothing to
/// send as it is, so the second button is "Cancel" and returns null.
Future<ConvertAnswer?> askToConvert(
  BuildContext context, {
  required bool inPrint,
}) async {
  final preferences = context.read<PreferencesRepository>();
  final answer = await showModalBottomSheet<ConvertAnswer>(
    context: context,
    showDragHandle: true,
    isScrollControlled: true,
    builder: (sheetContext) => SafeArea(
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(
          AppSpacing.page,
          0,
          AppSpacing.page,
          AppSpacing.xl,
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              sheetContext.l10n.convertQuestionTitle,
              style: sheetContext.textTheme.titleLarge,
            ),
            const SizedBox(height: AppSpacing.md),
            Text(
              inPrint
                  ? sheetContext.l10n.convertQuestionBody
                  : sheetContext.l10n.convertQuestionBodyTool,
              style: sheetContext.textTheme.bodyMedium,
            ),
            const SizedBox(height: AppSpacing.lg),
            AppSubmitButton(
              label: sheetContext.l10n.convertQuestionConvert,
              onPressed: () =>
                  Navigator.of(sheetContext).pop(ConvertAnswer.convert),
            ),
            const SizedBox(height: AppSpacing.sm),
            OutlinedButton(
              onPressed: () =>
                  Navigator.of(sheetContext)
                      .pop(inPrint ? ConvertAnswer.asIs : null),
              child: Text(
                inPrint
                    ? sheetContext.l10n.convertQuestionAsIs
                    : sheetContext.l10n.convertQuestionCancel,
              ),
            ),
          ],
        ),
      ),
    ),
  );
  if (answer == ConvertAnswer.convert) await preferences.agreeToConvert();
  return answer;
}
