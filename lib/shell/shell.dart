import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../api/api_models.dart';
import '../api/suchi_client.dart';
import '../app/app_services.dart';
import '../app/display_environment.dart';
import '../approvals/approvals_controller.dart';
import '../approvals/approvals_screen.dart';
import '../auth/account_identity.dart';
import '../auth/session_controller.dart';
import '../detail/document_detail_screen.dart';
import '../detail/document_text_screen.dart';
import '../documents/document_list_mode.dart';
import '../documents/documents_screen.dart';
import '../documents/jd_category_store.dart';
import '../folders/folders_screen.dart';
import '../inbox/inbox_screen.dart';
import '../l10n/l10n.dart';
import '../more/more_screen.dart';
import '../offline/offline_document_store.dart';
import '../scan/capture_mode_picker.dart';
import '../scan/scan_database.dart';
import '../scan/scan_queue_screen.dart';
import '../scan/scan_queue_store.dart';
import '../scan/scanner_bridge.dart';
import '../scan/upload_coordinator.dart';
import '../search/saved_views.dart';
import '../search/search_screen.dart';
import '../share/share_import_controller.dart';
import '../theme/suchi_theme.dart';
import '../trash/trash_screen.dart';
import '../widgets/adaptive_layout.dart';

class SuchiShell extends StatefulWidget {
  const SuchiShell({required this.services, super.key});

  final AppServices services;

  @override
  State<SuchiShell> createState() => _SuchiShellState();
}

class _SuchiShellState extends State<SuchiShell> {
  SuchiClient? get _client => widget.services.session.client;
  JdCategoryStore? _categories;
  SuchiClient? _categoryClient;
  late final SavedViewController _savedViews;
  late final ApprovalsController _approvals;
  int _selected = 0;
  bool _startupInboxPending = true;
  int _searchFocusSerial = 0;
  int? _searchFocusRequest;
  SavedView? _savedView;
  final _searchNavigatorKey = GlobalKey<NavigatorState>();
  bool _approvalsRouteOpen = false;
  bool _choosingCaptureMode = false;
  int _readerRevision = 0;
  late DocumentListMode _listMode;
  final _queueRows = ValueNotifier<List<ScanUpload>>(const []);
  final _queueUnavailable = ValueNotifier<bool>(false);
  late final StreamSubscription<List<ScanUpload>> _queueSubscription;
  AccountIdentity? _observedIdentity;
  Map<String, String>? _previousQueueStates;
  final _documentNavigatorKey = GlobalKey<NavigatorState>();
  final _workspaceKey = GlobalKey(debugLabel: 'document-workspace');
  bool _documentOpen = false;
  int _documentRouteSerial = 0;

  @override
  void initState() {
    super.initState();
    _listMode = widget.services.settings.documentListMode;
    widget.services.settings.addListener(_settingsChanged);
    _updateClient();
    if (_client == null) _startupInboxPending = false;
    _savedViews = SavedViewController(session: widget.services.session);
    _approvals = ApprovalsController(session: widget.services.session);
    _syncIdentity();
    widget.services.session.addListener(_sessionChanged);
    _queueSubscription = widget.services.queue.watchUploads().listen(
      _queueChanged,
      onError: (Object error, StackTrace stack) {
        if (mounted) _queueUnavailable.value = true;
      },
    );
  }

  @override
  void dispose() {
    widget.services.settings.removeListener(_settingsChanged);
    widget.services.session.removeListener(_sessionChanged);
    unawaited(_queueSubscription.cancel());
    _queueRows.dispose();
    _queueUnavailable.dispose();
    _categories?.dispose();
    _savedViews.dispose();
    _approvals.dispose();
    super.dispose();
  }

  void _settingsChanged() {
    final mode = widget.services.settings.documentListMode;
    if (_listMode != mode) setState(() => _listMode = mode);
  }

  void _updateClient() {
    final client = _client;
    if (client == _categoryClient) return;
    _categories?.dispose();
    _categoryClient = client;
    _categories = client == null
        ? null
        : JdCategoryStore(
            client: client,
            onUnauthorized: widget.services.session.expire,
          );
    _categories?.load();
  }

  void _sessionChanged() {
    final clientChanged = _categoryClient != _client;
    if (clientChanged) _updateClient();
    _syncIdentity();
    if (clientChanged && mounted) setState(() {});
  }

  AccountIdentity? get _currentIdentity => widget.services.session.identity;

  void _syncIdentity() {
    final identity = _currentIdentity;
    if (_observedIdentity == identity) return;
    final previous = _observedIdentity;
    _observedIdentity = identity;
    _previousQueueStates = null;
    if (previous != null) {
      _startupInboxPending = false;
      _clearDocumentDetail();
      if (mounted) setState(() => _savedView = null);
    }
  }

  void _queueChanged(List<ScanUpload> rows) {
    if (!mounted) return;
    _syncIdentity();
    final identity = _currentIdentity;
    final states = <String, String>{};
    var completed = false;
    if (identity != null) {
      for (final row in visibleQueueUploads(rows, identity)) {
        if (!queueUploadBelongsToIdentity(row, identity)) continue;
        states[row.id] = row.state;
        final previous = _previousQueueStates?[row.id];
        if (previous != null &&
            previous != 'filed' &&
            previous != 'duplicate' &&
            (row.state == 'filed' || row.state == 'duplicate')) {
          completed = true;
        }
      }
    }
    _previousQueueStates = states;
    _queueUnavailable.value = false;
    _queueRows.value = rows;
    if (completed) _refreshArchive();
  }

  void _openQueue() {
    _clearDocumentDetail();
    setState(() {
      _startupInboxPending = false;
      _savedView = null;
      _selected = 2;
    });
  }

  void _select(int index) {
    _startupInboxPending = false;
    _clearDocumentDetail();
    setState(() {
      _selected = index;
      _savedView = null;
      _searchFocusRequest = null;
    });
    if (index == 2) _capture();
  }

  void _openSearchFromDocuments() {
    _startupInboxPending = false;
    _clearDocumentDetail();
    setState(() {
      _selected = 3;
      _savedView = null;
      _searchFocusRequest = ++_searchFocusSerial;
    });
  }

