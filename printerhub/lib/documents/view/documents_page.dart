import 'dart:async';
import 'dart:io';

import 'package:app_ui/app_ui.dart';
import 'package:documents_repository/documents_repository.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:printerhub/app/remembered.dart';
import 'package:printerhub/app/router/app_router.dart';
import 'package:printerhub/documents/cubit/documents_cubit.dart';
import 'package:printerhub/documents/document_sources.dart';
import 'package:printerhub/documents/document_words.dart';
import 'package:printerhub/documents/open_document.dart';
import 'package:printerhub/errors/error_messages.dart';
import 'package:printerhub/l10n/l10n.dart';
import 'package:printerhub/library/library.dart';
import 'package:printerhub/print/documents.dart';
import 'package:printerhub/printers/cubit/printers_cubit.dart';
import 'package:printerhub/printers/widgets/printer_choice_sheet.dart';
import 'package:printerhub/scan/scan_output.dart';
import 'package:printerhub/session/session.dart';

/// The documents the workspace keeps, such as scans: found, opened,
/// renamed, and deleted.
class DocumentsPage extends StatelessWidget {
  const new({super.key});

  @override
  Widget build(BuildContext context) {
    return BlocProvider(
      create: (context) {
        final cubit = DocumentsCubit(
          documentsRepository: context.read<DocumentsRepository>(),
          library: context.read<Library>(),
          renderer: context.read<PrintDocuments>().renderer,
          sharer: context.read<ScanSharer>(),
          organizationId: context.read<SessionCubit>().state.organization!.id,
          bringsRecent: true,
          remembered: context.read<Remembered>(),
        );
        unawaited(cubit.load());
        return cubit;
      },
      child: const DocumentsView(),
    );
  }
}

class DocumentsView extends StatelessWidget {
  const new({super.key});

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final cubit = context.read<DocumentsCubit>();
    final state = context.watch<DocumentsCubit>().state;
    final nothingYet =
        state.status == DocumentsStatus.ready &&
        state.query.isEmpty &&
        state.filter.isEmpty &&
        state.documents.isEmpty &&
        // Offline, the list says so instead of saying there is nothing.
        !state.offline;

    return DocumentsFeedback(
      child: Scaffold(
        appBar: AppBar(title: Text(l10n.documentsTitle)),
        body: SafeArea(
          child: switch (state.status) {
            DocumentsStatus.failed => EmptyState(
              illustration: AppIllustrations.private,
              title: l10n.documentsFailedTitle,
              message: errorMessage(l10n, state.error),
              action: FilledButton(
                onPressed: cubit.load,
                child: Text(l10n.loadingRetry),
              ),
            ),
            _ when nothingYet => EmptyState(
              illustration: AppIllustrations.private,
              title: l10n.documentsEmptyTitle,
              message: l10n.documentsEmptyBody,
            ),
            _ => RefreshIndicator(
              onRefresh: cubit.load,
              child: _Documents(state: state),
            ),
          },
        ),
      ),
    );
  }
}

/// Says, at the foot of the screen, why a document could not be fetched
/// or changed. Wraps anything that shows documents.
class DocumentsFeedback extends StatelessWidget {
  const new({required this.child, super.key});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return BlocListener<DocumentsCubit, DocumentsState>(
      listenWhen: (previous, current) =>
          (current.saved != null && previous.saved == null) ||
          (current.fetchFailed && !previous.fetchFailed) ||
          (current.error != null &&
              current.error != previous.error &&
              current.status == DocumentsStatus.ready),
      listener: (context, state) => ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(switch (state.saved) {
            SaveOutcome.saved => l10n.documentDownloaded,
            SaveOutcome.failed => l10n.documentDownloadFailed,
            null =>
              state.fetchFailed
                  ? l10n.documentFetchFailed
                  : errorMessage(l10n, state.error),
          }),
        ),
      ),
      child: child,
    );
  }
}

class _Documents extends StatelessWidget {
  const new({required this.state});

  final DocumentsState state;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final cubit = context.read<DocumentsCubit>();

