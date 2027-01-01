import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';

import '../api/api_error.dart';
import '../api/api_models.dart';
import '../api/suchi_client.dart';
import '../auth/account_identity.dart';
import '../auth/session_controller.dart';
import '../l10n/l10n.dart';
import '../more/app_settings_controller.dart';
import '../share/share_import_controller.dart';
import '../theme/suchi_theme.dart';
import '../widgets/adaptive_layout.dart';
import '../widgets/suchi_widgets.dart';
import 'scan_capture_controller.dart';
import 'scan_database.dart';
import 'scan_queue_store.dart';
import 'scanner_bridge.dart';
import 'upload_coordinator.dart';

class ScanQueueScreen extends StatefulWidget {
  const ScanQueueScreen({
    required this.queue,
    required this.capture,
    required this.uploads,
    required this.session,
    required this.shareImport,
    required this.settings,
    required this.onScan,
    required this.onOpenDocument,
    super.key,
  });

  final ScanQueueStore queue;
  final ScanCaptureController capture;
  final UploadCoordinator uploads;
  final SessionController session;
  final ShareImportController shareImport;
  final AppSettingsController settings;
  final VoidCallback onScan;
  final ValueChanged<int> onOpenDocument;

  @override
  State<ScanQueueScreen> createState() => _ScanQueueScreenState();
}

class _ScanQueueScreenState extends State<ScanQueueScreen> {
  VoidCallback? _concealPicker;