  void _initialInboxLoaded(
    SuchiClient client,
    AccountIdentity? identity,
    bool empty,
  ) {
    if (!mounted ||
        !_startupInboxPending ||
        _selected != 0 ||
        _client != client ||
        _currentIdentity != identity) {
      return;
    }
    _startupInboxPending = false;
    if (empty) setState(() => _selected = 1);
  }

  void _capture() {
    final services = widget.services;
    if (_currentIdentity == null ||
        _choosingCaptureMode ||
        !services.settings.loaded ||
        services.capture.isBusy ||
        services.capture.hasPendingCapture) {
      return;
    }
    unawaited(
      services.capture.captureAndStage(mode: services.settings.captureMode),
    );
  }

  Future<void> _chooseCaptureMode(Rect anchor) async {
    final services = widget.services;
    if (_currentIdentity == null ||
        _choosingCaptureMode ||
        !services.settings.loaded ||
        services.capture.isBusy ||
        services.capture.hasPendingCapture) {
      _openQueue();
      return;
    }
    _choosingCaptureMode = true;
    final identity = _currentIdentity;
    unawaited(HapticFeedback.selectionClick());
    try {
      final mode = await chooseCaptureMode(
        context,
        settings: services.settings,
        anchor: anchor,
      );
      if (!mounted || mode == null || _currentIdentity != identity) {
        return;
      }
      _choosingCaptureMode = false;
      _select(2);
    } finally {
      _choosingCaptureMode = false;
    }
  }

  void _refreshArchive() {
    if (!mounted || _client == null) return;
    setState(() => _readerRevision++);
  }

  Future<void> _openApprovals() async {
    if (_approvalsRouteOpen) return;
    final identity = _currentIdentity;
    final client = _client;
    if (!mounted ||
        identity == null ||
        client == null ||
        widget.services.session.state != SessionState.signedIn) {
      return;
    }
    _approvalsRouteOpen = true;
    try {
      await Navigator.of(context).push<void>(
        MaterialPageRoute(
          settings: const RouteSettings(name: '/approvals'),
          builder: (context) => ApprovalsScreen(
            controller: _approvals,
            session: widget.services.session,
            identity: identity,
            client: client,
            onOpenDocument: _openRootDocument,
          ),
        ),
      );
    } finally {
      _approvalsRouteOpen = false;
    }
  }

  void _openSavedView(SavedView view) {
    if (_client == null) return;
    _clearDocumentDetail();
    setState(() => _savedView = view);
  }

  Future<void> _openDocument(
    int id, [
    List<int> ids = const [],
    SearchHit? passage,
    String? term,
  ]) async {
    final client = _client;
    final categories = _categories;
    final identity = _currentIdentity;
    final navigator = _documentNavigatorKey.currentState;
    if (client == null ||
        categories == null ||
        identity == null ||
        navigator == null) {
      return;
    }
    final serial = ++_documentRouteSerial;
    navigator.popUntil((route) => route.isFirst);
    if (!_documentOpen && mounted) setState(() => _documentOpen = true);
    await navigator.push<void>(
      passage != null && !passage.isSensitive
          ? MaterialPageRoute(
              builder: (_) => DocumentTextScreen(
                documentId: id,
                title: passage.title,
                sensitivity: passage.sensitivity,
                client: client,
                session: widget.services.session,
                initialFind: term,
              ),
            )
          : _documentRoute(
              id: id,
              ids: ids,
              client: client,
              categories: categories,
              identity: identity,
            ),
    );
    if (mounted &&
        serial == _documentRouteSerial &&
        _currentIdentity == identity) {
      setState(() => _documentOpen = false);
    }
  }

  Future<void> _openRootDocument(int id) {
    final client = _client;
    final categories = _categories;
    final identity = _currentIdentity;
    if (client == null || categories == null || identity == null) {
      return Future.value();
    }
    return Navigator.of(context, rootNavigator: true).push<void>(
      _documentRoute(
        id: id,
        client: client,
        categories: categories,
        identity: identity,
      ),
    );
  }

  MaterialPageRoute<void> _documentRoute({
    required int id,
    required SuchiClient client,
    required JdCategoryStore categories,
    required AccountIdentity identity,
    List<int> ids = const [],
  }) {
    final index = ids.indexOf(id);
    void move(int target) {
      if (mounted &&
          identity == _currentIdentity &&
          identical(client, _client)) {
        _openDocument(ids[target], ids);
      }
    }

    return MaterialPageRoute(
      settings: RouteSettings(name: '/documents/$id'),
      builder: (context) => DocumentDetailScreen(
        key: ValueKey((identity, id)),
        documentId: id,
        client: client,
        session: widget.services.session,
        cache: widget.services.thumbnails,
        categories: categories,
        files: widget.services.documentFiles,
        offlineDocuments: widget.services.offlineDocuments,
        onChanged: _refreshArchive,
        onPrevious: index > 0 ? () => move(index - 1) : null,
        onNext: index >= 0 && index + 1 < ids.length
            ? () => move(index + 1)
            : null,
      ),
    );
  }

  void _clearDocumentDetail() {
    _documentRouteSerial++;
    _documentNavigatorKey.currentState?.popUntil((route) => route.isFirst);
    _documentOpen = false;
  }