    return ListView(
      physics: const AlwaysScrollableScrollPhysics(),
      padding: const EdgeInsets.fromLTRB(
        AppSpacing.page,
        AppSpacing.sm,
        AppSpacing.page,
        AppSpacing.xxl,
      ),
      children: [
        TextField(
          textInputAction: TextInputAction.search,
          autocorrect: false,
          onSubmitted: cubit.search,
          decoration: InputDecoration(
            labelText: l10n.documentsSearch,
            prefixIcon: const Icon(Icons.search),
            // Narrows the list to what made a document, and when.
            suffixIcon: IconButton(
              tooltip: l10n.documentsFilter,
              onPressed: () => showModalBottomSheet<void>(
                context: context,
                showDragHandle: true,
                isScrollControlled: true,
                builder: (_) =>
                    BlocProvider.value(value: cubit, child: const _Filter()),
              ),
              icon: Badge(
                isLabelVisible: !state.filter.isEmpty,
                child: const Icon(Icons.tune),
              ),
            ),
          ),
        ),
        const SizedBox(height: AppSpacing.lg),
        if (state.offline) ...[
          AppNotice(status: AppStatus.info, message: l10n.documentsOffline),
          const SizedBox(height: AppSpacing.md),
        ],
        if (state.status == DocumentsStatus.loading)
          const Padding(
            padding: EdgeInsets.all(AppSpacing.xxl),
            child: Center(child: CircularProgressIndicator()),
          )
        else if (state.documents.isEmpty)
          AppCard(
            tone: AppCardTone.muted,
            child: Text(
              // Narrowed to nothing, or searched for and not found.
              state.query.isEmpty && !state.filter.isEmpty
                  ? l10n.documentsNoneFiltered
                  : l10n.documentsNoMatch,
              style: context.textTheme.bodyLarge,
            ),
          )
        else
          for (final document in state.documents) ...[
            DocumentCard(document: document, state: state),
            const SizedBox(height: AppSpacing.md),
          ],
        if (state.next != null)
          Align(
            child: TextButton(
              onPressed: state.loadingMore ? null : cubit.more,
              child: Text(l10n.documentsMore),
            ),
          ),
      ],
    );
  }
}

/// The choice of what the list is narrowed to: what made a document,
/// and how far back. Each choice is applied as it is made.
class _Filter extends StatelessWidget {
  const new();

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final textTheme = context.textTheme;
    final cubit = context.read<DocumentsCubit>();
    final filter = context.select<DocumentsCubit, DocumentsFilter>(
      (cubit) => cubit.state.filter,
    );