  @override
  void didUpdateWidget(covariant ScanQueueScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.session != widget.session) _concealPicker?.call();
  }

  @override
  void dispose() {
    _concealPicker?.call();
    super.dispose();
  }

  Widget _importAction({
    required String source,
    required String label,
    required IconData icon,
    required bool compact,
  }) {
    final onPressed =
        widget.session.identity != null && !widget.shareImport.isPicking
        ? () => widget.shareImport.pick(source)
        : null;
    final style = TextButton.styleFrom(
      padding: const EdgeInsets.symmetric(horizontal: 6),
      minimumSize: const Size(48, 48),
    );
    return Tooltip(
      message: context.l10n.scanImportFrom(label),
      child: compact
          ? TextButton(onPressed: onPressed, style: style, child: Text(label))
          : TextButton.icon(
              onPressed: onPressed,
              style: style,
              icon: Icon(icon, size: 20),
              label: Text(label),
            ),
    );
  }

  Future<void> _openUpload(ScanUpload upload) async {
    final session = widget.session;
    final client = session.client;
    final identity = session.identity;
    bool sameAccount() =>
        mounted &&
        identical(widget.session, session) &&
        session.state == SessionState.signedIn &&
        identical(session.client, client) &&
        session.identity == identity;
    if (client == null ||
        identity == null ||
        !sameAccount() ||
        !_canOpenUpload(upload, session)) {
      return;
    }
    if (!upload.split) {
      widget.onOpenDocument(upload.serverDocumentId!);
      return;
    }
    final ids = _splitIds(upload);
    if (ids != null && ids.length == 1) {
      widget.onOpenDocument(ids.single);
      return;
    }
    if (_concealPicker != null) return;
    ModalRoute<int>? ownedRoute;
    var invalidated = false;
    void conceal() {
      invalidated = true;
      scheduleMicrotask(() {
        final route = ownedRoute;
        if (route != null && route.isActive) {
          route.navigator?.removeRoute(route);
        }
      });
    }

    void accountChanged() {
      if (!sameAccount()) conceal();
    }

    _concealPicker = conceal;
    session.addListener(accountChanged);
    try {
      final selected = await showModalBottomSheet<int>(
        context: context,
        isScrollControlled: true,
        useSafeArea: true,
        backgroundColor: SuchiColors.of(context).paper,
        sheetAnimationStyle: SuchiMotion.sheetStyle(context),
        clipBehavior: Clip.antiAlias,
        builder: (context) {
          ownedRoute = ModalRoute.of<int>(context);
          return ListenableBuilder(
            listenable: session,
            builder: (context, _) {
              if (invalidated || !sameAccount()) {
                conceal();
                return const SizedBox.shrink();
              }
              return AdaptiveSheetContent(
                padding: EdgeInsets.zero,
                includeKeyboardInset: false,
                child: _SplitDocumentsPicker(
                  client: client,
                  originId: upload.splitOriginId,
                  ids: ids,
                  isCurrent: () => !invalidated && sameAccount(),
                ),
              );
            },
          );
        },
      );
      if (selected != null &&
          !invalidated &&
          sameAccount() &&
          ids != null &&
          ids.contains(selected)) {
        widget.onOpenDocument(selected);
      }
    } finally {
      session.removeListener(accountChanged);
      if (identical(_concealPicker, conceal)) _concealPicker = null;
    }
  }

  @override
  Widget build(BuildContext context) {
    final queue = widget.queue;
    final capture = widget.capture;
    final uploads = widget.uploads;
    final session = widget.session;
    final shareImport = widget.shareImport;
    final onScan = widget.onScan;
    return SafeArea(
      bottom: false,
      child: StreamBuilder<List<ScanUpload>>(
        stream: queue.watchUploads(),
        initialData: const [],
        builder: (context, snapshot) {
          return ListenableBuilder(
            listenable: Listenable.merge([
              capture,
              uploads,
              shareImport,
              session,
              widget.settings,
            ]),
            builder: (context, _) {
              final l10n = context.l10n;
              final identity = session.identity;
              final items = visibleQueueUploads(
                snapshot.data ?? const [],
                identity,
              );
              final compactImportActions =
                  MediaQuery.textScalerOf(context).scale(1) >= 1.6;
              return CustomScrollView(
                slivers: [
                  SliverToBoxAdapter(
                    child: Padding(
                      padding: const EdgeInsets.fromLTRB(18, 14, 18, 10),
                      child: Wrap(
                        alignment: WrapAlignment.spaceBetween,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        children: [
                          Text(
                            l10n.scan,
                            style: Theme.of(context).textTheme.headlineMedium,
                          ),
                          Wrap(
                            children: [
                              _importAction(
                                source: 'files',
                                label: l10n.scanFiles,
                                icon: Icons.folder_open_outlined,
                                compact: compactImportActions,
                              ),
                              _importAction(
                                source: 'photos',
                                label: l10n.scanPhotos,
                                icon: Icons.photo_library_outlined,
                                compact: compactImportActions,
                              ),
                            ],
                          ),
                        ],
                      ),
                    ),
                  ),
                  SliverPadding(
                    padding: const EdgeInsets.fromLTRB(17, 0, 17, 16),
                    sliver: SliverToBoxAdapter(
                      child: _CaptureHero(
                        capture: capture,
                        settings: widget.settings,
                        onScan: onScan,
                      ),
                    ),
                  ),
                  if (shareImport.error != null ||
                      (shareImport.lastSummary?.rejected ?? 0) > 0 ||
                      (shareImport.lastSummary?.failed ?? 0) > 0)
                    SliverPadding(
                      padding: const EdgeInsets.fromLTRB(17, 0, 17, 13),
                      sliver: SliverToBoxAdapter(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            InlineError(
                              message: l10n.importIssue(shareImport),
                              onRetry: shareImport.processPending,
                            ),
                            Align(
                              alignment: Alignment.centerRight,
                              child: TextButton(
                                onPressed: shareImport.dismissResult,
                                style: TextButton.styleFrom(
                                  minimumSize: const Size(48, 48),
                                ),
                                child: Text(l10n.dismiss),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  SliverPadding(
                    padding: const EdgeInsets.fromLTRB(19, 0, 19, 9),
                    sliver: SliverToBoxAdapter(
                      child: Row(
                        children: [
                          Expanded(
                            child: Text(
                              l10n.scanUploads,
                              style: Theme.of(context).textTheme.titleMedium,
                            ),
                          ),
                          Text(
                            l10n.scanItemCount(items.length),
                            style: Theme.of(context).textTheme.bodySmall,
                          ),
                        ],
                      ),
                    ),
                  ),
                  if (items.isEmpty)
                    SliverPadding(
                      padding: const EdgeInsets.fromLTRB(19, 8, 19, 28),
                      sliver: SliverToBoxAdapter(
                        child: Text(
                          l10n.scanEmpty,
                          style: Theme.of(context).textTheme.bodyMedium
                              ?.copyWith(color: SuchiColors.of(context).muted),
                        ),
                      ),
                    )
                  else
                    SliverPadding(
                      padding: const EdgeInsets.fromLTRB(17, 0, 17, 28),
                      sliver: DecoratedSliver(
                        decoration: BoxDecoration(
                          color: SuchiColors.of(context).surface,
                          borderRadius: BorderRadius.circular(16),
                          border: Border.all(
                            color: SuchiColors.of(context).line,
                          ),
                        ),
                        sliver: SliverList(
                          delegate: SliverChildBuilderDelegate(
                            (context, index) {
                              if (index.isOdd) return const Divider();
                              final upload = items[index ~/ 2];
                              return Material(
                                key: ValueKey(upload.id),
                                type: MaterialType.transparency,
                                child: _QueueRow(
                                  onOpen: () => _openUpload(upload),
                                  upload: upload,
                                  queue: queue,
                                  uploads: uploads,
                                  session: session,
                                ),
                              );
                            },
                            childCount: items.length * 2 - 1,
                            findChildIndexCallback: (key) {
                              final index = items.indexWhere(
                                (item) => item.id == (key as ValueKey).value,
                              );
                              return index < 0 ? null : index * 2;
                            },
                          ),
                        ),
                      ),
                    ),
                ],
              );
            },
          );
        },
      ),
    );
  }
}

bool _canOpenUpload(ScanUpload upload, SessionController session) {
  final identity = session.identity;
  return session.state == SessionState.signedIn &&
      identity != null &&
      queueUploadBelongsToIdentity(upload, identity) &&
      const {
        'processingServer',
        'filed',
        'duplicate',
        'processingFailed',
      }.contains(upload.state) &&
      (upload.split || (upload.serverDocumentId ?? 0) > 0);
}

Set<int>? _splitIds(ScanUpload upload) {
  try {
    final decoded = jsonDecode(upload.splitDocumentIds ?? '');
    if (decoded is! List || decoded.isEmpty) return null;
    final ids = <int>{};
    for (final value in decoded) {
      if (value is! int ||
          value <= 0 ||
          value == upload.splitOriginId ||
          value == upload.serverDocumentId) {
        return null;
      }
      ids.add(value);
    }
    return ids;
  } on FormatException {
    return null;
  }
}

class _SplitDocumentsPicker extends StatefulWidget {
  const _SplitDocumentsPicker({
    required this.client,
    required this.originId,
    required this.ids,
    required this.isCurrent,
  });

  final SuchiClient client;
  final int? originId;
  final Set<int>? ids;
  final bool Function() isCurrent;

  @override
  State<_SplitDocumentsPicker> createState() => _SplitDocumentsPickerState();
}

class _SplitDocumentsPickerState extends State<_SplitDocumentsPicker> {
  List<DocumentSummary> _documents = const [];
  Object? _error;
  bool _loading = false;
  bool _loaded = false;

  bool get _identified => widget.ids != null && (widget.originId ?? 0) > 0;

  @override
  void initState() {
    super.initState();
    if (_identified) _load();
  }

  Future<void> _load() async {
    if (_loading || !widget.isCurrent()) return;
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final results = await widget.client.splitDocuments(widget.originId!);
      if (!mounted || !widget.isCurrent()) return;
      final byId = <int, DocumentSummary>{
        for (final document in results)
          if (widget.ids!.contains(document.id)) document.id: document,
      };
      final documents = byId.values.toList()
        ..sort((a, b) {
          if (a.splitIndex == null && b.splitIndex != null) return 1;
          if (a.splitIndex != null && b.splitIndex == null) return -1;
          final part = (a.splitIndex ?? 0).compareTo(b.splitIndex ?? 0);
          return part != 0 ? part : a.id.compareTo(b.id);
        });
      setState(() {
        _documents = documents;
        _loaded = true;
      });
    } catch (error) {
      if (mounted && widget.isCurrent()) setState(() => _error = error);
    } finally {
      if (mounted && widget.isCurrent()) setState(() => _loading = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final colors = SuchiColors.of(context);
    final l10n = context.l10n;
    return LayoutBuilder(
      builder: (context, constraints) => ConstrainedBox(
        constraints: BoxConstraints(maxHeight: constraints.maxHeight * 0.85),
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
                        l10n.scanSplitTitle,
                        style: Theme.of(context).textTheme.titleLarge,
                      ),
                    ),
                    TextButton(
                      style: TextButton.styleFrom(
                        minimumSize: const Size(48, 48),
                      ),
                      onPressed: () => Navigator.pop(context),
                      child: Text(l10n.close),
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
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      if (!_identified)
                        Text(l10n.scanSplitUnidentified)
                      else ...[
                        if (_error case final error?)
                          InlineError(
                            message: error is ApiException
                                ? l10n.apiMessage(error)
                                : l10n.scanSplitFailed,
                            requestId: error is ApiException
                                ? error.requestId
                                : null,
                            onRetry: _loading ? null : _load,
                          ),
                        if (_loading && !_loaded)
                          Semantics(
                            label: l10n.scanSplitLoading,
                            child: ExcludeSemantics(
                              child: Column(
                                children: [
                                  for (var i = 0; i < 3; i++)
                                    Padding(
                                      padding: const EdgeInsets.symmetric(
                                        vertical: 8,
                                      ),
                                      child: Row(
                                        children: [
                                          Container(
                                            width: 40,
                                            height: 44,
                                            decoration: BoxDecoration(
                                              color: colors.manila,
                                              borderRadius:
                                                  BorderRadius.circular(7),
                                            ),
                                          ),
                                          const SizedBox(width: 12),
                                          Expanded(
                                            child: Container(
                                              height: 14,
                                              color: colors.surface2,
                                            ),
                                          ),
                                        ],
                                      ),
                                    ),
                                ],
                              ),
                            ),
                          ),
                        if (_loaded && _documents.isEmpty)
                          Text(l10n.scanSplitUnavailable),
                        if (_documents.isNotEmpty &&
                            _documents.length < widget.ids!.length)
                          Padding(
                            padding: const EdgeInsets.only(bottom: 12),
                            child: Text(l10n.scanSplitIncomplete),
                          ),
                        for (final (index, document) in _documents.indexed)
                          ListTile(
                            contentPadding: EdgeInsets.zero,
                            minVerticalPadding: 12,
                            minTileHeight: 56,
                            leading: Container(
                              width: 40,
                              height: 44,
                              decoration: BoxDecoration(
                                color: colors.manila,
                                borderRadius: BorderRadius.circular(7),
                              ),
                              child: Icon(
                                document.isSensitive
                                    ? Icons.lock_outline
                                    : Icons.insert_drive_file_outlined,
                              ),
                            ),
                            title: Text(document.title),
                            subtitle: Text(
                              [
                                l10n.scanSplitPart(
                                  (document.splitIndex ?? index) + 1,
                                ),
                                if (document.jdCategoryName
                                        ?.trim()
                                        .isNotEmpty ??
                                    false)
                                  document.jdCategoryName!.trim(),
                              ].join(' · '),
                            ),
                            trailing: const Icon(Icons.chevron_right),
                            onTap: () {
                              if (widget.isCurrent()) {
                                Navigator.pop(context, document.id);
                              }
                            },
                          ),
                        if (_loaded)
                          TextButton.icon(
                            onPressed: _loading ? null : _load,
                            icon: _loading
                                ? const SizedBox.square(
                                    dimension: 16,
                                    child: CircularProgressIndicator(
                                      strokeWidth: 2,
                                    ),
                                  )
                                : const Icon(Icons.refresh),
                            label: Text(
                              _loading ? l10n.scanRefreshing : l10n.refresh,
                            ),
                          ),
                      ],
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _CaptureHero extends StatelessWidget {
  const _CaptureHero({
    required this.capture,
    required this.settings,
    required this.onScan,
  });

  final ScanCaptureController capture;
  final AppSettingsController settings;
  final VoidCallback onScan;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final photo = settings.captureMode == CaptureMode.photo;
    final title = switch (capture.state) {
      ScanCaptureState.capturing =>
        photo ? l10n.scanOpeningCamera : l10n.scanOpeningScanner,
      ScanCaptureState.processingPages => l10n.scanReadingPages,
      ScanCaptureState.composingPdf => l10n.scanComposingDocument,
      ScanCaptureState.staging => l10n.scanProtectingCapture,
      ScanCaptureState.complete => l10n.scanQueuedCapture,
      ScanCaptureState.failed => l10n.scanCaptureNeedsAttention,
      ScanCaptureState.idle =>
        photo ? l10n.scanReadyForPhoto : l10n.scanReadyToScan,
    };
    final message = switch (capture.state) {
      ScanCaptureState.capturing => l10n.scanCaptureHint,
      ScanCaptureState.processingPages => l10n.scanReadingPagesHint,
      ScanCaptureState.composingPdf => l10n.scanComposingDocumentHint,
      ScanCaptureState.staging => l10n.scanProtectingCaptureHint,
      ScanCaptureState.complete => switch (capture.warning) {
        CaptureWarning.cleanup => l10n.scanCleanupWarning,
        CaptureWarning.recoveredCleanup => l10n.scanRecoverCleanupWarning,
        null => l10n.scanQueuedCaptureHint,
      },
      ScanCaptureState.failed => l10n.captureFailure(
        capture.errorCode,
        photo: photo,
      ),
      ScanCaptureState.idle =>
        photo ? l10n.scanPhotoHint : l10n.scanScannerHint,
    };
    const cameraForeground = Color(0xFFA8B0B4);
    return Container(
      padding: const EdgeInsets.all(20),
      decoration: BoxDecoration(
        color: SuchiColors.of(context).camera,
        borderRadius: BorderRadius.circular(21),
        boxShadow: const [
          BoxShadow(
            color: Color(0x2E0F1519),
            blurRadius: 26,
            offset: Offset(0, 12),
          ),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            title,
            style: Theme.of(context).textTheme.headlineSmall
                ?.copyWith(color: Colors.white, fontSize: 25),
          ),
          const SizedBox(height: 6),
          Text(
            message,
            style: Theme.of(context).textTheme.bodySmall
                ?.copyWith(color: cameraForeground),
          ),
          const SizedBox(height: 20),
          if (capture.isBusy)
            const LinearProgressIndicator()
          else if (capture.state == ScanCaptureState.failed)
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                if (!capture.hasPendingCapture || capture.canRetryPending)
                  FilledButton(
                    onPressed: capture.hasPendingCapture
                        ? capture.retryPending
                        : onScan,
                    child: Text(l10n.retry),
                  ),
                if (capture.hasPendingCapture)
                  TextButton(
                    style: TextButton.styleFrom(
                      foregroundColor: cameraForeground,
                    ),
                    onPressed: capture.discardPending,
                    child: Text(l10n.scanDiscardCapture),
                  ),
                if (capture.canOpenSettings)
                  TextButton(
                    style: TextButton.styleFrom(
                      foregroundColor: cameraForeground,
                    ),
                    onPressed: () async {
                      try {
                        await capture.openSettings();
                      } on ScannerFailure {
                        if (!context.mounted) return;
                        ScaffoldMessenger.of(context).showSnackBar(
                          SnackBar(
                            content: Text(context.l10n.scanSettingsUnavailable),
                          ),
                        );
                      }
                    },
                    child: Text(l10n.scanOpenSettings),
                  ),
              ],
            )
          else
            FilledButton.icon(
              onPressed: settings.loaded ? onScan : null,
              icon: Icon(
                photo
                    ? Icons.photo_camera_outlined
                    : Icons.document_scanner_outlined,
              ),
              label: Text(
                photo
                    ? l10n.scanTakePhoto
                    : capture.state == ScanCaptureState.complete
                    ? l10n.scanAnotherDocument
                    : l10n.scanStartDocument,
              ),
            ),
          const SizedBox(height: 12),
          Text(
            l10n.scanSwitchModesHint,
            style: Theme.of(context).textTheme.bodySmall
                ?.copyWith(color: cameraForeground),
          ),
        ],
      ),
    );
  }
}

class _QueueRow extends StatefulWidget {
  const _QueueRow({
    required this.upload,
    required this.queue,
    required this.uploads,
    required this.session,
    required this.onOpen,
  });

  final ScanUpload upload;
  final ScanQueueStore queue;
  final UploadCoordinator uploads;
  final SessionController session;
  final VoidCallback onOpen;

  @override
  State<_QueueRow> createState() => _QueueRowState();
}

class _QueueRowState extends State<_QueueRow> {
  bool _acting = false;

  AccountIdentity? get _identity => widget.session.identity;

  Future<void> _assign() async {
    final identity = _identity;
    if (identity == null) return;
    await _act(() async {
      await widget.queue.assign(widget.upload.id, identity: identity);
      await widget.uploads.processNow();
    });
  }

  Future<void> _retry() => _act(() => widget.uploads.retry(widget.upload.id));

  Future<void> _restage() => _act(() async {
    await widget.uploads.restageConflict(widget.upload.id);
  });

  Future<void> _discard() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) {
        final l10n = context.l10n;
        return AlertDialog(
          scrollable: true,
          title: Text(l10n.scanDiscardTitle),
          content: Text(l10n.scanDiscardBody),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: Text(l10n.cancel),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(context, true),
              child: Text(l10n.scanDiscard),
            ),
          ],
        );
      },
    );
    if (confirmed != true || !mounted) return;
    await _act(() => widget.queue.removeUpload(widget.upload.id));
  }

  Future<void> _act(Future<void> Function() action) async {
    if (_acting) return;
    setState(() => _acting = true);
    try {
      await action();
    } on QueueStageException catch (error) {
      if (!mounted) return;
      final l10n = context.l10n;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            l10n.stageFailure(error.code) ?? l10n.scanQueueActionFailed,
          ),
        ),
      );
    } finally {
      if (mounted) setState(() => _acting = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final upload = widget.upload;
    final identity = _identity;
    final belongsHere =
        identity != null && queueUploadBelongsToIdentity(upload, identity);
    final status = _status(upload, belongsHere: belongsHere);
    final canOpen = !_acting && _canOpenUpload(upload, widget.session);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Semantics(
          button: canOpen,
          child: InkWell(
            onTap: canOpen
                ? () {
                    if (!_acting &&
                        _canOpenUpload(widget.upload, widget.session)) {
                      widget.onOpen();
                    }
                  }
                : null,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 11),
              child: Row(
                children: [
                  Container(
                    width: 39,
                    height: 44,
                    decoration: BoxDecoration(
                      color: SuchiColors.of(context).manila,
                      borderRadius: BorderRadius.circular(7),
                    ),
                    child: Icon(switch (upload.source) {
                      'camera' => Icons.document_scanner_outlined,
                      'folder' => Icons.folder_outlined,
                      _ => Icons.ios_share_outlined,
                    }, size: 20),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          upload.filename,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: Theme.of(context).textTheme.titleMedium
                              ?.copyWith(fontSize: 15),
                        ),
                        const SizedBox(height: 3),
                        Text(
                          status.label,
                          style: TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.w600,
                            color: status.color,
                          ),
                        ),
                        Text(
                          status.message,
                          style: Theme.of(context).textTheme.bodySmall
                              ?.copyWith(fontSize: 12),
                        ),
                      ],
                    ),
                  ),
                  if (_acting) ...[
                    const SizedBox(width: 8),
                    const SizedBox.square(
                      dimension: 18,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    ),
                  ] else if (canOpen) ...[
                    const SizedBox(width: 8),
                    const Icon(Icons.chevron_right),
                  ],
                ],
              ),
            ),
          ),
        ),
        if (!_acting)
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12),
            child: _actions(upload, belongsHere),
          ),
      ],
    );
  }

  Widget _actions(ScanUpload upload, bool belongsHere) {
    final l10n = context.l10n;
    if (upload.state == 'unassigned') {
      return Wrap(
        spacing: 4,
        children: [
          TextButton(onPressed: _assign, child: Text(l10n.scanUploadHere)),
          TextButton(onPressed: _discard, child: Text(l10n.scanDiscard)),
        ],
      );
    }
    if (!belongsHere) return const SizedBox.shrink();
    if (upload.state == 'uploadFailed') {
      return Wrap(
        spacing: 4,
        children: [
          if (upload.lastErrorCode == 'idempotency_conflict')
            TextButton(onPressed: _restage, child: Text(l10n.scanStageAgain))
          else
            TextButton(onPressed: _retry, child: Text(l10n.retry)),
          TextButton(onPressed: _discard, child: Text(l10n.scanDiscard)),
        ],
      );
    }
    if (upload.state == 'processingFailed') {
      return TextButton(onPressed: _retry, child: Text(l10n.scanCheckAgain));
    }
    return const SizedBox.shrink();
  }

  _QueueStatus _status(ScanUpload upload, {required bool belongsHere}) {
    final colors = SuchiColors.of(context);
    final l10n = context.l10n;
    if (!belongsHere && upload.state != 'unassigned') {
      return _QueueStatus(
        l10n.scanOtherAccount,
        l10n.scanOtherAccountHint,
        colors.warning,
      );
    }
    final failure = l10n.uploadFailure(upload);
    return switch (upload.state) {
      'unassigned' => _QueueStatus(
        l10n.scanChooseAccount,
        l10n.scanChooseAccountHint,
        colors.warning,
      ),
      'queued' => _QueueStatus(
        failure == null ? l10n.queued : l10n.scanWaitingToRetry,
        failure ?? l10n.scanQueuedHint,
        colors.muted,
      ),
      'uploading' => _QueueStatus(
        l10n.scanSending,
        l10n.scanBytesSent(upload.bytesSent, upload.byteSize),
        colors.accent,
      ),
      'processingServer' => switch (widget.uploads.processingFor(upload)) {
        UploadProcessing.reading => _QueueStatus(
          l10n.reading,
          l10n.scanReadingHint,
          colors.accent,
        ),
        UploadProcessing.classifying => _QueueStatus(
          l10n.classifying,
          l10n.scanClassifyingHint,
          colors.accent,
        ),
        UploadProcessing.waiting => _QueueStatus(
          l10n.scanWaitingForServer,
          l10n.scanProcessingWaitHint,
          colors.muted,
        ),
        UploadProcessing.paused => _QueueStatus(
          l10n.processingPaused,
          l10n.scanProcessingPausedHint,
          colors.warning,
        ),
        null when failure != null => _QueueStatus(
          l10n.scanWaitingToCheck,
          l10n.scanUploadedWithError(failure),
          colors.muted,
        ),
        null => _QueueStatus(
          l10n.processing,
          l10n.scanProcessingHint,
          colors.accent,
        ),
      },
      'filed' => _QueueStatus(
        l10n.filed,
        upload.restored
            ? l10n.scanFiledByRestoring
            : l10n.scanFiledSuccessfully,
        colors.success,
      ),
      'duplicate' => _QueueStatus(
        l10n.duplicate,
        l10n.scanDuplicateHint,
        colors.success,
      ),
      'uploadFailed' => _QueueStatus(
        l10n.needsAttention,
        failure ?? l10n.scanUploadFailed,
        colors.warning,
      ),
      'processingFailed' => _QueueStatus(
        l10n.needsAttention,
        failure ?? l10n.scanProcessingFailed,
        colors.warning,
      ),
      _ => _QueueStatus(l10n.scanUnknown, l10n.scanUnknownHint, colors.danger),
    };
  }
}