  Future<void> _openOfflineDocument(OfflineDocument entry) async {
    final identity = _currentIdentity;
    if (identity == null || entry.identity != identity) return;
    if (entry.document.isSensitive) {
      final confirmed = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: Text(context.l10n.shellOpenSensitive),
          content: Text(context.l10n.shellHandoffWarning),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: Text(context.l10n.cancel),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(context, true),
              child: Text(context.l10n.open),
            ),
          ],
        ),
      );
      if (confirmed != true || !mounted || _currentIdentity != identity) return;
    }
    if (!mounted || _currentIdentity != identity) return;
    try {
      await widget.services.offlineDocuments.handoff(
        identity: identity,
        entry: entry,
        share: false,
      );
    } catch (_) {
      if (!mounted || _currentIdentity != identity) return;
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text(context.l10n.shellOpenFailed)));
    }
  }

  Future<void> _openFolders() async {
    final session = widget.services.session;
    final identity = session.identity;
    final client = session.client;
    if (identity == null ||
        client == null ||
        session.state != SessionState.signedIn) {
      return;
    }
    final controller = widget.services.folderImport;
    final route = MaterialPageRoute<void>(
      settings: const RouteSettings(name: '/folders'),
      builder: (_) => FoldersScreen(controller: controller),
    );
    void sessionChanged() {
      if (session.state == SessionState.signedIn &&
          session.identity == identity &&
          identical(session.client, client)) {
        return;
      }
      scheduleMicrotask(() {
        if (route.isActive) route.navigator?.removeRoute(route);
      });
    }

    session.addListener(sessionChanged);
    try {
      unawaited(controller.load());
      await Navigator.of(context).push(route);
    } finally {
      session.removeListener(sessionChanged);
      if (controller.preview != null && !controller.busy) {
        controller.dismissPreview();
      }
    }
  }

  Future<void> _openTrash() {
    final client = _client;
    if (client == null) return Future.value();
    return Navigator.of(context).push<void>(
      MaterialPageRoute(
        settings: const RouteSettings(name: '/trash'),
        builder: (context) => TrashScreen(
          client: client,
          session: widget.services.session,
          onRestored: _refreshArchive,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final client = _client;
    final categories = _categories;
    if (client == null || categories == null) {
      final offlineSelected = switch (_selected) {
        2 => 1,
        4 => 2,
        _ => 0,
      };
      final screens = <Widget>[
        DocumentsScreen(
          key: const ValueKey('offline-documents'),
          listMode: _listMode,
          client: null,
          session: widget.services.session,
          cache: widget.services.thumbnails,
          categories: null,
          offlineDocuments: widget.services.offlineDocuments,
          network: widget.services.network,
          onOpenSearch: () {},
          onOpenDocument: (_) {},
          onOpenOfflineDocument: _openOfflineDocument,
        ),
        _scanQueueScreen(),
        MoreScreen(
          session: widget.services.session,
          settings: widget.services.settings,
          offlineDocuments: widget.services.offlineDocuments,
          queue: widget.services.queue,
        ),
      ];
      return _adaptiveShell(
        master: IndexedStack(index: offlineSelected, children: screens),
        offlineOnly: true,
      );
    }
    final startupIdentity = _currentIdentity;
    final searchActive = _selected == 3 && !_documentOpen;
    DocumentsScreen documents({SavedView? view}) => DocumentsScreen(
      key: const ValueKey('documents'),
      listMode: _listMode,
      refreshRevision: _readerRevision,
      savedView: view,
      client: client,
      session: widget.services.session,
      cache: widget.services.thumbnails,
      categories: categories,
      offlineDocuments: widget.services.offlineDocuments,
      network: widget.services.network,
      onOpenSearch: _openSearchFromDocuments,
      onOpenDocument: _openDocument,
      onOpenResults: _openDocument,
      onOpenOfflineDocument: _openOfflineDocument,
      approvals: _approvals,
    );
    final screens = <Widget>[
      InboxScreen(
        key: const ValueKey('inbox'),
        listMode: _listMode,
        refreshRevision: _readerRevision,
        client: client,
        session: widget.services.session,
        cache: widget.services.thumbnails,
        categories: categories,
        onOpenDocument: _openDocument,
        onOpenResults: _openDocument,
        onInitialLoadComplete: (empty) =>
            _initialInboxLoaded(client, startupIdentity, empty),
        approvals: _approvals,
        onOpenApprovals: _openApprovals,
      ),
      documents(),
      _scanQueueScreen(),
      NavigatorPopHandler<void>(
        enabled: searchActive,
        onPopWithResult: searchActive
            ? (_) => _searchNavigatorKey.currentState?.maybePop()
            : null,
        child: Navigator(
          key: _searchNavigatorKey,
          pages: [
            MaterialPage<void>(
              key: const ValueKey('search'),
              child: Material(
                color: SuchiColors.of(context).paper,
                child: SearchScreen(
                  client: client,
                  session: widget.services.session,
                  cache: widget.services.thumbnails,
                  onOpenDocument: _openDocument,
                  onOpenResults: _openDocument,
                  onOpenPassage: (hit, term) =>
                      _openDocument(hit.id, const [], hit, term),
                  onOpenSavedView: _openSavedView,
                  savedViews: _savedViews,
                  active: _selected == 3 && _savedView == null,
                  focusRequest: _selected == 3 ? _searchFocusRequest : null,
                ),
              ),
            ),
            if (_savedView case final view?)
              MaterialPage<void>(
                key: ObjectKey(view),
                child: documents(view: view),
              ),
          ],
          onDidRemovePage: (page) {
            if (page.key != ObjectKey(_savedView)) return;
            _clearDocumentDetail();
            setState(() => _savedView = null);
          },
        ),
      ),
      MoreScreen(
        session: widget.services.session,
        settings: widget.services.settings,
        offlineDocuments: widget.services.offlineDocuments,
        queue: widget.services.queue,
        onOpenFolders: _openFolders,
        onOpenTrash: _openTrash,
      ),
    ];
    return _adaptiveShell(
      master: IndexedStack(index: _selected, children: screens),
      offlineOnly: false,
    );
  }

  Widget _scanQueueScreen() => ScanQueueScreen(
    queue: widget.services.queue,
    capture: widget.services.capture,
    uploads: widget.services.uploads,
    session: widget.services.session,
    shareImport: widget.services.shareImport,
    settings: widget.services.settings,
    onScan: _capture,
    onOpenDocument: _openDocument,
  );

  Widget _adaptiveShell({required Widget master, required bool offlineOnly}) =>
      LayoutBuilder(
        builder: (context, constraints) {
          final environment = DisplayEnvironmentScope.of(context);
          final screen = constraints.biggest;
          final shellLayout = resolveSuchiShellLayout(
            width: screen.width,
            verticalBarEdge: environment.verticalBarEdge,
          );
          final dock =
              shellLayout.mode == SuchiChromeMode.bottomDock && !_documentOpen;
          final occlusionInsets = additionalOcclusionInsets(
            occlusionInsetsFor(Offset.zero & screen, environment.occlusions),
            MediaQuery.paddingOf(context),
          );
          return PopScope<void>(
            canPop: !_documentOpen,
            onPopInvokedWithResult: (didPop, _) {
              if (!didPop && _documentOpen) {
                unawaited(
                  _documentNavigatorKey.currentState?.maybePop() ??
                      Future<bool>.value(false),
                );
              }
            },
            child: Scaffold(
              // Keep floating Undo actions above the dock, including the raised Scan button.
              bottomNavigationBar: dock
                  ? Padding(
                      padding: EdgeInsets.only(
                        left: occlusionInsets.left,
                        right: occlusionInsets.right,
                        bottom: occlusionInsets.bottom,
                      ),
                      child: _queueDock(offlineOnly: offlineOnly),
                    )
                  : null,
              body: Builder(
                builder: (context) {
                  final documentWorkspace = _selected != 2 && _selected != 4;
                  Widget workspace(Offset origin) => _DocumentWorkspace(
                    key: _workspaceKey,
                    master: master,
                    detail: _documentNavigator(),
                    documentOpen: _documentOpen,
                    wide:
                        shellLayout.isWide &&
                        documentWorkspace &&
                        (_selected != 3 || _savedView != null || _documentOpen),
                    divisions: documentWorkspace
                        ? environment.divisions
                              .map((division) => division.shift(-origin))
                              .toList(growable: false)
                        : const <Rect>[],
                  );
                  Widget insetWorkspace(Offset origin, EdgeInsets padding) =>
                      Padding(
                        padding: padding,
                        child: workspace(
                          origin + Offset(padding.left, padding.top),
                        ),
                      );

                  if (!shellLayout.isWide && _documentOpen) {
                    return insetWorkspace(Offset.zero, occlusionInsets);
                  }
                  if (dock) {
                    return insetWorkspace(
                      Offset.zero,
                      occlusionInsets.copyWith(bottom: 0),
                    );
                  }

                  final edgeInset =
                      shellLayout.edge == SuchiHorizontalEdge.leading
                      ? occlusionInsets.left
                      : occlusionInsets.right;
                  final workspaceOrigin =
                      shellLayout.edge == SuchiHorizontalEdge.leading
                      ? Offset(kSuchiRailWidth + edgeInset, 0)
                      : Offset.zero;
                  final rail = Padding(
                    padding: EdgeInsets.only(
                      left: shellLayout.edge == SuchiHorizontalEdge.leading
                          ? edgeInset
                          : 0,
                      top: occlusionInsets.top,
                      right: shellLayout.edge == SuchiHorizontalEdge.trailing
                          ? edgeInset
                          : 0,
                      bottom: occlusionInsets.bottom,
                    ),
                    child: _queueRail(
                      offlineOnly: offlineOnly,
                      compact: shellLayout.mode == SuchiChromeMode.sideDock,
                    ),
                  );
                  final contentLeft =
                      shellLayout.edge == SuchiHorizontalEdge.trailing
                      ? occlusionInsets.left
                      : 0.0;
                  final contentRight =
                      shellLayout.edge == SuchiHorizontalEdge.leading
                      ? occlusionInsets.right
                      : 0.0;
                  final content = Expanded(
                    child: Column(
                      children: [
                        Expanded(
                          child: insetWorkspace(
                            workspaceOrigin,
                            EdgeInsets.fromLTRB(
                              contentLeft,
                              occlusionInsets.top,
                              contentRight,
                              0,
                            ),
                          ),
                        ),
                        Padding(
                          padding: EdgeInsets.only(
                            left: contentLeft,
                            right: contentRight,
                            bottom: occlusionInsets.bottom,
                          ),
                          child: _queueActivity(),
                        ),
                      ],
                    ),
                  );
                  return Row(
                    children: shellLayout.edge == SuchiHorizontalEdge.leading
                        ? [rail, content]
                        : [content, rail],
                  );
                },
              ),
            ),
          );
        },
      );

  Widget _documentNavigator() => Navigator(
    key: _documentNavigatorKey,
    onGenerateInitialRoutes: (_, _) => [
      MaterialPageRoute<void>(
        settings: const RouteSettings(name: '/documents'),
        builder: (_) => const _EmptyDocumentPane(),
      ),
    ],
  );

  Widget _queueDock({bool offlineOnly = false}) =>
      _queueChromeBuilder((context, rows, pending, identity) {
        return Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _activityBar(rows, identity),
            _SuchiDock(
              selected: _selected,
              pendingCount: pending,
              onSelected: _select,
              captureMode: widget.services.settings.captureMode,
              onChooseCaptureMode: _chooseCaptureMode,
              offlineOnly: offlineOnly,
            ),
          ],
        );
      });

  Widget _queueActivity() => _queueChromeBuilder((context, rows, _, identity) {
    return _activityBar(rows, identity);
  });

  Widget _queueRail({required bool offlineOnly, required bool compact}) =>
      _queueChromeBuilder((context, _, pending, _) {
        return _SuchiRail(
          selected: _selected,
          pendingCount: pending,
          onSelected: _select,
          captureMode: widget.services.settings.captureMode,
          onChooseCaptureMode: _chooseCaptureMode,
          offlineOnly: offlineOnly,
          compact: compact,
        );
      });

  Widget _queueChromeBuilder(
    Widget Function(
      BuildContext context,
      List<ScanUpload> rows,
      int pending,
      AccountIdentity? identity,
    )
    builder,
  ) => ListenableBuilder(
    listenable: Listenable.merge([
      _queueRows,
      _queueUnavailable,
      widget.services.session,
      widget.services.shareImport,
      widget.services.uploads,
      widget.services.settings,
      widget.services.offlineDocuments,
    ]),
    builder: (context, _) {
      final identity = _currentIdentity;
      final rows = visibleQueueUploads(_queueRows.value, identity);
      final pending = rows
          .where((item) => item.state != 'filed' && item.state != 'duplicate')
          .length;
      return builder(context, rows, pending, identity);
    },
  );

  Widget _activityBar(List<ScanUpload> rows, AccountIdentity? identity) =>
      _ActivityBar(
        // Replace the animation subtree immediately on account change.
        key: ValueKey(identity),
        rows: rows,
        identity: identity,
        offlineDocuments: widget.services.offlineDocuments,
        importer: widget.services.shareImport,
        uploads: widget.services.uploads,
        unavailable: _queueUnavailable.value,
        onView: _openQueue,
      );
}

