import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import '../auth/session_controller.dart';
import '../documents/document_list_mode.dart';
import '../l10n/l10n.dart';
import '../offline/offline_document_store.dart';
import '../scan/scan_queue_store.dart';
import '../scan/scanner_bridge.dart';
import '../theme/suchi_theme.dart';
import '../widgets/adaptive_layout.dart';
import '../widgets/suchi_widgets.dart';
import 'about_sheet.dart';
import 'account_sheet.dart';
import 'app_settings_controller.dart';

class MoreScreen extends StatefulWidget {
  const MoreScreen({
    required this.session,
    required this.settings,
    required this.offlineDocuments,
    required this.queue,
    this.onOpenFolders,
    this.onOpenTrash,
    super.key,
  });

  final SessionController session;
  final AppSettingsController settings;
  final OfflineDocumentStore offlineDocuments;
  final ScanQueueStore queue;
  final VoidCallback? onOpenFolders;
  final VoidCallback? onOpenTrash;

  @override
  State<MoreScreen> createState() => _MoreScreenState();
}

class _MoreScreenState extends State<MoreScreen> {
  bool _savingTheme = false;
  bool _savingOcr = false;
  bool _choosingCaptureMode = false;
  bool _savingDocumentListMode = false;
  bool _retrying = false;

  Future<void> _signOut(BuildContext context) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(context.l10n.moreConfirmSignOut),
        content: Text(context.l10n.moreConfirmSignOutDescription),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: Text(context.l10n.cancel),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: Text(context.l10n.signOut),
          ),
        ],
      ),
    );
    if (confirmed != true) return;
    final signedOut = await widget.session.signOut();
    if (signedOut || !context.mounted) return;
    await showDialog<void>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(context.l10n.moreSignOutIncomplete),
        content: Text(context.l10n.moreSignOutFailed),
        actions: [
          FilledButton(
            onPressed: () => Navigator.pop(context),
            child: Text(context.l10n.moreOk),
          ),
        ],
      ),
    );
  }

  Future<T?> _showSettingsSheet<T>({
    required LocalizedMessage title,
    required WidgetBuilder builder,
  }) => showModalBottomSheet<T>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    backgroundColor: SuchiColors.of(context).paper,
    sheetAnimationStyle: SuchiMotion.sheetStyle(context),
    clipBehavior: Clip.antiAlias,
    builder: (context) {
      final colors = SuchiColors.of(context);
      return AdaptiveSheetContent(
        padding: EdgeInsets.zero,
        includeKeyboardInset: false,
        child: LayoutBuilder(
          builder: (context, constraints) => ConstrainedBox(
            constraints: BoxConstraints(
              maxHeight: constraints.maxHeight * 0.85,
            ),
            child: Material(
              color: colors.paper,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Padding(
                    padding: const EdgeInsets.fromLTRB(20, 12, 12, 4),
                    child: Row(
                      children: [
                        Expanded(
                          child: Text(
                            title(context.l10n),
                            style: Theme.of(context).textTheme.titleLarge,
                          ),
                        ),
                        const SizedBox(width: 8),
                        TextButton(
                          style: TextButton.styleFrom(
                            minimumSize: const Size(48, 48),
                          ),
                          onPressed: () => Navigator.pop(context),
                          child: Text(context.l10n.close),
                        ),
                      ],
                    ),
                  ),
                  Flexible(
                    child: SingleChildScrollView(
                      padding: EdgeInsets.fromLTRB(
                        20,
                        8,
                        20,
                        24 + MediaQuery.viewInsetsOf(context).bottom,
                      ),
                      child: ListTileTheme(
                        data: _rowTheme(context),
                        child: Builder(builder: builder),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      );
    },
  );

  Future<void> _chooseTheme() async {
    if (_savingTheme || !widget.settings.loaded) return;
    final settings = widget.settings;
    setState(() => _savingTheme = true);
    try {
      final selected = await _showSettingsSheet<ThemeMode>(
        title: (l10n) => l10n.moreAppearance,
        builder: (context) => ListenableBuilder(
          listenable: settings,
          builder: (context, _) => Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              for (final mode in ThemeMode.values)
                Semantics(
                  checked: settings.themeMode == mode,
                  inMutuallyExclusiveGroup: true,
                  child: ListTile(
                    leading: Icon(_themeIcon(mode)),
                    title: Text(_themeLabel(context, mode)),
                    subtitle: mode == ThemeMode.system
                        ? Text(context.l10n.moreFollowDevice)
                        : null,
                    selected: settings.themeMode == mode,
                    trailing: settings.themeMode == mode
                        ? const Icon(Icons.check)
                        : null,
                    onTap: () => Navigator.pop(context, mode),
                  ),
                ),
            ],
          ),
        ),
      );
      if (selected != null) await settings.setThemeMode(selected);
    } catch (_) {
      if (!mounted) return;
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(context.l10n.moreThemeSaveFailed)));
    } finally {
      if (mounted) setState(() => _savingTheme = false);
    }
  }

  Future<void> _chooseDocumentView() async {
    if (_savingDocumentListMode || !widget.settings.loaded) return;
    final settings = widget.settings;
    setState(() => _savingDocumentListMode = true);
    try {
      final selected = await _showSettingsSheet<DocumentListMode>(
        title: (l10n) => l10n.moreDocumentView,
        builder: (context) => Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            for (final mode in DocumentListMode.values)
              Semantics(
                checked: settings.documentListMode == mode,
                inMutuallyExclusiveGroup: true,
                child: ListTile(
                  leading: Icon(_viewIcon(mode)),
                  title: Text(_viewLabel(context, mode)),
                  subtitle: Text(switch (mode) {
                    DocumentListMode.standard => context.l10n.moreStandardHint,
                    DocumentListMode.compact => context.l10n.moreCompactHint,
                    DocumentListMode.detailed => context.l10n.moreDetailedHint,
                  }),
                  selected: settings.documentListMode == mode,
                  trailing: settings.documentListMode == mode
                      ? const Icon(Icons.check)
                      : null,
                  onTap: () => Navigator.pop(context, mode),
                ),
              ),
          ],
        ),
      );
      if (selected != null) await settings.setDocumentListMode(selected);
    } catch (_) {
      if (!mounted) return;
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(context.l10n.moreViewSaveFailed)));
    } finally {
      if (mounted) setState(() => _savingDocumentListMode = false);
    }
  }

  Future<void> _setServerOcrOnly(bool value) async {
    if (_savingOcr || !widget.settings.loaded) return;
    setState(() => _savingOcr = true);
    try {
      await widget.settings.setServerOcrOnly(value);
    } catch (_) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(context.l10n.moreCaptureSaveFailed)),
      );
    } finally {
      if (mounted) setState(() => _savingOcr = false);
    }
  }

  Future<void> _chooseCaptureMode() async {
    if (_choosingCaptureMode || !widget.settings.loaded) return;
    final settings = widget.settings;
    setState(() => _choosingCaptureMode = true);
    try {
      final selected = await _showSettingsSheet<CaptureMode>(
        title: (l10n) => l10n.moreCameraMode,
        builder: (context) => Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            for (final mode in CaptureMode.values)
              Semantics(
                checked: settings.captureMode == mode,
                inMutuallyExclusiveGroup: true,
                child: ListTile(
                  leading: Icon(
                    mode == CaptureMode.scanner
                        ? Icons.document_scanner_outlined
                        : Icons.photo_camera_outlined,
                  ),
                  title: Text(
                    mode == CaptureMode.scanner
                        ? context.l10n.scanModeScanner
                        : context.l10n.scanModePhoto,
                  ),
                  subtitle: Text(
                    mode == CaptureMode.scanner
                        ? context.l10n.scanModeCleanup
                        : context.l10n.scanModeFullFrame,
                  ),
                  selected: settings.captureMode == mode,
                  trailing: settings.captureMode == mode
                      ? const Icon(Icons.check)
                      : null,
                  onTap: () => Navigator.pop(context, mode),
                ),
              ),
          ],
        ),
      );
      if (selected != null) await settings.setCaptureMode(selected);
    } catch (_) {
      if (!mounted) return;
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(context.l10n.scanModeSaveFailed)));
    } finally {
      if (mounted) setState(() => _choosingCaptureMode = false);
    }
  }

  Future<void> _retryConnection() async {
    if (_retrying || !widget.session.canRetryStoredCredentials) return;
    setState(() => _retrying = true);
    await widget.session.retryStoredCredentials();
    if (!mounted) return;
    setState(() => _retrying = false);
    if (widget.session.state == SessionState.offline) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(context.l10n.moreStillUnavailable)),
      );
    }
  }

  Future<void> _showPrivacyDetails() => _showSettingsSheet<void>(
    title: (l10n) => l10n.privacyStorage,
    builder: (context) => _StorageManager(
      session: widget.session,
      offlineDocuments: widget.offlineDocuments,
      queue: widget.queue,
    ),
  );

  Future<void> _showAbout() => _showSettingsSheet<void>(
    title: (l10n) => l10n.moreAbout,
    builder: (context) => const AboutSuchiSheet(),
  );

  ListTileThemeData _rowTheme(BuildContext context) {
    final colors = SuchiColors.of(context);
    return ListTileThemeData(
      minTileHeight: 56,
      contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
      iconColor: colors.muted,
      textColor: colors.ink,
      titleTextStyle: Theme.of(context).textTheme.bodyMedium?.copyWith(
        color: colors.ink,
        fontSize: 15,
        fontWeight: FontWeight.w600,
      ),
      subtitleTextStyle: Theme.of(context).textTheme.bodySmall
          ?.copyWith(color: colors.muted, fontSize: 12),
    );
  }

  @override
  Widget build(BuildContext context) => SafeArea(
    bottom: false,
    child: ListenableBuilder(
      listenable: Listenable.merge([widget.settings, widget.session]),
      builder: (context, _) {
        final colors = SuchiColors.of(context);
        final user = widget.session.user;
        final offline = widget.session.state == SessionState.offline;
        return ListTileTheme(
          data: _rowTheme(context).copyWith(
            minTileHeight: 52,
            contentPadding: const EdgeInsets.symmetric(horizontal: 16),
          ),
          child: AdaptiveCenteredContent(
            maxWidth: kSuchiMoreMaxWidth,
            child: ListView(
              padding: const EdgeInsets.fromLTRB(20, 14, 20, 10),
              children: [
                Row(
                  crossAxisAlignment: CrossAxisAlignment.center,
                  children: [
                    const ExcludeSemantics(child: BrandMark(size: 40)),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            'Suchi Companion',
                            style: Theme.of(context).textTheme.headlineMedium,
                          ),
                          const SizedBox(height: 6),
                          Text(
                            context.l10n.moreTagline,
                            style: Theme.of(context).textTheme.bodySmall
                                ?.copyWith(color: colors.muted),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 12),
                LayoutBuilder(
                  builder: (context, constraints) {
                    final wide =
                        constraints.maxWidth >= kSuchiWideBreakpoint - 40;
                    final cardWidth = wide
                        ? ((constraints.maxWidth - 12) / 2)
                              .clamp(
                                kSuchiMoreCardMinWidth,
                                kSuchiMoreCardMaxWidth,
                              )
                              .toDouble()
                        : constraints.maxWidth;
                    return Wrap(
                      spacing: 12,
                      runSpacing: 12,
                      children: [
                        if (user != null)
                          SizedBox(
                            width: cardWidth,
                            child: SuchiCard(
                              elevated: false,
                              child: ListTile(
                                leading: CircleAvatar(
                                  backgroundColor: colors.manila,
                                  foregroundColor: colors.ink,
                                  child: Text(
                                    initialsFor(user.label),
                                    style: const TextStyle(
                                      fontSize: 14,
                                      fontWeight: FontWeight.w700,
                                    ),
                                  ),
                                ),
                                title: Text(user.instanceHost),
                                subtitle: Text(user.label),
                                trailing: const Icon(Icons.chevron_right),
                                onTap: () =>
                                    showAccountDetails(context, widget.session),
                              ),
                            ),
                          ),
                        if (offline)
                          SizedBox(
                            width: cardWidth,
                            child: SuchiCard(
                              elevated: false,
                              child: ListTile(
                                leading: const Icon(Icons.cloud_off_outlined),
                                title: Text(context.l10n.moreWorkingOffline),
                                subtitle: Text(
                                  context.l10n.moreOfflineDescription,
                                ),
                                trailing: _retrying
                                    ? const SizedBox.square(
                                        dimension: 20,
                                        child: CircularProgressIndicator(
                                          strokeWidth: 2,
                                        ),
                                      )
                                    : TextButton(
                                        onPressed:
                                            widget
                                                .session
                                                .canRetryStoredCredentials
                                            ? _retryConnection
                                            : null,
                                        child: Text(context.l10n.retry),
                                      ),
                              ),
                            ),
                          ),
                        SizedBox(
                          width: cardWidth,
                          child: SuchiCard(
                            elevated: false,
                            child: Column(
                              children: [
                                _PreferenceTile(
                                  icon: _themeIcon(widget.settings.themeMode),
                                  title: context.l10n.moreAppearance,
                                  value: _themeLabel(
                                    context,
                                    widget.settings.themeMode,
                                  ),
                                  enabled:
                                      widget.settings.loaded && !_savingTheme,
                                  onTap: _chooseTheme,
                                ),
                                Divider(
                                  height: 1,
                                  thickness: 1,
                                  color: colors.line,
                                ),
                                _PreferenceTile(
                                  icon: _viewIcon(
                                    widget.settings.documentListMode,
                                  ),
                                  title: context.l10n.moreDocumentView,
                                  value: _viewLabel(
                                    context,
                                    widget.settings.documentListMode,
                                  ),
                                  enabled:
                                      widget.settings.loaded &&
                                      !_savingDocumentListMode,
                                  onTap: _chooseDocumentView,
                                ),
                                Divider(
                                  height: 1,
                                  thickness: 1,
                                  color: colors.line,
                                ),
                                _PreferenceTile(
                                  icon: Icons.photo_camera_outlined,
                                  title: context.l10n.moreCameraMode,
                                  value:
                                      widget.settings.captureMode ==
                                          CaptureMode.scanner
                                      ? context.l10n.scanModeScanner
                                      : context.l10n.scanModePhoto,
                                  enabled:
                                      widget.settings.loaded &&
                                      !_choosingCaptureMode,
                                  onTap: _chooseCaptureMode,
                                ),
                                Divider(
                                  height: 1,
                                  thickness: 1,
                                  color: colors.line,
                                ),
                                SwitchListTile(
                                  key: const ValueKey('server-ocr-only'),
                                  contentPadding: const EdgeInsets.fromLTRB(
                                    16,
                                    0,
                                    10,
                                    0,
                                  ),
                                  title: Text(context.l10n.serverOcrOnly),
                                  secondary: const Icon(
                                    Icons.privacy_tip_outlined,
                                  ),
                                  value: widget.settings.serverOcrOnly,
                                  onChanged:
                                      widget.settings.loaded && !_savingOcr
                                      ? _setServerOcrOnly
                                      : null,
                                ),
                              ],
                            ),
                          ),
                        ),
                        SizedBox(
                          width: cardWidth,
                          child: SuchiCard(
                            elevated: false,
                            child: Column(
                              children: [
                                ListTile(
                                  leading: const Icon(
                                    Icons.drive_folder_upload_outlined,
                                  ),
                                  title: Text(context.l10n.moreWatchedFolders),
                                  subtitle: offline
                                      ? Text(
                                          context.l10n.moreRequiresConnection,
                                        )
                                      : null,
                                  trailing: const Icon(Icons.chevron_right),
                                  enabled:
                                      widget.session.state ==
                                      SessionState.signedIn,
                                  onTap:
                                      widget.session.state ==
                                          SessionState.signedIn
                                      ? widget.onOpenFolders
                                      : null,
                                ),
                                Divider(
                                  height: 1,
                                  thickness: 1,
                                  color: colors.line,
                                ),
                                ListTile(
                                  leading: const Icon(Icons.delete_outline),
                                  title: Text(context.l10n.trash),
                                  subtitle: offline
                                      ? Text(
                                          context.l10n.moreRequiresConnection,
                                        )
                                      : null,
                                  trailing: const Icon(Icons.chevron_right),
                                  onTap: offline ? null : widget.onOpenTrash,
                                ),
                                Divider(
                                  height: 1,
                                  thickness: 1,
                                  color: colors.line,
                                ),
                                ListTile(
                                  leading: const Icon(Icons.shield_outlined),
                                  title: Text(context.l10n.privacyStorage),
                                  trailing: const Icon(Icons.chevron_right),
                                  onTap: _showPrivacyDetails,
                                ),
                                Divider(
                                  height: 1,
                                  thickness: 1,
                                  color: colors.line,
                                ),
                                ListTile(
                                  leading: const Icon(Icons.info_outline),
                                  title: Text(context.l10n.moreAbout),
                                  trailing: const Icon(Icons.chevron_right),
                                  onTap: _showAbout,
                                ),
                              ],
                            ),
                          ),
                        ),
                      ],
                    );
                  },
                ),
                const SizedBox(height: 8),
                Align(
                  alignment: Alignment.centerLeft,
                  child: TextButton.icon(
                    style: TextButton.styleFrom(
                      foregroundColor: colors.danger,
                      minimumSize: const Size(48, 48),
                    ),
                    onPressed: () => _signOut(context),
                    icon: const Icon(Icons.logout),
                    label: Text(context.l10n.signOut),
                  ),
                ),
              ],
            ),
          ),
        );
      },
    ),
  );
}