final class _QueueStatus {
  const _QueueStatus(this.label, this.message, this.color);

  final String label;
  final String message;
  final Color color;
}

extension _ScanMessages on AppLocalizations {
  String importIssue(ShareImportController importer) =>
      switch (importer.error) {
        ShareImportError.unavailable => scanShareUnavailable,
        ShareImportError.pickerBusy => scanSharePickerBusy,
        ShareImportError.pickerFailed => scanSharePickerFailed,
        ShareImportError.selectionTooLarge => scanShareSelectionTooLarge,
        ShareImportError.storageFull => storageFull,
        ShareImportError.failed => scanShareImportFailed,
        null => scanImportSummary(
          importer.lastSummary!.failed,
          importer.lastSummary!.rejected,
        ),
      };

  String captureFailure(String? code, {required bool photo}) => switch (code) {
    'scan_unavailable' when photo => scanPhotoUnavailable,
    'capture_recovery_failed' => scanCaptureRecoveryFailed,
    'capture_read_failed' => scanCaptureReadFailed,
    'capture_prepare_failed' => scanCapturePrepareFailed,
    'capture_restore_failed' => scanCaptureRestoreFailed,
    'scan_storage_failed' => scanStorageFailed,
    'scan_prepare_failed' => scanPrepareFailed,
    'scan_store_failed' => scanStoreFailed,
    'scan_unavailable' => scanUnavailable,
    'bad_capture_mode' => scanBadCaptureMode,
    'scan_busy' => scanBusy,
    'storage_unavailable' => scanStorageUnavailable,
    'camera_denied' => scanCameraDenied,
    'camera_permission_denied' => scanCameraPermissionDenied,
    'ocr_busy' => scanOcrBusy,
    'bad_page_path' => scanBadPagePath,
    'bad_capture_paths' => scanBadCapturePaths,
    'capture_cleanup_failed' => scanCaptureCleanupFailed,
    'capture_too_large' => scanCaptureTooLarge,
    'scan_failed' => scanFailed,
    'capture_failed' => scanCaptureFailed,
    'invalid_native_result' => scanInvalidNativeResult,
    'camera_unavailable' => scanCameraUnavailable,
    'scan_temporarily_unavailable' => scanTemporarilyUnavailable,
    'settings_unavailable' => scanSettingsUnavailable,
    _ => stageFailure(code) ?? scanCaptureFailedHint,
  };