    return SafeArea(
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(
          AppSpacing.page,
          0,
          AppSpacing.page,
          AppSpacing.lg,
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(l10n.documentsFilterTitle, style: textTheme.titleLarge),
            const SizedBox(height: AppSpacing.lg),
            Text(l10n.documentsFilterWhen, style: textTheme.titleMedium),
            const SizedBox(height: AppSpacing.sm),
            Wrap(
              spacing: AppSpacing.sm,
              runSpacing: AppSpacing.sm,
              children: [
                for (final age in DocumentsAge.values)
                  ChoiceChip(
                    label: Text(DocumentWords.age(l10n, age)),
                    selected: filter.age == age,
                    showCheckmark: false,
                    onSelected: (_) => cubit.filterBy(
                      DocumentsFilter(sources: filter.sources, age: age),
                    ),
                  ),
              ],
            ),
            const SizedBox(height: AppSpacing.lg),
            Text(l10n.documentsFilterMadeBy, style: textTheme.titleMedium),
            const SizedBox(height: AppSpacing.sm),
            Wrap(
              spacing: AppSpacing.sm,
              runSpacing: AppSpacing.sm,
              children: [
                for (final source in DocumentSources.all)
                  FilterChip(
                    label: Text(DocumentWords.source(l10n, source)),
                    selected: filter.sources.contains(source),
                    showCheckmark: false,
                    // Several can be chosen: the list is of any of them.
                    onSelected: (chosen) => cubit.filterBy(
                      DocumentsFilter(
                        sources: {
                          for (final other in filter.sources)
                            if (other != source) other,
                          if (chosen) source,
                        },
                        age: filter.age,
                      ),
                    ),
                  ),
              ],
            ),
            const SizedBox(height: AppSpacing.xl),
            Row(
              children: [
                TextButton(
                  onPressed: filter.isEmpty
                      ? null
                      : () => cubit.filterBy(const DocumentsFilter()),
                  child: Text(l10n.documentsFilterClear),
                ),
                const Spacer(),
                FilledButton(
                  onPressed: () => Navigator.of(context).pop(),
                  child: Text(l10n.documentsFilterDone),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

enum _DocumentAction {
  open,
  send,
  download,
  print,
  rename,
  share,
  unshare,
  delete,
}

/// One document, with what can be done with it: open, print, rename,
/// share with the workspace, delete.
class DocumentCard extends StatelessWidget {
  const new({required this.document, required this.state, super.key});

  final StoredDocument document;

  /// The list it is in.
  final DocumentsState state;

  Future<void> _do(BuildContext context, _DocumentAction action) async {
    final cubit = context.read<DocumentsCubit>();
    final l10n = context.l10n;
    switch (action) {
      case _DocumentAction.open:
        // Opened to be read here, on the phone, with what can be done
        // with it.
        final file = await cubit.fetch(document);
        if (file == null || !context.mounted) return;
        unawaited(
          context.push(
            AppRoutes.documentView,
            extra: OpenDocument(
              file: file,
              name: document.name,
              mimeType: document.mimeType,
              source: document.source,
            ),
          ),
        );
      case _DocumentAction.send:
        await cubit.send(document);
      case _DocumentAction.download:
        await cubit.download(document);
      case _DocumentAction.print:
        final router = GoRouter.of(context);
        final printer = await choosePrinter(context);
        if (printer == null) return;
        final file = await cubit.fetch(document);
        if (file == null) return;
        router.go(
          AppRoutes.printOn(printer.id),
          extra: PickedDocument.fromFile(file),
        );
      case _DocumentAction.rename:
        final name = await showDialog<String>(
          context: context,
          builder: (_) => _RenameDialog(name: document.name),
        );
        if (name != null) await cubit.rename(document, name);
      case _DocumentAction.share:
        await cubit.share(document, shared: true);
      case _DocumentAction.unshare:
        await cubit.share(document, shared: false);
      case _DocumentAction.delete:
        final confirmed = await showDialog<bool>(
          context: context,
          builder: (dialogContext) => AlertDialog(
            title: Text(l10n.documentDeleteTitle(document.name)),
            content: Text(l10n.documentDeleteBody),
            actions: [
              TextButton(
                onPressed: () => Navigator.of(dialogContext).pop(false),
                child: Text(l10n.documentCancel),
              ),
              TextButton(
                onPressed: () => Navigator.of(dialogContext).pop(true),
                child: Text(l10n.documentDelete),
              ),
            ],
          ),
        );
        if (confirmed ?? false) await cubit.remove(document);
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final textTheme = context.textTheme;
    final colors = context.colors;
    // Any kind of file can be sent to a printer that prints.
    final canPrint = context.select<PrintersCubit, bool>(
      (cubit) => cubit.state.printers.any(
        (printer) => printer.capabilities?.print.supported ?? true,
      ),
    );
    // True while this document is being fetched or changed, and false
    // while any is.
    final busy = state.busyId == document.id;
    final enabled = state.busyId == null;
    final canOpen = state.canOpen(document);
    final waiting = state.waiting.contains(document.id);
    // Only the person whose document it is decides who else sees it.
    final mine =
        document.ownerId != null &&
        document.ownerId ==
            context.select<SessionCubit, String?>(
              (cubit) => cubit.state.user?.id,
            );
    final tag = waiting
        ? l10n.documentWaiting
        : document.shared
        ? l10n.documentShared
        : !document.inCloud
        ? l10n.documentOnPhoneOnly
        : document.awaitsFile
        ? l10n.documentAwaitsFile
        : null;

    return AppCard(
      padding: const EdgeInsets.all(AppSpacing.lg),
      onTap: enabled && canOpen
          ? () => _do(context, _DocumentAction.open)
          : null,
      child: Row(
        children: [
          if (busy)
            const SizedBox.square(
              dimension: 24,
              child: CircularProgressIndicator(strokeWidth: 2),
            )
          else
            DocumentLikeness(
              mimeType: document.mimeType,
              picture: state.thumbnails[document.id],
            ),
          const SizedBox(width: AppSpacing.lg),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  document.name,
                  style: textTheme.titleMedium,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
                const SizedBox(height: AppSpacing.xxs),
                Text(
                  DocumentWords.detail(context, document),
                  style: textTheme.bodySmall?.copyWith(color: colors.textMuted),
                ),
                if (tag != null) ...[
                  const SizedBox(height: AppSpacing.sm),
                  StatusPill(
                    status: document.shared && !waiting
                        ? AppStatus.info
                        : AppStatus.neutral,
                    label: tag,
                  ),
                ],
              ],
            ),
          ),
          PopupMenuButton<_DocumentAction>(
            enabled: enabled,
            onSelected: (action) => _do(context, action),
            itemBuilder: (_) => [
              if (canOpen)
                PopupMenuItem(
                  value: _DocumentAction.send,
                  child: Text(l10n.documentSend),
                ),
              if (canOpen)
                PopupMenuItem(
                  value: _DocumentAction.download,
                  child: Text(l10n.documentDownload),
                ),
              if (canOpen && canPrint)
                PopupMenuItem(
                  value: _DocumentAction.print,
                  child: Text(l10n.documentPrint),
                ),
              PopupMenuItem(
                value: _DocumentAction.rename,
                child: Text(l10n.documentRename),
              ),
              if (mine && document.canFetch)
                PopupMenuItem(
                  value: document.shared
                      ? _DocumentAction.unshare
                      : _DocumentAction.share,
                  child: Text(
                    document.shared ? l10n.documentUnshare : l10n.documentShare,
                  ),
                ),
              PopupMenuItem(
                value: _DocumentAction.delete,
                child: Text(l10n.documentDelete),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

/// What a document looks like, small: its picture where there is one,
/// and the sign for its kind where there is not.
class DocumentLikeness extends StatelessWidget {
  const new({required this.mimeType, required this.picture, super.key});

  final String mimeType;

  /// Where the small picture is, or null when there is none.
  final String? picture;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final sign = Icon(DocumentWords.iconOf(mimeType), color: colors.emphasis);
    final picture = this.picture;
    if (picture == null) return SizedBox(width: 44, child: sign);

    return ClipRRect(
      borderRadius: context.shapes.chipRadius,
      child: DecoratedBox(
        // Paper is white in every theme.
        decoration: BoxDecoration(
          color: Colors.white,
          border: Border.all(color: colors.outline),
        ),
        child: SizedBox(
          width: 44,
          height: 58,
          child: Image.file(
            File(picture),
            fit: BoxFit.cover,
            alignment: Alignment.topCenter,
            // Drawn small: a list is no place for a full page in memory.
            cacheWidth: 132,
            errorBuilder: (_, _, _) => Center(child: sign),
          ),
        ),
      ),
    );
  }
}

/// Asks what a document should be called.
class _RenameDialog extends StatefulWidget {
  const new({required this.name});

  final String name;

  @override
  State<_RenameDialog> createState() => _RenameDialogState();
}

class _RenameDialogState extends State<_RenameDialog> {
  late final TextEditingController _name = TextEditingController(
    text: widget.name,
  );

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final name = _name.text.trim();

    return AlertDialog(
      title: Text(l10n.documentRename),
      content: TextField(
        controller: _name,
        autofocus: true,
        maxLength: 255,
        decoration: InputDecoration(labelText: l10n.documentNameLabel),
        onChanged: (_) => setState(() {}),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: Text(l10n.documentCancel),
        ),
        TextButton(
          onPressed: name.isEmpty || name == widget.name
              ? null
              : () => Navigator.of(context).pop(name),
          child: Text(l10n.documentRenameConfirm),
        ),
      ],
    );
  }
}
