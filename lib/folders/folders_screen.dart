import 'dart:io';

import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import '../l10n/l10n.dart';
import '../theme/suchi_theme.dart';
import '../widgets/suchi_widgets.dart';
import 'folder_import_controller.dart';

/// Folders picked on this device for the current account.
class FoldersScreen extends StatelessWidget {
  const FoldersScreen({required this.controller, super.key});

  final FolderImportController controller;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: Text(context.l10n.moreWatchedFolders)),
      body: SafeArea(
        child: ListenableBuilder(
          listenable: controller,
          builder: (context, _) {
            final preview = controller.preview;
            return ListView(
              padding: const EdgeInsets.fromLTRB(17, 8, 17, 24),
              children: [
                Text(
                  context.l10n.foldersAutoImportIntro,
                  style: Theme.of(context).textTheme.bodyMedium,
                ),
                if (Platform.isAndroid && controller.folders.isEmpty) ...[
                  const SizedBox(height: 6),
                  Text(
                    context.l10n.foldersAndroidHint,
                    style: Theme.of(context).textTheme.bodySmall,
                  ),
                ],
                const SizedBox(height: 14),
                if (controller.errorMessage case final message?) ...[
                  InlineError(message: message(context.l10n)),
                  const SizedBox(height: 12),
                ],
                if (controller.reportError case final message?) ...[
                  InlineError(message: message(context.l10n)),
                  const SizedBox(height: 12),
                ],
                if (preview != null) ...[
                  _PreviewCard(controller: controller, preview: preview),
                  const SizedBox(height: 12),
                ],
                for (final folder in controller.folders) ...[
                  _FolderCard(controller: controller, folder: folder),
                  const SizedBox(height: 12),
                ],
                if (controller.folders.isEmpty && !controller.busy)
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 12),
                    child: Text(
                      context.l10n.foldersEmpty,
                      style: Theme.of(context).textTheme.titleMedium,
                    ),
                  ),
                if (controller.atFolderLimit)
                  Text(
                    context.l10n.foldersLimit(
                      FolderImportController.maxFolders,
                    ),
                  )
                else
                  FilledButton.icon(
                    onPressed: controller.busy ? null : controller.addFolder,
                    icon: const Icon(Icons.create_new_folder_outlined),
                    label: Text(context.l10n.foldersAdd),
                    style: FilledButton.styleFrom(
                      minimumSize: const Size.fromHeight(48),
                    ),
                  ),
              ],
            );
          },
        ),
      ),
    );
  }
}

class _FolderCard extends StatelessWidget {
  const _FolderCard({required this.controller, required this.folder});

  final FolderImportController controller;
  final ImportFolder folder;

  @override
  Widget build(BuildContext context) {
    final colors = SuchiColors.of(context);
    final active = controller.activeFolderId == folder.id;
    final lastScan = folder.lastScanAtMs;
    return SuchiCard(
      padding: const EdgeInsets.fromLTRB(16, 10, 8, 14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Icon(Icons.folder_outlined, color: colors.muted),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  folder.displayName,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: Theme.of(context).textTheme.titleMedium,
                ),
              ),
              PopupMenuButton<String>(
                tooltip: context.l10n.foldersOptions,
                enabled: !controller.busy,
                onSelected: (_) => controller.removeFolder(folder),
                itemBuilder: (context) => [
                  PopupMenuItem(
                    value: 'remove',
                    child: Text(context.l10n.foldersRemove),
                  ),
                ],
              ),
            ],
          ),
          if (lastScan != null)
            Padding(
              padding: const EdgeInsets.only(left: 34, right: 8),
              child: Text(
                [
                  context.l10n.foldersScanned(
                    DateFormat.yMMMd(context.l10n.localeName)
                        .add_jm()
                        .format(DateTime.fromMillisecondsSinceEpoch(lastScan)),
                  ),
                  if (folder.lastImported > 0)
                    context.l10n.foldersImported(folder.lastImported),
                  if (folder.lastSkipped > 0)
                    context.l10n.foldersSkipped(folder.lastSkipped),
                ].join(' · '),
                style: Theme.of(context).textTheme.bodySmall,
              ),
            ),
          SwitchListTile.adaptive(
            contentPadding: EdgeInsets.zero,
            title: Text(context.l10n.foldersWatch),
            value: folder.autoImport,
            onChanged: controller.busy
                ? null
                : (enabled) => controller.setAutoImport(folder, enabled),
          ),
          if (active && controller.busy) ...[
            const SizedBox(height: 10),
            Padding(
              padding: const EdgeInsets.only(right: 8),
              child: _Progress(controller: controller),
            ),
          ],
          if (folder.autoImport) ...[
            const SizedBox(height: 12),
            if (controller.accessLost && active && controller.atFolderLimit)
              Text(context.l10n.foldersRemoveBeforeChoosing)
            else
              Padding(
                padding: const EdgeInsets.only(right: 8),
                child: OutlinedButton.icon(
                  onPressed: controller.busy
                      ? null
                      : controller.accessLost && active
                      ? controller.addFolder
                      : () => controller.rescan(folder),
                  icon: const Icon(Icons.refresh),
                  label: Text(
                    controller.accessLost && active
                        ? context.l10n.foldersChooseAgain
                        : lastScan == null
                        ? context.l10n.foldersReview
                        : context.l10n.foldersRescan,
                  ),
                  style: OutlinedButton.styleFrom(
                    minimumSize: const Size.fromHeight(48),
                  ),
                ),
              ),
          ],
        ],
      ),
    );
  }
}

