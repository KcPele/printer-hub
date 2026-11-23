import 'dart:async';

import 'package:app_ui/app_ui.dart';
import 'package:documents_repository/documents_repository.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:go_router/go_router.dart';
import 'package:jobs_repository/jobs_repository.dart';
import 'package:material_ui/material_ui.dart';
import 'package:preferences_repository/preferences_repository.dart';
import 'package:printerhub/convert/convert.dart';
import 'package:printerhub/errors/error_messages.dart';
import 'package:printerhub/l10n/l10n.dart';
import 'package:printerhub/library/library.dart';
import 'package:printerhub/print/cubit/presets_cubit.dart';
import 'package:printerhub/print/cubit/print_cubit.dart';
import 'package:printerhub/print/documents.dart';
import 'package:printerhub/print/print_words.dart';
import 'package:printerhub/print/widgets/print_options.dart';
import 'package:printerhub/print/widgets/print_presets.dart';
import 'package:printerhub/printers/cubit/printers_cubit.dart';
import 'package:printerhub/session/session.dart';
import 'package:printerhub/workspace/cubit/features_cubit.dart';
import 'package:printers_repository/printers_repository.dart';

/// Prints a document on one printer: choose it, say how, and follow it.
class PrintPage extends StatelessWidget {
  const new({required this.printerId, this.retryOf, this.document, super.key});

  final String printerId;

  /// The failed or cancelled job this print is another try of.
  final Job? retryOf;

  /// A document handed over to print, in place of one chosen here.
  final PickedDocument? document;

  @override
  Widget build(BuildContext context) {
    final printer = context.select<PrintersCubit, PrinterRead?>(
      (cubit) => cubit.state.printer(printerId),
    );
    if (printer == null) {
      return Scaffold(
        appBar: AppBar(),
        body: Center(child: Text(context.l10n.printerNotFound)),
      );
    }

    final organizationId = context.read<SessionCubit>().state.organization!.id;
    return MultiBlocProvider(
      providers: [
        BlocProvider(
          create: (context) {
            final cubit = PrintCubit(
              printersRepository: context.read<PrintersRepository>(),
              jobsRepository: context.read<JobsRepository>(),
              documentsRepository: context.read<DocumentsRepository>(),
              documents: context.read<PrintDocuments>(),
              keep: context.read<Library>().keeper(organizationId),
              organizationId: organizationId,
              printer: printer,
              // Off where the workspace keeps files on the phone, or keeps
              // none in the account.
              canConvert: context.read<FeaturesCubit>().enabled(
                'office_convert',
              ),
              retryOf: retryOf,
            );
            final handed = document;
            if (handed != null) unawaited(cubit.open(handed));
            return cubit;
          },
        ),
        BlocProvider(
          // Read at once, so the settings a print starts from are in
          // place by the time a file is chosen.
          lazy: false,
          create: (context) {
            final cubit = PresetsCubit(
              presetsRepository: context.read<PresetsRepository>(),
              organizationId: organizationId,
              printerId: printer.id,
            );
            unawaited(cubit.load());
            return cubit;
          },
        ),
      ],
      child: MultiBlocListener(
        listeners: [
          BlocListener<PresetsCubit, PresetsState>(
            listenWhen: (previous, current) =>
                !previous.loaded && current.loaded,
            listener: (context, _) {
              final usual = context.read<PresetsCubit>().standard?.print;
              if (usual != null) context.read<PrintCubit>().startFrom(usual);
            },
          ),
          BlocListener<PrintCubit, PrintState>(
            listenWhen: (previous, current) =>
                previous.step != PrintStep.deciding &&
                current.step == PrintStep.deciding,
            listener: (context, _) => unawaited(_decide(context)),
          ),
        ],
        child: PrintView(printer: printer),
      ),
    );
  }

  /// Asks, unless it was agreed to before, whether an Office file may go
  /// to the server to be made into a PDF. With no answer, nothing happens:
  /// another file can be chosen, or the screen left.
  static Future<void> _decide(BuildContext context) async {
    final cubit = context.read<PrintCubit>();
    if (context.read<PreferencesRepository>().convertAgreed) {
      await cubit.convert();
      return;
    }
    final answer = await askToConvert(context, inPrint: true);
    switch (answer) {
      case ConvertAnswer.convert:
        await cubit.convert();
      case ConvertAnswer.asIs:
        cubit.sendAsIs();
      case null:
        break;
    }
  }
}

class PrintView extends StatelessWidget {
  const new({required this.printer, super.key});

  final PrinterRead printer;

  @override
  Widget build(BuildContext context) {
    final step = context.select<PrintCubit, PrintStep>(
      (cubit) => cubit.state.step,
    );

    return PopScope(
      // A print in progress is cancelled or finished, not walked away from.
      canPop: step != PrintStep.printing,
      child: Scaffold(
        appBar: AppBar(title: Text(context.l10n.printTitle)),
        body: SafeArea(
          child: switch (step) {
            PrintStep.choosing ||
            PrintStep.reading ||
            PrintStep.deciding => const _Choose(),
            PrintStep.converting => const _Converting(),
            PrintStep.ready => _Ready(printer: printer),
            PrintStep.printing => const _Printing(),
            PrintStep.finished => const _Finished(),
          },
        ),
      ),
    );
  }
}