final class _DeviceStorageUsage {
  const _DeviceStorageUsage({
    required this.availableBytes,
    required this.queueCount,
    required this.queueBytes,
  });

  final int availableBytes;
  final int queueCount;
  final int queueBytes;
}

class _StorageManager extends StatefulWidget {
  const _StorageManager({
    required this.session,
    required this.offlineDocuments,
    required this.queue,
  });

  final SessionController session;
  final OfflineDocumentStore offlineDocuments;
  final ScanQueueStore queue;

  @override
  State<_StorageManager> createState() => _StorageManagerState();
}

class _StorageManagerState extends State<_StorageManager> {
  late Future<_DeviceStorageUsage> _usage = _loadUsage();
  bool _removing = false;

  Future<_DeviceStorageUsage> _loadUsage() async {
    final queue = await widget.queue.storageUsage();
    final available = await widget.offlineDocuments.availableBytes();
    return _DeviceStorageUsage(
      availableBytes: available,
      queueCount: queue.itemCount,
      queueBytes: queue.byteSize,
    );
  }

  Future<void> _removeOffline({required bool otherAccounts}) async {
    if (_removing) return;
    final identity = widget.session.identity;
    if (identity == null) return;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(
          otherAccounts
              ? context.l10n.moreConfirmRemoveOther
              : context.l10n.moreConfirmRemoveAccount,
        ),
        content: Text(
          otherAccounts
              ? context.l10n.moreRemoveOtherDescription
              : context.l10n.moreRemoveAccountDescription,
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: Text(context.l10n.cancel),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: Text(context.l10n.removeCopies),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    setState(() => _removing = true);
    try {
      if (otherAccounts) {
        await widget.offlineDocuments.clearOtherAccounts(identity);
      } else {
        await widget.offlineDocuments.clearAccount(identity);
      }
      if (mounted) setState(() => _usage = _loadUsage());
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(context.l10n.removeCopiesFailed)),
        );
      }
    } finally {
      if (mounted) setState(() => _removing = false);
    }
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: widget.offlineDocuments,
    builder: (context, _) {
      final identity = widget.session.identity;
      final accountCount = widget.offlineDocuments.entriesFor(identity).length;
      final accountBytes = widget.offlineDocuments.totalBytesFor(identity);
      final totalCount = widget.offlineDocuments.totalCount;
      final totalBytes = widget.offlineDocuments.totalBytes;
      final orphanedCount = identity == null
          ? totalCount
          : widget.offlineDocuments.orphanedCountFor(identity);
      final orphanedBytes = identity == null
          ? totalBytes
          : widget.offlineDocuments.orphanedBytesFor(identity);
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(context.l10n.morePrivacyDisclosure),
          const SizedBox(height: 16),
          Text(context.l10n.moreSecureStorage),
          const SizedBox(height: 24),
          SectionLabel(context.l10n.moreCurrentAccount),
          const SizedBox(height: 8),
          Text(
            identity == null
                ? context.l10n.moreNoAccount
                : context.l10n.moreOfflineUsage(
                    accountCount,
                    _formatStorageBytes(context.l10n, accountBytes),
                  ),
            key: const ValueKey('account-storage-usage'),
          ),
          if (identity != null && accountCount > 0) ...[
            const SizedBox(height: 8),
            OutlinedButton.icon(
              key: const ValueKey('remove-account-offline'),
              onPressed: _removing
                  ? null
                  : () => _removeOffline(otherAccounts: false),
              icon: const Icon(Icons.delete_outline),
              label: Text(context.l10n.moreRemoveAccountCopies),
            ),
          ],
          const SizedBox(height: 24),
          SectionLabel(context.l10n.moreOnDevice),
          const SizedBox(height: 8),
          Text(
            context.l10n.moreOfflineUsage(
              totalCount,
              _formatStorageBytes(context.l10n, totalBytes),
            ),
            key: const ValueKey('device-offline-usage'),
          ),
          const SizedBox(height: 6),
          FutureBuilder<_DeviceStorageUsage>(
            future: _usage,
            builder: (context, snapshot) {
              final usage = snapshot.data;
              if (usage == null) {
                return Text(
                  snapshot.hasError
                      ? context.l10n.moreSpaceUnavailable
                      : context.l10n.moreCheckingSpace,
                );
              }
              return Text(
                context.l10n.moreQueueUsage(
                  usage.queueCount,
                  _formatStorageBytes(context.l10n, usage.queueBytes),
                  _formatStorageBytes(context.l10n, usage.availableBytes),
                ),
                key: const ValueKey('device-storage-usage'),
              );
            },
          ),
          if (identity != null && orphanedCount > 0) ...[
            const SizedBox(height: 8),
            Text(
              context.l10n.moreOrphanedUsage(
                orphanedCount,
                _formatStorageBytes(context.l10n, orphanedBytes),
              ),
              key: const ValueKey('orphaned-offline-usage'),
            ),
            const SizedBox(height: 8),
            OutlinedButton.icon(
              key: const ValueKey('remove-other-offline'),
              onPressed: _removing
                  ? null
                  : () => _removeOffline(otherAccounts: true),
              icon: const Icon(Icons.delete_sweep_outlined),
              label: Text(context.l10n.moreRemoveOtherCopies),
            ),
          ],
          const SizedBox(height: 8),
          Text(context.l10n.moreManageUploads),
          const SizedBox(height: 24),
          SectionLabel(context.l10n.serverOcrOnly),
          const SizedBox(height: 8),
          Text(context.l10n.moreServerOcrDescription),
        ],
      );
    },
  );
}

