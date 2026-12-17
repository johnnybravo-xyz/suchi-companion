import 'dart:io';

import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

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
      appBar: AppBar(title: const Text('Watched folders')),
      body: SafeArea(
        child: ListenableBuilder(
          listenable: controller,
          builder: (context, _) {
            final preview = controller.preview;
            return ListView(
              padding: const EdgeInsets.fromLTRB(17, 8, 17, 24),
              children: [
                Text(
                  'Turn on auto-import to start watching a folder. '
                  'New files upload automatically. Existing files need your approval.',
                  style: Theme.of(context).textTheme.bodyMedium,
                ),
                if (Platform.isAndroid && controller.folders.isEmpty) ...[
                  const SizedBox(height: 6),
                  Text(
                    'Android does not allow choosing the Downloads folder itself. Choose a folder inside it.',
                    style: Theme.of(context).textTheme.bodySmall,
                  ),
                ],
                const SizedBox(height: 14),
                if (controller.errorMessage case final message?) ...[
                  InlineError(message: message),
                  const SizedBox(height: 12),
                ],
                if (controller.reportError case final message?) ...[
                  InlineError(message: message),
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
                      'No folders yet',
                      style: Theme.of(context).textTheme.titleMedium,
                    ),
                  ),
                if (controller.atFolderLimit)
                  const Text(
                    'You can have up to ${FolderImportController.maxFolders} '
                    'folders on this device. Remove a folder to add another.',
                  )
                else
                  FilledButton.icon(
                    onPressed: controller.busy ? null : controller.addFolder,
                    icon: const Icon(Icons.create_new_folder_outlined),
                    label: const Text('Add folder'),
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
                tooltip: 'Folder options',
                enabled: !controller.busy,
                onSelected: (_) => controller.removeFolder(folder),
                itemBuilder: (_) => const [
                  PopupMenuItem(value: 'remove', child: Text('Remove folder')),
                ],
              ),
            ],
          ),
          if (lastScan != null)
            Padding(
              padding: const EdgeInsets.only(left: 34, right: 8),
              child: Text(
                [
                  'Scanned ${DateFormat.yMMMd().add_jm().format(DateTime.fromMillisecondsSinceEpoch(lastScan))}',
                  if (folder.lastImported > 0)
                    '${folder.lastImported} imported',
                  if (folder.lastSkipped > 0) '${folder.lastSkipped} skipped',
                ].join(' · '),
                style: Theme.of(context).textTheme.bodySmall,
              ),
            ),
          SwitchListTile.adaptive(
            contentPadding: EdgeInsets.zero,
            title: const Text('Auto-import new files'),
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
              const Text('Remove this folder before choosing it again.')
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
                        ? 'Choose folder again'
                        : lastScan == null
                        ? 'Review existing files'
                        : 'Rescan folder',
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
      FolderImportPhase.listing => 'Listing files…',
      FolderImportPhase.hashing => 'Reading $done of $total',
      FolderImportPhase.checking => 'Checking with your archive…',
      FolderImportPhase.importing => 'Importing $done of $total',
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
            'New files',
            '$count (${_formatBytes(preview.newBytes)})',
          ),
          _row(
            context,
            'Already in your archive or Trash',
            '${preview.alreadyInArchive}',
          ),
          if (skipped.unsupported > 0)
            _row(context, 'Unsupported formats', '${skipped.unsupported}'),
          if (skipped.tooLarge > 0)
            _row(context, 'Larger than 64 MiB', '${skipped.tooLarge}'),
          if (skipped.hidden > 0) _row(context, 'Hidden', '${skipped.hidden}'),
          if (preview.unreadable > 0)
            _row(context, 'Changed while reading', '${preview.unreadable}'),
          if (skipped.notDownloaded > 0)
            _row(
              context,
              'Not downloaded from iCloud',
              '${skipped.notDownloaded}',
            ),
          if (preview.truncated)
            Padding(
              padding: const EdgeInsets.only(top: 6),
              child: Text(
                'Only the first 10,000 files were checked. Choose a smaller folder for the rest.',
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
                  ? 'Nothing new in this folder'
                  : 'Import $count ${count == 1 ? 'file' : 'files'} (${_formatBytes(preview.newBytes)})',
            ),
          ),
          TextButton(
            onPressed: controller.busy ? null : controller.dismissPreview,
            style: TextButton.styleFrom(minimumSize: const Size(48, 48)),
            child: const Text('Not now'),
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

  static String _formatBytes(int bytes) {
    if (bytes < 1024) return '$bytes B';
    if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(1)} KB';
    if (bytes < 1024 * 1024 * 1024) {
      return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
    }
    return '${(bytes / (1024 * 1024 * 1024)).toStringAsFixed(1)} GB';
  }
}