const EdgeInsets _padding = EdgeInsets.fromLTRB(
  AppSpacing.page,
  AppSpacing.sm,
  AppSpacing.page,
  AppSpacing.xxl,
);

class _Choose extends StatelessWidget {
  const new();

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final state = context.watch<PrintCubit>().state;
    final problem = switch (state.problem) {
      PrintProblem.unreadableFile => l10n.printUnreadableFile,
      null => null,
    };

    return SingleChildScrollView(
      padding: _padding,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const Center(
            child: AppIllustration(AppIllustrations.phonePrint, height: 200),
          ),
          const SizedBox(height: AppSpacing.xl),
          Text(
            l10n.printChooseTitle,
            style: context.textTheme.headlineSmall,
            textAlign: TextAlign.center,
          ),
          const SizedBox(height: AppSpacing.sm),
          Text(
            state.step == PrintStep.reading
                ? l10n.printReading
                : l10n.printChooseBody,
            style: context.textTheme.bodyLarge?.copyWith(
              color: context.colors.textMuted,
            ),
            textAlign: TextAlign.center,
          ),
          if (problem != null) ...[
            const SizedBox(height: AppSpacing.lg),
            AppNotice(message: problem),
          ],
          const SizedBox(height: AppSpacing.xl),
          AppSubmitButton(
            label: l10n.printChooseAction,
            loading: state.step == PrintStep.reading,
            onPressed: context.read<PrintCubit>().choose,
          ),
        ],
      ),
    );
  }
}

class _Converting extends StatelessWidget {
  const new();

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;

    return SingleChildScrollView(
      padding: _padding,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const SizedBox(height: AppSpacing.xxl),
          const Center(
            child: AppIllustration(AppIllustrations.phonePrint, height: 180),
          ),
          const SizedBox(height: AppSpacing.xl),
          const Center(child: CircularProgressIndicator()),
          const SizedBox(height: AppSpacing.lg),
          Text(
            l10n.printConverting,
            style: context.textTheme.titleLarge,
            textAlign: TextAlign.center,
          ),
          const SizedBox(height: AppSpacing.xxl),
          OutlinedButton(
            onPressed: context.read<PrintCubit>().sendAsIs,
            child: Text(l10n.printConvertingAsIs),
          ),
        ],
      ),
    );
  }
}

class _Ready extends StatefulWidget {
  const new({required this.printer});

  final PrinterRead printer;

  @override
  State<_Ready> createState() => _ReadyState();
}

class _ReadyState extends State<_Ready> {
  final _form = GlobalKey<FormState>();

  Future<void> _print() async {
    if (!_form.currentState!.validate()) return;
    FocusScope.of(context).unfocus();
    await context.read<PrintCubit>().print();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final textTheme = context.textTheme;
    final cubit = context.read<PrintCubit>();
    final state = context.watch<PrintCubit>().state;
    final document = state.document!;
    final preview = state.preview;
    final picture = preview?.firstPage;

    return SingleChildScrollView(
      padding: _padding,
      child: Form(
        key: _form,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            AppCard(
              child: Row(
                children: [
                  ClipRRect(
                    borderRadius: context.shapes.chipRadius,
                    child: SizedBox(
                      width: 72,
                      height: 96,
                      child: picture == null
                          ? ColoredBox(
                              color: context.colors.surfaceMuted,
                              child: const Icon(Icons.description_outlined),
                            )
                          : Image.memory(
                              picture,
                              fit: BoxFit.cover,
                              gaplessPlayback: true,
                            ),
                    ),
                  ),
                  const SizedBox(width: AppSpacing.lg),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          document.name,
                          style: textTheme.titleMedium,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                        ),
                        const SizedBox(height: AppSpacing.xs),
                        if (preview != null)
                          Text(
                            l10n.printPageCount(preview.pageCount),
                            style: textTheme.bodyMedium?.copyWith(
                              color: context.colors.textMuted,
                            ),
                          ),
                        TextButton(
                          onPressed: cubit.choose,
                          child: Text(l10n.printChooseAnother),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: AppSpacing.xl),
            Text(l10n.printOptionsTitle, style: textTheme.titleLarge),
            const SizedBox(height: AppSpacing.sm),
            const PrintPresets(),
            const SizedBox(height: AppSpacing.sm),
            AppCard(
              child: PrintOptions(
                printer: widget.printer,
                pageCount: preview?.pageCount ?? 1,
              ),
            ),
            if (state.converted case final code?) ...[
              const SizedBox(height: AppSpacing.lg),
              AppNotice(
                status: AppStatus.info,
                message: conversionMessage(l10n, code),
              ),
            ],
            if (state.asIs) ...[
              const SizedBox(height: AppSpacing.lg),
              AppNotice(status: AppStatus.warning, message: l10n.printAsIsNote),
            ],
            if (state.error != null) ...[
              const SizedBox(height: AppSpacing.lg),
              AppNotice(message: errorMessage(l10n, state.error)),
            ],
            const SizedBox(height: AppSpacing.xl),
            AppSubmitButton(
              label: state.asIs ? l10n.printSendAnyway : l10n.printAction,
              onPressed: _print,
            ),
          ],
        ),
      ),
    );
  }
}