  String? stageFailure(String? code) => switch (code) {
    'storage_full' => storageFull,
    'bad_share_receipt' => scanQueueBadShareReceipt,
    'share_already_staged' => scanQueueShareAlreadyStaged,
    'capture_already_staged' => scanQueueCaptureAlreadyStaged,
    'bad_queue_id' => scanQueueBadQueueId,
    'queue_id_conflict' => scanQueueIdConflict,
    'empty_payload' => scanQueueEmptyPayload,
    'payload_changed' => scanQueuePayloadChanged,
    'mime_mismatch' => scanQueueMimeMismatch,
    'storage_failed' => scanQueueStorageFailed,
    'ocr_changed' => scanQueueOcrChanged,
    'cannot_restage' => scanQueueCannotRestage,
    'bad_identity' => scanQueueBadIdentity,
    'not_unassigned' => scanQueueNotUnassigned,
    'unsupported_mime' => scanQueueUnsupportedMime,
    'bad_filename' => scanQueueBadFilename,
    'payload_too_large' => payloadLimit,
    'bad_metadata' => scanQueueBadMetadata,
    'bad_capture_receipt' => scanQueueBadCaptureReceipt,
    'bad_device_content' => scanQueueBadDeviceContent,
    'bad_storage_path' => scanQueueBadStoragePath,
    'bad_source_file' => scanQueueBadSourceFile,
    'signed_out' => scanRetrySignedOut,
    _ => null,
  };