class _DocumentWorkspace extends StatelessWidget {
  const _DocumentWorkspace({
    required this.master,
    required this.detail,
    required this.documentOpen,
    required this.wide,
    required this.divisions,
    super.key,
  });

  final Widget master;
  final Widget detail;
  final bool documentOpen;
  final bool wide;
  final List<Rect> divisions;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) {
      final bounds = Offset.zero & constraints.biggest;
      final layout = resolveSuchiWorkspaceLayout(
        bounds: bounds,
        wide: wide,
        divisions: divisions,
      );
      final colors = SuchiColors.of(context);
      final split = layout.isSplit;
      final masterRect = split ? layout.master : bounds;
      final detailRect = split ? layout.detail : bounds;
      final detailBorder = split && layout.division == null
          ? Border(
              left: layout.axis == SuchiWorkspaceAxis.horizontal
                  ? BorderSide(color: colors.line)
                  : BorderSide.none,
              top: layout.axis == SuchiWorkspaceAxis.vertical
                  ? BorderSide(color: colors.line)
                  : BorderSide.none,
            )
          : null;
      return ColoredBox(
        color: colors.paper,
        child: Stack(
          children: [
            Positioned.fromRect(
              rect: masterRect,
              child: Offstage(offstage: !split && documentOpen, child: master),
            ),
            Positioned.fromRect(
              rect: detailRect,
              child: Offstage(
                offstage: !split && !documentOpen,
                child: DecoratedBox(
                  decoration: BoxDecoration(border: detailBorder),
                  child: detail,
                ),
              ),
            ),
          ],
        ),
      );
    },
  );
}