String _formatStorageBytes(AppLocalizations l10n, int bytes) {
  if (bytes < 1024) return l10n.moreSizeB(bytes);
  final number = NumberFormat('0.0', l10n.localeName);
  if (bytes < 1024 * 1024) return l10n.moreSizeKiB(number.format(bytes / 1024));
  if (bytes < 1024 * 1024 * 1024) {
    return l10n.moreSizeMiB(number.format(bytes / (1024 * 1024)));
  }
  return l10n.moreSizeGiB(number.format(bytes / (1024 * 1024 * 1024)));
}

class _PreferenceTile extends StatelessWidget {
  const _PreferenceTile({
    required this.icon,
    required this.title,
    required this.value,
    required this.enabled,
    required this.onTap,
  });

  final IconData icon;
  final String title;
  final String value;
  final bool enabled;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) {
      final inlineValue =
          constraints.maxWidth >= 300 &&
          MediaQuery.textScalerOf(context).scale(15) <= 20;
      return ListTile(
        leading: Icon(icon),
        title: Text(title),
        subtitle: inlineValue ? null : Text(value),
        trailing: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (inlineValue) ...[
              Text(value, style: ListTileTheme.of(context).subtitleTextStyle),
              const SizedBox(width: 8),
            ],
            const Icon(Icons.chevron_right),
          ],
        ),
        enabled: enabled,
        onTap: onTap,
      );
    },
  );
}

String _themeLabel(BuildContext context, ThemeMode mode) => switch (mode) {
  ThemeMode.system => context.l10n.moreSystem,
  ThemeMode.light => context.l10n.moreLight,
  ThemeMode.dark => context.l10n.moreDark,
};

IconData _themeIcon(ThemeMode mode) => switch (mode) {
  ThemeMode.system => Icons.brightness_auto_outlined,
  ThemeMode.light => Icons.light_mode_outlined,
  ThemeMode.dark => Icons.dark_mode_outlined,
};

String _viewLabel(BuildContext context, DocumentListMode mode) =>
    switch (mode) {
      DocumentListMode.standard => context.l10n.moreStandard,
      DocumentListMode.compact => context.l10n.moreCompact,
      DocumentListMode.detailed => context.l10n.moreDetailed,
    };

IconData _viewIcon(DocumentListMode mode) => switch (mode) {
  DocumentListMode.standard => Icons.view_agenda_outlined,
  DocumentListMode.compact => Icons.view_list_outlined,
  DocumentListMode.detailed => Icons.view_day_outlined,
};