  // Old rows can contain a previous app's wording. Resolve known codes here,
  // retaining verbatim server detail for task failures and unfamiliar codes.
  String? uploadFailure(ScanUpload upload) {
    final detail = upload.lastErrorMessage;
    return switch (upload.lastErrorCode) {
      null => detail,
      'payload_missing_or_changed' => scanPayloadMissing,
      'unexpected_upload_failure' => scanUploadInterrupted,
      'missing_server_document' => scanMissingServerDocument,
      'server_processing_failed' => detail ?? scanServerProcessingFailed,
      'split_processing_failed' => detail ?? scanSplitProcessingFailed,
      'split_documents_missing' => scanSplitMissing,
      'unexpected_processing_failure' => scanStatusInterrupted,
      'unauthorized' => scanUnauthorized,
      'pairing_certificate' => apiPairingCertificate,
      'rate_limited' => detail ?? apiRateLimited,
      'conflict' || 'idempotency_conflict' => scanKeyConflict,
      'network' || 'timeout' => apiNetwork,
      'forbidden' => apiForbidden,
      'redirect' => apiRedirect,
      'malformedResponse' => apiMalformed,
      'server' => detail ?? apiServer,
      'too_large' || 'payload_too_large' => apiTooLarge,
      'invalid_local_upload' => scanInvalidUpload,
      final code => stageFailure(code) ?? detail ?? scanUploadFailed,
    };
  }
}