class _EmptyDocumentPane extends StatelessWidget {
  const _EmptyDocumentPane();

  @override
  Widget build(BuildContext context) {
    final colors = SuchiColors.of(context);
    return ColoredBox(
      color: colors.paper,
      child: Center(
        child: Padding(
          padding: const EdgeInsets.all(32),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.description_outlined, size: 40, color: colors.muted),
              const SizedBox(height: 12),
              Text(
                context.l10n.selectDocument,
                style: Theme.of(context).textTheme.titleMedium,
                textAlign: TextAlign.center,
              ),
              const SizedBox(height: 4),
              Text(
                context.l10n.shellPreviewHint,
                style: Theme.of(context).textTheme.bodySmall
                    ?.copyWith(color: colors.muted),
                textAlign: TextAlign.center,
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _Activity {
  const _Activity({
    required this.phase,
    required this.title,
    required this.detail,
    required this.icon,
    this.working = false,
    this.attention = false,
    this.progress,
  });

  final String phase;
  final String title;
  final String detail;
  final IconData icon;
  final bool working;
  final bool attention;
  final double? progress;
}

class _ActivityBar extends StatelessWidget {
  const _ActivityBar({
    required this.rows,
    required this.identity,
    required this.importer,
    required this.offlineDocuments,
    required this.uploads,
    required this.unavailable,
    required this.onView,
    super.key,
  });

  final List<ScanUpload> rows;
  final AccountIdentity? identity;
  final ShareImportController importer;
  final OfflineDocumentStore offlineDocuments;
  final UploadCoordinator uploads;
  final bool unavailable;
  final VoidCallback onView;

  _Activity? _activity(AppLocalizations l10n) {
    ScanUpload? uploading;
    var queued = 0;
    var processing = 0;
    var paused = 0;
    UploadProcessing? stage;
    final uploadsEnabled = uploads.isActive;
    var failed = 0;
    var unassigned = 0;
    var processingRetry = false;
    var queuedRetry = false;
    for (final row in rows) {
      if (row.state == 'unassigned') {
        unassigned++;
        continue;
      }
      if (identity == null || !queueUploadBelongsToIdentity(row, identity!)) {
        continue;
      }
      final retry = row.lastErrorCode != null || row.lastErrorMessage != null;
      switch (row.state) {
        case 'uploading':
          uploading ??= row;
        case 'queued':
          queued++;
          queuedRetry |= retry;
        case 'processingServer':
          processing++;
          stage = uploads.processingFor(row);
          if (stage == UploadProcessing.paused) paused++;
          processingRetry |= retry;
        case 'uploadFailed':
        case 'processingFailed':
          failed++;
      }
    }
    final summary = importer.lastSummary;
    final importIssues = (summary?.failed ?? 0) + (summary?.rejected ?? 0);
    final importAttention = importIssues > 0 || importer.error != null;
    final attentionCount =
        failed + (importIssues > 0 ? importIssues : (importAttention ? 1 : 0));
    _Activity describe(
      String phase,
      String title,
      String detail,
      IconData icon, {
      bool working = false,
      bool attention = false,
      double? progress,
      bool includeQueued = true,
      bool includeProcessing = true,
      bool includeAttention = true,
    }) {
      final extras = <String>[
        if (includeQueued && queued > 0) l10n.activityQueuedCount(queued),
        if (includeProcessing && processing > 0)
          l10n.activityProcessingCount(processing),
        if (includeAttention && attentionCount > 0)
          l10n.activityAttentionCount(attentionCount),
      ];
      return _Activity(
        phase: phase,
        title: title,
        detail: [detail, ...extras].join(' · '),
        icon: icon,
        working: working,
        attention: attention,
        progress: progress,
      );
    }

    if (identity != null && offlineDocuments.savingIdentity == identity) {
      if (offlineDocuments.savingFinishing) {
        return describe(
          'finishingOffline',
          l10n.activityFinishingCopy,
          l10n.activityVerifyingCopy,
          Icons.download_for_offline_outlined,
          working: true,
        );
      }
      return describe(
        'savingOffline',
        l10n.activitySavingCopy,
        l10n.activityKeepOpen,
        Icons.download_for_offline_outlined,
        working: true,
        progress: offlineDocuments.savingProgress,
      );
    }

    if (unavailable) {
      return describe(
        'unavailable',
        l10n.activityUnavailable,
        l10n.activityOpenQueue,
        Icons.error_outline,
        attention: true,
      );
    }
    if (uploading != null && uploadsEnabled) {
      final row = uploading;
      if (row.byteSize > 0 && row.bytesSent >= row.byteSize) {
        return describe(
          'finishing',
          l10n.activityFinishingUpload,
          l10n.activityWaitingForServer,
          Icons.cloud_upload_outlined,
          working: true,
        );
      }
      return describe(
        'uploading',
        l10n.activityUploading,
        l10n.activityKeepOpen,
        Icons.cloud_upload_outlined,
        working: true,
        progress: row.byteSize > 0
            ? (row.bytesSent / row.byteSize).clamp(0.0, 1.0)
            : null,
      );
    }
    if (importer.phase == ShareImportPhase.staging) {
      return describe(
        'staging',
        l10n.activityImporting,
        l10n.activitySavingShare,
        Icons.save_alt,
        working: true,
      );
    }
    if (!uploadsEnabled && (queued + processing > 0 || uploading != null)) {
      final pending = queued + processing + (uploading == null ? 0 : 1);
      return describe(
        'paused',
        l10n.activityPaused,
        l10n.activityPending(pending),
        Icons.pause_circle_outline,
        includeQueued: false,
        includeProcessing: false,
      );
    }
    if (processing > 0 && processingRetry) {
      return describe(
        'processingRetry',
        l10n.activityChecking,
        l10n.activityRetryStatus,
        Icons.schedule,
      );
    }
    if (processing > 0 && processing == paused) {
      return describe(
        'paused',
        l10n.processingPaused,
        l10n.activityUploaded(processing),
        Icons.pause_circle_outline,
        includeProcessing: false,
      );
    }
    if (processing > 0) {
      return describe(
        'processing',
        l10n.activityProcessing(processing),
        switch (processing == 1 ? stage : null) {
          UploadProcessing.reading => l10n.activityReading,
          UploadProcessing.classifying => l10n.activityClassifying,
          UploadProcessing.waiting => l10n.activityWaiting,
          _ => l10n.activityProcessingStatus,
        },
        Icons.hourglass_top,
        working: true,
        includeProcessing: false,
      );
    }
    if (importer.phase == ShareImportPhase.checking) {
      return describe(
        'checking',
        l10n.activityCheckingShare,
        l10n.activityReadingShare,
        Icons.file_download_outlined,
        working: true,
      );
    }
    if (failed > 0) {
      return describe(
        'failed',
        l10n.activityAttention,
        l10n.activityAttentionCount(attentionCount),
        Icons.error_outline,
        attention: true,
        includeAttention: false,
      );
    }
    if (importAttention) {
      return describe(
        'importAttention',
        l10n.activityImportAttention,
        l10n.activityImportFailed,
        Icons.warning_amber_rounded,
        attention: true,
        includeAttention: false,
      );
    }
    if (unassigned > 0) {
      return describe(
        'unassigned',
        l10n.activityUnassigned(unassigned),
        l10n.activityChooseAccount,
        Icons.person_add_alt,
        attention: true,
      );
    }
    if (queued > 0 && queuedRetry) {
      return describe(
        'queuedRetry',
        l10n.scanWaitingToRetry,
        l10n.activitySaved,
        Icons.schedule,
      );
    }
    if (queued > 0) {
      return describe(
        'queued',
        l10n.activityQueued(queued),
        l10n.activitySaved,
        Icons.cloud_upload_outlined,
        includeQueued: false,
      );
    }
    return null;
  }

  @override
  Widget build(BuildContext context) {
    final colors = SuchiColors.of(context);
    final l10n = context.l10n;
    final activity = _activity(l10n);
    final duration = SuchiMotion.standard(context);
    final reverseDuration = duration == Duration.zero
        ? Duration.zero
        : const Duration(milliseconds: 140);
    final color = activity?.attention == true
        ? (activity?.phase == 'failed' || activity?.phase == 'unavailable'
              ? colors.danger
              : colors.warning)
        : colors.accent;
    final stacked = MediaQuery.textScalerOf(context).scale(14) > 21;
    final offlineSaving =
        activity?.phase == 'savingOffline' ||
        activity?.phase == 'finishingOffline';
    final detail = activity?.progress == null
        ? activity?.detail
        : (offlineSaving ? l10n.activityDownloaded : l10n.activitySent)(
            (activity!.progress! * 100).floor(),
            activity.detail,
          );
    final view = activity == null
        ? null
        : TextButton(
            onPressed: offlineSaving ? offlineDocuments.cancelPending : onView,
            style: TextButton.styleFrom(minimumSize: const Size(48, 48)),
            child: Text(
              offlineSaving ? context.l10n.cancel : context.l10n.shellView,
            ),
          );
    final child = AnimatedSwitcher(
      duration: duration,
      reverseDuration: reverseDuration,
      switchInCurve: Curves.easeOutCubic,
      switchOutCurve: Curves.easeInCubic,
      layoutBuilder: (currentChild, previousChildren) => Stack(
        alignment: Alignment.topCenter,
        children: [
          for (final child in previousChildren)
            Positioned(
              top: 0,
              left: 0,
              right: 0,
              child: ExcludeSemantics(child: IgnorePointer(child: child)),
            ),
          ?currentChild,
        ],
      ),
      transitionBuilder: (child, animation) => FadeTransition(
        opacity: animation,
        child: AnimatedBuilder(
          animation: animation,
          child: child,
          builder: (context, child) => Transform.translate(
            offset: Offset(0, -6 * (1 - animation.value)),
            child: child,
          ),
        ),
      ),
      child: activity == null
          ? const SizedBox.shrink(key: ValueKey('idle'))
          : Column(
              key: ValueKey(activity.phase),
              mainAxisSize: MainAxisSize.min,
              children: [
                Material(
                  color: activity.attention
                      ? color.withValues(alpha: 0.12)
                      : colors.tint,
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(16, 8, 8, 8),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Row(
                          children: [
                            if (!stacked) ...[
                              ExcludeSemantics(
                                child: Icon(
                                  activity.icon,
                                  color: color,
                                  size: 22,
                                ),
                              ),
                              const SizedBox(width: 10),
                            ],
                            Expanded(
                              child: Semantics(
                                container: true,
                                liveRegion: true,
                                label: '${activity.title}. $detail',
                                child: ExcludeSemantics(
                                  child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      Text(
                                        activity.title,
                                        style: Theme.of(context)
                                            .textTheme
                                            .bodyMedium
                                            ?.copyWith(
                                              color: colors.ink,
                                              fontWeight: FontWeight.w600,
                                            ),
                                      ),
                                      const SizedBox(height: 2),
                                      Text(
                                        detail!,
                                        style: Theme.of(context)
                                            .textTheme
                                            .bodySmall
                                            ?.copyWith(color: colors.muted),
                                      ),
                                    ],
                                  ),
                                ),
                              ),
                            ),
                            if (!stacked) ...[const SizedBox(width: 4), ?view],
                          ],
                        ),
                        if (stacked)
                          Row(
                            children: [
                              ExcludeSemantics(
                                child: Icon(
                                  activity.icon,
                                  color: color,
                                  size: 22,
                                ),
                              ),
                              const Spacer(),
                              ?view,
                            ],
                          ),
                      ],
                    ),
                  ),
                ),
                if (activity.working)
                  ExcludeSemantics(
                    child: activity.progress == null
                        ? LinearProgressIndicator(
                            minHeight: 3,
                            color: color,
                            backgroundColor: colors.line,
                          )
                        : TweenAnimationBuilder<double>(
                            tween: Tween<double>(
                              begin: 0,
                              end: activity.progress!,
                            ),
                            duration: duration,
                            curve: Curves.easeOutCubic,
                            builder: (context, value, _) =>
                                LinearProgressIndicator(
                                  value: value,
                                  minHeight: 3,
                                  color: color,
                                  backgroundColor: colors.line,
                                ),
                          ),
                  ),
              ],
            ),
    );
    if (duration == Duration.zero) return child;
    return AnimatedSize(
      duration: duration,
      reverseDuration: reverseDuration,
      curve: Curves.easeOutCubic,
      alignment: Alignment.topCenter,
      child: child,
    );
  }
}

