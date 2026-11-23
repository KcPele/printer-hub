import 'dart:async';

import 'package:app_ui/app_ui.dart';
import 'package:documents_repository/documents_repository.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:material_ui/material_ui.dart';
import 'package:preferences_repository/preferences_repository.dart';
import 'package:printerhub/convert/convert.dart';
import 'package:printerhub/documents/document_sources.dart';
import 'package:printerhub/documents/widgets/made_files.dart';
import 'package:printerhub/l10n/l10n.dart';
import 'package:printerhub/library/library.dart';
import 'package:printerhub/print/documents.dart';
import 'package:printerhub/session/session.dart';
import 'package:printerhub/tools/cubit/convert_cubit.dart';
import 'package:printerhub/tools/view/tool_scaffold.dart';

/// Makes a PDF of a Word, Excel, PowerPoint or text file, on the server.
class ConvertPage extends StatelessWidget {
  const new({this.document, super.key});

  /// A file that is already open, worked on at once. Null asks for one.
  final PickedDocument? document;

  @override
  Widget build(BuildContext context) {
    return BlocProvider(
      create: (context) {
        final organizationId = context
            .read<SessionCubit>()
            .state
            .organization!
            .id;
        final cubit = ConvertCubit(
          picker: context.read<PrintDocuments>().picker,
          documentsRepository: context.read<DocumentsRepository>(),
          organizationId: organizationId,
          keep: context.read<Library>().keeper(organizationId),
          agree: () => _agree(context),
        );
        final document = this.document;
        if (document != null) unawaited(cubit.start(document));
        return cubit;
      },
      child: const ConvertView(),
    );
  }

  /// True when the file may leave the phone: agreed to before, or now.
  static Future<bool> _agree(BuildContext context) async {
    if (context.read<PreferencesRepository>().convertAgreed) return true;
    final answer = await askToConvert(context, inPrint: false);
    return answer == ConvertAnswer.convert;
  }
}

class ConvertView extends StatelessWidget {
  const new({super.key});

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final cubit = context.read<ConvertCubit>();
    final state = context.watch<ConvertCubit>().state;
    final tone = context.semanticColors.status(AppStatus.success);

    return ToolScaffold(
      title: l10n.toolsConvert,
      explanation: l10n.toolsConvertExplanation,
      icon: Icons.picture_as_pdf_outlined,
      chooseLabel: l10n.toolsChooseOffice,
      state: state,
      onChoose: cubit.choose,
      onCancel: cubit.cancel,
      made: const {DocumentSources.convertedPdf},
      result: [
        const SizedBox(height: AppSpacing.xl),
        Icon(Icons.check_circle_outline, size: 72, color: tone.foreground),
        const SizedBox(height: AppSpacing.lg),
        Text(
          l10n.toolsConvertReady,
          style: context.textTheme.headlineSmall,
          textAlign: TextAlign.center,
        ),
        const SizedBox(height: AppSpacing.lg),
        MadeFiles(files: state.files, source: DocumentSources.convertedPdf),
      ],
    );
  }
}