class _Printing extends StatelessWidget {
  const new();

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final textTheme = context.textTheme;
    final progress = context.select<PrintCubit, PrintProgress?>(
      (cubit) => cubit.state.progress,
    );
    final stopped = progress?.stage == PrintStage.attention;

    return SingleChildScrollView(
      padding: _padding,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const SizedBox(height: AppSpacing.xxl),
          const Center(
            child: AppIllustration(AppIllustrations.printer, height: 180),
          ),
          const SizedBox(height: AppSpacing.xl),
          if (!stopped) const Center(child: CircularProgressIndicator()),
          const SizedBox(height: AppSpacing.lg),
          Text(
            PrintWords.stage(l10n, progress),
            style: textTheme.titleLarge,
            textAlign: TextAlign.center,
          ),
          if (stopped && progress != null) ...[
            const SizedBox(height: AppSpacing.lg),
            for (final reason in PrintWords.attention(l10n, progress)) ...[
              AppNotice(status: AppStatus.warning, message: reason),
              const SizedBox(height: AppSpacing.sm),
            ],
          ],
          if (progress?.fellBack ?? false) ...[
            const SizedBox(height: AppSpacing.lg),
            AppNotice(status: AppStatus.info, message: l10n.printFellBack),
          ],
          const SizedBox(height: AppSpacing.xxl),
          OutlinedButton(
            onPressed: context.read<PrintCubit>().cancel,
            child: Text(l10n.printCancel),
          ),
        ],
      ),
    );
  }
}

class _Finished extends StatelessWidget {
  const new();

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final textTheme = context.textTheme;
    final cubit = context.read<PrintCubit>();
    final state = context.watch<PrintCubit>().state;
    final progress = state.progress;
    final sentAsIs = state.asIs ? state.document?.name : null;

    final (status, icon, title, body) = switch (progress?.stage) {
      _ when state.handedToSystem => (
        AppStatus.info,
        Icons.ios_share,
        l10n.printSystemTitle,
        l10n.printSystemBody,
      ),
      PrintStage.completed => (
        AppStatus.success,
        Icons.check_circle_outline,
        l10n.printDoneTitle,
        l10n.printDoneBody,
      ),
      PrintStage.cancelled => (
        AppStatus.neutral,
        Icons.cancel_outlined,
        l10n.printCancelledTitle,
        l10n.printCancelledBody,
      ),
      PrintStage.unknown => (
        AppStatus.warning,
        Icons.help_outline,
        l10n.printUnknownTitle,
        PrintWords.failure(l10n, progress, sentAsIs: sentAsIs),
      ),
      PrintStage.failed => (
        AppStatus.error,
        Icons.error_outline,
        l10n.printFailedTitle,
        PrintWords.failure(l10n, progress, sentAsIs: sentAsIs),
      ),
      // The printer still has it, and the app has stopped watching.
      _ => (
        AppStatus.info,
        Icons.hourglass_bottom,
        l10n.printLeftTitle,
        l10n.printLeftBody,
      ),
    };
    final worked =
        state.handedToSystem ||
        progress?.stage == PrintStage.completed ||
        progress?.stage == PrintStage.printing;

    return SingleChildScrollView(
      padding: _padding,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const SizedBox(height: AppSpacing.xxl),
          Icon(
            icon,
            size: 72,
            color: context.semanticColors.status(status).foreground,
          ),
          const SizedBox(height: AppSpacing.lg),
          Text(
            title,
            style: textTheme.headlineSmall,
            textAlign: TextAlign.center,
          ),
          const SizedBox(height: AppSpacing.sm),
          Text(
            body,
            style: textTheme.bodyLarge?.copyWith(
              color: context.colors.textMuted,
            ),
            textAlign: TextAlign.center,
          ),
          const SizedBox(height: AppSpacing.xxl),
          AppSubmitButton(label: l10n.printDone, onPressed: context.pop),
          const SizedBox(height: AppSpacing.sm),
          OutlinedButton(
            onPressed: cubit.again,
            child: Text(worked ? l10n.printAgain : l10n.printTryAgain),
          ),
          if (state.canUseSystemPrint) ...[
            const SizedBox(height: AppSpacing.sm),
            OutlinedButton.icon(
              onPressed: cubit.useSystemPrint,
              icon: const Icon(Icons.ios_share),
              label: Text(l10n.printUseSystem),
            ),
          ],
        ],
      ),
    );
  }
}