class _SuchiRail extends StatelessWidget {
  const _SuchiRail({
    required this.selected,
    required this.pendingCount,
    required this.onSelected,
    required this.captureMode,
    required this.onChooseCaptureMode,
    required this.offlineOnly,
    required this.compact,
  });

  final int selected;
  final int pendingCount;
  final ValueChanged<int> onSelected;
  final CaptureMode captureMode;
  final ValueChanged<Rect> onChooseCaptureMode;
  final bool offlineOnly;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final colors = SuchiColors.of(context);
    Widget item(String label, Widget icon, int index) => SizedBox(
      width: kSuchiRailWidth,
      height: 64,
      child: _DockItem(
        label: label,
        icon: icon,
        selected: selected == index,
        onTap: () => onSelected(index),
      ),
    );
    return ColoredBox(
      key: ValueKey(compact ? 'suchi-side-dock' : 'suchi-rail'),
      color: colors.surface,
      child: SizedBox(
        width: kSuchiRailWidth,
        child: SafeArea(
          left: false,
          right: false,
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              if (!offlineOnly)
                item(context.l10n.inbox, const Icon(Icons.inbox_outlined), 0),
              item(
                context.l10n.documents,
                const Icon(Icons.folder_outlined),
                offlineOnly ? 0 : 1,
              ),
              SizedBox(
                width: kSuchiRailWidth,
                height: 88,
                child: Center(
                  child: ScanDockButton(
                    selected: selected == 2,
                    pendingCount: pendingCount,
                    onTap: () => onSelected(2),
                    mode: captureMode,
                    onLongPress: onChooseCaptureMode,
                  ),
                ),
              ),
              if (!offlineOnly)
                item(context.l10n.search, const _DocumentSearchIcon(), 3),
              item(context.l10n.more, const Icon(Icons.more_horiz), 4),
            ],
          ),
        ),
      ),
    );
  }
}