class _Progress extends StatelessWidget {
  const _Progress({required this.controller});

  final FolderImportController controller;

  @override
  Widget build(BuildContext context) {
    final total = controller.progressTotal;
    final done = controller.progressDone;
    final label = switch (controller.phase) {
      FolderImportPhase.listing => context.l10n.foldersListing,
      FolderImportPhase.hashing => context.l10n.foldersReading(done, total),
      FolderImportPhase.checking => context.l10n.foldersChecking,
      FolderImportPhase.importing => context.l10n.foldersImporting(done, total),
      _ => '',
    };
    return Semantics(
      liveRegion: true,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          LinearProgressIndicator(value: total > 0 ? done / total : null),
          const SizedBox(height: 6),
          Text(label, style: Theme.of(context).textTheme.bodySmall),
        ],
      ),
    );
  }
}

class _PreviewCard extends StatelessWidget {
  const _PreviewCard({required this.controller, required this.preview});

  final FolderImportController controller;
  final FolderScanPreview preview;

  @override
  Widget build(BuildContext context) {
    final count = preview.newFiles.length;
    final size = _formatBytes(context.l10n, preview.newBytes);
    final skipped = preview.skipped;
    return SuchiCard(
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            preview.folder.displayName,
            style: Theme.of(context).textTheme.titleMedium,
          ),
          const SizedBox(height: 8),
          _row(
            context,
            context.l10n.foldersNewFiles,
            context.l10n.foldersNewCount(count, size),
          ),
          _row(
            context,
            context.l10n.foldersAlreadyArchived,
            '${preview.alreadyInArchive}',
          ),
          if (skipped.unsupported > 0)
            _row(
              context,
              context.l10n.foldersUnsupported,
              '${skipped.unsupported}',
            ),
          if (skipped.tooLarge > 0)
            _row(context, context.l10n.foldersTooLarge, '${skipped.tooLarge}'),
          if (skipped.hidden > 0)
            _row(context, context.l10n.foldersHidden, '${skipped.hidden}'),
          if (preview.unreadable > 0)
            _row(context, context.l10n.foldersChanged, '${preview.unreadable}'),
          if (skipped.notDownloaded > 0)
            _row(
              context,
              context.l10n.foldersNotDownloaded,
              '${skipped.notDownloaded}',
            ),
          if (preview.truncated)
            Padding(
              padding: const EdgeInsets.only(top: 6),
              child: Text(
                context.l10n.foldersTruncated,
                style: Theme.of(context).textTheme.bodySmall,
              ),
            ),
          const SizedBox(height: 12),
          FilledButton(
            onPressed: count == 0 || controller.busy
                ? null
                : controller.importPreview,
            style: FilledButton.styleFrom(
              minimumSize: const Size.fromHeight(48),
            ),
            child: Text(
              count == 0
                  ? context.l10n.foldersNothingNew
                  : context.l10n.foldersImport(count, size),
            ),
          ),
          TextButton(
            onPressed: controller.busy ? null : controller.dismissPreview,
            style: TextButton.styleFrom(minimumSize: const Size(48, 48)),
            child: Text(context.l10n.foldersNotNow),
          ),
        ],
      ),
    );
  }

  Widget _row(BuildContext context, String label, String value) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 3),
    child: Row(
      children: [
        Expanded(
          child: Text(label, style: Theme.of(context).textTheme.bodyMedium),
        ),
        const SizedBox(width: 12),
        Expanded(
          child: Text(
            value,
            textAlign: TextAlign.end,
            style: Theme.of(context).textTheme.bodyMedium,
          ),
        ),
      ],
    ),
  );

  static String _formatBytes(AppLocalizations l10n, int bytes) {
    if (bytes < 1024) return l10n.moreSizeB(bytes);
    final number = NumberFormat('0.0', l10n.localeName);
    if (bytes < 1024 * 1024) {
      return l10n.moreSizeKB(number.format(bytes / 1024));
    }
    if (bytes < 1024 * 1024 * 1024) {
      return l10n.moreSizeMB(number.format(bytes / (1024 * 1024)));
    }
    return l10n.moreSizeGB(number.format(bytes / (1024 * 1024 * 1024)));
  }
}