class _SuchiDock extends StatelessWidget {
  const _SuchiDock({
    required this.selected,
    required this.pendingCount,
    required this.onSelected,
    required this.captureMode,
    required this.onChooseCaptureMode,
    this.offlineOnly = false,
  });

  final int selected;
  final int pendingCount;
  final ValueChanged<int> onSelected;
  final CaptureMode captureMode;
  final ValueChanged<Rect> onChooseCaptureMode;
  final bool offlineOnly;

  @override
  Widget build(BuildContext context) {
    final colors = SuchiColors.of(context);
    final scaledLabel = MediaQuery.textScalerOf(context).scale(11);
    final height = math.max(86.0, 74 + scaledLabel);
    final bottom = MediaQuery.paddingOf(context).bottom;
    return ColoredBox(
      color: colors.paper,
      child: SizedBox(
        height: 32 + height + bottom,
        child: Stack(
          alignment: Alignment.topCenter,
          children: [
            Positioned.fill(
              top: 32,
              child: Material(
                color: colors.surface,
                elevation: 8,
                child: SafeArea(
                  top: false,
                  child: Row(
                    children: [
                      if (!offlineOnly)
                        Expanded(
                          child: _DockItem(
                            label: context.l10n.inbox,
                            icon: const Icon(Icons.inbox_outlined),
                            selected: selected == 0,
                            onTap: () => onSelected(0),
                          ),
                        ),
                      Expanded(
                        child: _DockItem(
                          label: context.l10n.documents,
                          icon: const Icon(Icons.folder_outlined),
                          selected: selected == (offlineOnly ? 0 : 1),
                          onTap: () => onSelected(offlineOnly ? 0 : 1),
                        ),
                      ),
                      const Expanded(child: SizedBox()),
                      if (!offlineOnly)
                        Expanded(
                          child: _DockItem(
                            label: context.l10n.search,
                            icon: const _DocumentSearchIcon(),
                            selected: selected == 3,
                            onTap: () => onSelected(3),
                          ),
                        ),
                      Expanded(
                        child: _DockItem(
                          label: context.l10n.more,
                          icon: const Icon(Icons.more_horiz),
                          selected: selected == 4,
                          onTap: () => onSelected(4),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
            Positioned(
              top: 8,
              child: ScanDockButton(
                selected: selected == 2,
                pendingCount: pendingCount,
                onTap: () => onSelected(2),
                mode: captureMode,
                onLongPress: onChooseCaptureMode,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _DocumentSearchIcon extends StatelessWidget {
  const _DocumentSearchIcon();

  @override
  Widget build(BuildContext context) {
    final theme = IconTheme.of(context);
    return Center(
      child: CustomPaint(
        size: Size.square(theme.size!),
        painter: _DocumentSearchPainter(theme.color!),
      ),
    );
  }
}

class _DocumentSearchPainter extends CustomPainter {
  const _DocumentSearchPainter(this.color);

  final Color color;
  static final _glyph = Path()
    ..moveTo(12, 21)
    ..lineTo(5, 21)
    ..quadraticBezierTo(4, 21, 4, 20)
    ..lineTo(4, 4)
    ..quadraticBezierTo(4, 3, 5, 3)
    ..lineTo(14, 3)
    ..lineTo(19, 8)
    ..lineTo(19, 11)
    ..moveTo(13, 3)
    ..lineTo(13, 9)
    ..lineTo(19, 9)
    ..moveTo(8, 8)
    ..lineTo(9, 8)
    ..moveTo(8, 12)
    ..lineTo(11, 12)
    ..addOval(Rect.fromCircle(center: const Offset(15, 16), radius: 4))
    ..moveTo(18, 19)
    ..lineTo(22, 22);

  @override
  void paint(Canvas canvas, Size size) {
    canvas.scale(size.width / 24);
    canvas.drawPath(
      _glyph,
      Paint()
        ..color = color
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.8
        ..strokeCap = StrokeCap.round
        ..strokeJoin = StrokeJoin.round,
    );
  }

  @override
  bool shouldRepaint(_DocumentSearchPainter oldDelegate) =>
      oldDelegate.color != color;
}

class _DockItem extends StatelessWidget {
  const _DockItem({
    required this.label,
    required this.icon,
    required this.selected,
    required this.onTap,
  });

  final String label;
  final Widget icon;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final colors = SuchiColors.of(context);
    final duration = SuchiMotion.fast(context);
    final color = selected ? colors.accent : colors.muted;
    return Semantics(
      button: true,
      selected: selected,
      label: label,
      onTap: onTap,
      excludeSemantics: true,
      child: InkResponse(
        onTap: onTap,
        containedInkWell: true,
        child: ConstrainedBox(
          constraints: const BoxConstraints(minWidth: 48, minHeight: 48),
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              AnimatedContainer(
                width: 34,
                height: 28,
                duration: duration,
                curve: Curves.easeOutCubic,
                decoration: BoxDecoration(
                  color: selected
                      ? colors.tint
                      : colors.tint.withValues(alpha: 0),
                  borderRadius: BorderRadius.circular(10),
                ),
                child: TweenAnimationBuilder<Color?>(
                  tween: ColorTween(end: color),
                  duration: duration,
                  curve: Curves.easeOutCubic,
                  child: icon,
                  builder: (context, value, child) => IconTheme(
                    data: IconThemeData(size: 22, color: value),
                    child: child!,
                  ),
                ),
              ),
              const SizedBox(height: 3),
              Flexible(
                child: AnimatedDefaultTextStyle(
                  duration: duration,
                  curve: Curves.easeOutCubic,
                  style: TextStyle(
                    fontFamily: Theme.of(context)
                        .textTheme
                        .bodySmall
                        ?.fontFamily,
                    fontSize: 10.5,
                    fontWeight: FontWeight.w600,
                    color: color,
                  ),
                  child: Text(
                    label,
                    textAlign: TextAlign.center,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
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

class ScanDockButton extends StatefulWidget {
  const ScanDockButton({
    required this.selected,
    required this.pendingCount,
    required this.onTap,
    this.mode = CaptureMode.scanner,
    this.onLongPress,
    super.key,
  });

  final bool selected;
  final int pendingCount;
  final VoidCallback onTap;
  final CaptureMode mode;
  final ValueChanged<Rect>? onLongPress;

  @override
  State<ScanDockButton> createState() => _ScanDockButtonState();
}

class _ScanDockButtonState extends State<ScanDockButton> {
  bool _pressed = false;

  void _longPress() {
    setState(() => _pressed = false);
    final box = context.findRenderObject()! as RenderBox;
    widget.onLongPress?.call(box.localToGlobal(Offset.zero) & box.size);
  }

  @override
  Widget build(BuildContext context) {
    final colors = SuchiColors.of(context);
    final action = widget.mode == CaptureMode.photo
        ? context.l10n.takePhoto
        : context.l10n.scanDocument;
    return Semantics(
      button: true,
      excludeSemantics: true,
      onTap: widget.onTap,
      onLongPress: widget.onLongPress == null ? null : _longPress,
      hint: widget.onLongPress == null ? null : context.l10n.shellCameraHint,
      selected: widget.selected,
      label: widget.pendingCount == 0
          ? action
          : context.l10n.shellCaptureQueue(action, widget.pendingCount),
      child: InkWell(
        borderRadius: BorderRadius.circular(26),
        onTap: widget.onTap,
        onLongPress: widget.onLongPress == null ? null : _longPress,
        onHighlightChanged: (pressed) => setState(() => _pressed = pressed),
        enableFeedback: false,
        child: AnimatedScale(
          scale: _pressed ? 0.95 : 1,
          duration: SuchiMotion.fast(context),
          child: Stack(
            clipBehavior: Clip.none,
            children: [
              Container(
                width: 74,
                height: 74,
                decoration: BoxDecoration(
                  color: SuchiColors.light.accent,
                  borderRadius: BorderRadius.circular(26),
                  border: Border.all(color: colors.surface, width: 5),
                  boxShadow: const [
                    BoxShadow(
                      color: Color(0x4D0575B6),
                      blurRadius: 18,
                      offset: Offset(0, 7),
                    ),
                  ],
                ),
                child: Icon(
                  widget.mode == CaptureMode.photo
                      ? Icons.photo_camera_outlined
                      : Icons.document_scanner_outlined,
                  size: 32,
                  color: Colors.white,
                ),
              ),
              if (widget.pendingCount > 0)
                Positioned(
                  top: -2,
                  right: -2,
                  child: Container(
                    constraints: const BoxConstraints(
                      minWidth: 20,
                      minHeight: 20,
                    ),
                    padding: const EdgeInsets.symmetric(horizontal: 5),
                    decoration: BoxDecoration(
                      color: colors.danger,
                      borderRadius: BorderRadius.circular(999),
                      border: Border.all(color: colors.surface, width: 2),
                    ),
                    alignment: Alignment.center,
                    child: Text(
                      widget.pendingCount > 99
                          ? '99+'
                          : '${widget.pendingCount}',
                      style: SuchiTheme.monoLabel.copyWith(
                        color: colors.onAccent,
                        fontSize: 8,
                      ),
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
