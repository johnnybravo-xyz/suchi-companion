import 'package:flutter/material.dart';

import '../api/api_error.dart';
import '../api/api_models.dart';
import '../api/suchi_client.dart';
import '../approvals/approvals_controller.dart';
import '../auth/session_controller.dart';
import '../documents/document_list_mode.dart';
import '../documents/jd_category_store.dart';
import '../documents/jd_index.dart';
import '../documents/thumbnail_cache.dart';
import '../theme/suchi_theme.dart';
import '../widgets/suchi_widgets.dart';

class InboxScreen extends StatefulWidget {
  const InboxScreen({
    required this.client,
    required this.session,
    required this.cache,
    required this.categories,
    required this.onOpenDocument,
    required this.listMode,
    this.onOpenResults,
    this.refreshRevision = 0,
    this.onInitialLoadComplete,
    this.approvals,
    this.onOpenApprovals,
    super.key,
  });

  final SuchiClient client;
  final SessionController session;
  final ThumbnailMemoryCache cache;
  final JdCategoryStore categories;
  final ValueChanged<int> onOpenDocument;
  final void Function(int id, List<int> ids)? onOpenResults;
  final DocumentListMode listMode;
  final int refreshRevision;
  final ApprovalsController? approvals;
  final VoidCallback? onOpenApprovals;

  /// True only when the first Inbox load succeeded with no documents.
  final ValueChanged<bool>? onInitialLoadComplete;

  @override
  State<InboxScreen> createState() => _InboxScreenState();
}

class _InboxScreenState extends State<InboxScreen> {
  final ScrollController _scroll = ScrollController();
  List<DocumentSummary> _documents = const [];
  final Set<int> _mutating = {};
  ApiException? _error;
  String? _configurationError;
  bool _loading = true;
  bool _loadingMore = false;
  bool _hasMore = false;
  int _count = 0;
  int _page = 0;
  int _generation = 0;
  bool _initialLoadCompleted = false;
  ({int id, int index})? _filedAway;

  @override
  void initState() {
    super.initState();
    _scroll.addListener(_onScroll);
    widget.categories.filed.addListener(_filingChanged);
    _initialize();
  }

  @override
  void didUpdateWidget(covariant InboxScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.categories != widget.categories) {
      oldWidget.categories.filed.removeListener(_filingChanged);
      widget.categories.filed.addListener(_filingChanged);
      _filedAway = null;
    }
    if (oldWidget.client != widget.client) {
      _mutating.clear();
      _initialize();
      if (_scroll.hasClients) _scroll.jumpTo(0);
    } else if (oldWidget.refreshRevision != widget.refreshRevision) {
      _refreshInbox();
      if (_scroll.hasClients) _scroll.jumpTo(0);
    }
  }

  @override
  void dispose() {
    _generation++;
    widget.categories.filed.removeListener(_filingChanged);
    _scroll.dispose();
    super.dispose();
  }

  void _onScroll() {
    if (_scroll.position.extentAfter < 280) _loadMore();
  }

  Future<void> _initialize() async {
    final generation = ++_generation;
    setState(() {
      _loading = true;
      _loadingMore = false;
      _hasMore = false;
      _page = 0;
      _count = 0;
      _documents = const [];
      _error = null;
      _configurationError = null;
    });
    await widget.categories.load();
    if (!mounted || generation != _generation) return;
    final category = widget.categories.inboxCategory;
    if (category == null) {
      setState(() {
        _loading = false;
        _configurationError = widget.categories.error == null
            ? 'This Suchi server does not define Inbox category 49.'
            : null;
        _error = widget.categories.error;
      });
      _completeInitialLoad(false);
      return;
    }
    await _loadDocuments(
      generation: generation,
      categoryId: category.id,
      reset: true,
    );
    if (mounted && generation == _generation) {
      final approvals = widget.approvals;
      _completeInitialLoad(
        _error == null &&
            _count == 0 &&
            _documents.isEmpty &&
            !(approvals?.loading ?? false) &&
            !(approvals?.hasPending ?? false),
      );
    }
  }

  void _completeInitialLoad(bool empty) {
    if (_initialLoadCompleted) return;
    _initialLoadCompleted = true;
    widget.onInitialLoadComplete?.call(empty);
  }

  Future<void> _refresh() async {
    await Future.wait([
      _refreshInbox(),
      if (widget.approvals case final approvals?) approvals.reload(),
    ]);
  }

  Future<void> _refreshInbox() async {
    final generation = ++_generation;
    setState(() {
      _loading = true;
      _loadingMore = false;
      _error = null;
    });
    final category = widget.categories.inboxCategory;
    if (category == null) {
      await widget.categories.load(force: true);
      if (!mounted || generation != _generation) return;
      return _initialize();
    }
    await _loadDocuments(
      generation: generation,
      categoryId: category.id,
      reset: true,
    );
  }

  Future<void> _loadDocuments({
    required int generation,
    required int categoryId,
    required bool reset,
  }) async {
    if (!reset && (_loading || _loadingMore || !_hasMore)) return;
    if (!reset) {
      setState(() {
        _loadingMore = true;
        _error = null;
      });
    }
    final requestedPage = reset ? 1 : _page + 1;
    try {
      final response = await widget.client.listDocuments(
        page: requestedPage,
        pageSize: 30,
        jdCategoryId: categoryId,
      );
      if (!mounted || generation != _generation) return;
      setState(() {
        _documents = reset
            ? List.unmodifiable(response.results)
            : List.unmodifiable([..._documents, ...response.results]);
        _count = response.count;
        _page = requestedPage;
        _hasMore = response.next != null;
        _error = null;
      });
    } on ApiException catch (error) {
      if (!mounted || generation != _generation) return;
      if (error.expiresSession) widget.session.expire(error);
      setState(() => _error = error);
    } finally {
      if (mounted && generation == _generation) {
        setState(() {
          _loading = false;
          _loadingMore = false;
        });
      }
    }
  }

  Future<void> _loadMore() async {
    final category = widget.categories.inboxCategory;
    if (category == null) return;
    await _loadDocuments(
      generation: _generation,
      categoryId: category.id,
      reset: false,
    );
  }

  bool _current(SuchiClient client) =>
      mounted &&
      widget.client == client &&
      widget.session.client == client &&
      widget.session.state == SessionState.signedIn;

  void _open(DocumentSummary document) {
    if (!_current(widget.client)) return;
    final open = widget.onOpenResults;
    if (open == null) {
      widget.onOpenDocument(document.id);
    } else {
      open(document.id, [for (final item in _documents) item.id]);
    }
  }

  void _filingChanged() {
    if (!_current(widget.categories.client)) return;
    final change = widget.categories.filed.value!;
    final inboxId = widget.categories.inboxCategory?.id;
    if (change.before.jdCategoryId != inboxId &&
        change.after.jdCategoryId != inboxId) {
      return;
    }
    if (_loading) {
      _refreshInbox();
      return;
    }
    final document = change.after;
    final index = _documents.indexWhere((item) => item.id == document.id);
    if (document.jdCategoryId == inboxId) {
      if (index >= 0) return;
      final previous = _filedAway;
      _insert(document, previous?.id == document.id ? previous!.index : 0);
      _filedAway = null;
    } else if (index >= 0) {
      _filedAway = (id: document.id, index: index);
      _remove(document.id);
    }
  }

  void _remove(int id) {
    setState(() {
      _documents = List.unmodifiable(_documents.where((item) => item.id != id));
      _count--;
    });
  }

  void _insert(DocumentSummary document, int index) {
    final restored = [..._documents];
    restored.insert(index.clamp(0, restored.length), document);
    setState(() {
      _documents = restored;
      _count++;
    });
  }

  Future<void> _trash(DocumentSummary document) async {
    final client = widget.client;
    if (!_current(client) ||
        _mutating.contains(document.id) ||
        widget.categories.filing(document.id)) {
      return;
    }
    final index = _documents.indexWhere((item) => item.id == document.id);
    if (index < 0) return;
    setState(() => _mutating.add(document.id));
    try {
      await client.trashDocument(document.id);
      if (!mounted || !_current(client)) return;
      setState(() => _mutating.remove(document.id));
      if (_documents.any((item) => item.id == document.id)) {
        _remove(document.id);
      }
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: const Text('Document moved to Trash.'),
          action: SnackBarAction(
            label: 'Undo',
            onPressed: () => _restore(client, document, index),
          ),
        ),
      );
    } on ApiException catch (error) {
      if (!_current(client)) return;
      if (error.expiresSession) widget.session.expire(error);
      setState(() => _mutating.remove(document.id));
      _showFailure(error, 'The document could not be moved to Trash.');
    }
  }

  Future<void> _restore(
    SuchiClient client,
    DocumentSummary document,
    int index,
  ) async {
    if (!_current(client)) return;
    try {
      await client.restoreDocument(document.id);
      if (!_current(client) ||
          _documents.any((item) => item.id == document.id)) {
        return;
      }
      _insert(document, index);
    } on ApiException catch (error) {
      if (!_current(client)) return;
      if (error.expiresSession) widget.session.expire(error);
      _showFailure(error, 'The document could not be restored.');
    }
  }

  void _showFailure(ApiException error, String fallback) {
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(friendlyApiMessage(error, fallback: fallback))),
    );
  }

  @override
  Widget build(BuildContext context) => SafeArea(
    bottom: false,
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SuchiPageHeader(session: widget.session),
        Padding(
          padding: const EdgeInsets.fromLTRB(17, 4, 17, 14),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Inbox',
                      style: Theme.of(context).textTheme.headlineMedium,
                    ),
                    const SizedBox(height: 5),
                    Text(
                      _documents.isEmpty
                          ? 'Everything has a home.'
                          : 'A few things need a home.',
                      style: Theme.of(context).textTheme.bodySmall,
                    ),
                  ],
                ),
              ),
              QuietBadge('$_count waiting'),
            ],
          ),
        ),
        Expanded(child: _body()),
      ],
    ),
  );

  Widget _body() {
    final approvals = widget.approvals;
    return ListenableBuilder(
      listenable: Listenable.merge([widget.categories, approvals]),
      builder: (context, _) => _bodyFor(
        approvals != null &&
                approvals.hasPending &&
                widget.onOpenApprovals != null
            ? approvals
            : null,
      ),
    );
  }

  Widget _bodyFor(ApprovalsController? approvals) {
    final approvalCard = approvals == null ? null : _approvalCard(approvals);
    if (_loading && _documents.isEmpty) {
      return ListView(
        padding: const EdgeInsets.symmetric(horizontal: 17),
        children: [
          ?approvalCard,
          ListSkeleton(rows: 4, mode: widget.listMode),
        ],
      );
    }
    final error = _error;
    if (error != null && _documents.isEmpty) {
      return ListView(
        padding: const EdgeInsets.symmetric(horizontal: 17),
        children: [
          ?approvalCard,
          InlineError(
            message: friendlyApiMessage(
              error,
              fallback: 'Inbox could not be loaded.',
            ),
            requestId: error.requestId,
            onRetry: _initialize,
          ),
        ],
      );
    }
    if (_configurationError != null) {
      return ListView(
        padding: const EdgeInsets.symmetric(horizontal: 17),
        children: [
          ?approvalCard,
          InlineError(message: _configurationError!, onRetry: _initialize),
        ],
      );
    }
    if (_documents.isEmpty) {
      return RefreshIndicator(
        onRefresh: _refresh,
        child: ListView(
          padding: const EdgeInsets.symmetric(horizontal: 17),
          children: [
            ?approvalCard,
            const SizedBox(height: 80),
            const EmptyState(
              title: 'Inbox clear',
              message: 'New scans arrive here until you file them.',
              icon: Icons.inbox_outlined,
            ),
          ],
        ),
      );
    }
    return RefreshIndicator(
      onRefresh: _refresh,
      child: ListView.builder(
        controller: _scroll,
        padding: const EdgeInsets.fromLTRB(17, 0, 17, 28),
        itemCount: _documents.length + 2 + (approvalCard == null ? 0 : 1),
        itemBuilder: (context, index) {
          if (approvalCard != null && index == 0) return approvalCard;
          final itemIndex = index - (approvalCard == null ? 0 : 1);
          if (itemIndex < _documents.length) {
            final document = _documents[itemIndex];
            final enabled =
                !_mutating.contains(document.id) &&
                !widget.categories.filing(document.id);
            return Builder(
              key: ValueKey(document.id),
              builder: (context) {
                Future<void> file({required bool keyboard}) =>
                    chooseDocumentFiling(
                      this.context,
                      row: context,
                      store: widget.categories,
                      session: widget.session,
                      document: document.jdCategoryId == null
                          ? document.withCategory(
                              widget.categories.inboxCategory!,
                            )
                          : document,
                      keyboard: keyboard,
                    );
                return Padding(
                  padding: EdgeInsets.only(
                    bottom: switch (widget.listMode) {
                      DocumentListMode.standard => 8,
                      DocumentListMode.compact => 6,
                      DocumentListMode.detailed => 10,
                    },
                  ),
                  child: SuchiCard(
                    child: ClipRRect(
                      borderRadius: BorderRadius.circular(16),
                      child: Dismissible(
                        key: ValueKey('inbox-${document.id}'),
                        direction: !enabled
                            ? DismissDirection.none
                            : DismissDirection.horizontal,
                        confirmDismiss: (direction) async {
                          if (direction == DismissDirection.startToEnd) {
                            await file(keyboard: false);
                          } else {
                            await _trash(document);
                          }
                          return false;
                        },
                        background: _SwipeAction(
                          alignment: Alignment.centerLeft,
                          color: SuchiColors.of(context).success,
                          icon: Icons.drive_file_move_outline,
                          label: 'File',
                        ),
                        secondaryBackground: _SwipeAction(
                          alignment: Alignment.centerRight,
                          color: SuchiColors.of(context).danger,
                          icon: Icons.delete_outline,
                          label: 'Trash',
                        ),
                        child: FilingRow(
                          first: itemIndex == 0,
                          last: itemIndex == _documents.length - 1,
                          onFile: enabled ? file : null,
                          onOpen: () => _open(document),
                          child: IndexRow(
                            document: document,
                            mode: widget.listMode,
                            client: widget.client,
                            cache: widget.cache,
                            enabled: enabled,
                            onTap: () => _open(document),
                            onUnauthorized: widget.session.expire,
                          ),
                        ),
                      ),
                    ),
                  ),
                );
              },
            );
          }
          if (itemIndex == _documents.length) {
            return Padding(
              padding: const EdgeInsets.only(top: 2, bottom: 10),
              child: Text(
                'Swipe right to file · left to trash · Undo either action',
                textAlign: TextAlign.center,
                style: TextStyle(
                  color: SuchiColors.of(context).muted,
                  fontSize: 10.5,
                ),
              ),
            );
          }
          if (_loadingMore) {
            return const Padding(
              padding: EdgeInsets.all(18),
              child: Center(child: CircularProgressIndicator()),
            );
          }
          if (error != null) {
            return InlineError(
              message: friendlyApiMessage(
                error,
                fallback: 'More Inbox items could not be loaded.',
              ),
              requestId: error.requestId,
              onRetry: _loadMore,
            );
          }
          if (_hasMore) {
            return Center(
              child: TextButton(
                onPressed: _loadMore,
                child: const Text('Load more'),
              ),
            );
          }
          return const SizedBox.shrink();
        },
      ),
    );
  }

  Widget _approvalCard(ApprovalsController approvals) {
    final colors = SuchiColors.of(context);
    final count = approvals.approvals.length + approvals.dates.length;
    final label = count == 1
        ? '1 approval needs your review'
        : '$count approvals need your review';
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: SuchiCard(
        color: colors.manila,
        child: InkWell(
          key: const ValueKey('approvals-inbox-card'),
          onTap: widget.onOpenApprovals,
          child: ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 80),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 15, vertical: 12),
              child: Row(
                children: [
                  DecoratedBox(
                    decoration: BoxDecoration(
                      color: colors.surface,
                      borderRadius: BorderRadius.circular(14),
                    ),
                    child: const SizedBox.square(
                      dimension: 48,
                      child: Icon(Icons.fact_check_outlined, size: 24),
                    ),
                  ),
                  const SizedBox(width: 14),
                  Expanded(
                    child: Text(
                      label,
                      style: Theme.of(context).textTheme.titleSmall
                          ?.copyWith(fontWeight: FontWeight.w800),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Icon(Icons.chevron_right, color: colors.muted),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _SwipeAction extends StatelessWidget {
  const _SwipeAction({
    required this.alignment,
    required this.color,
    required this.icon,
    required this.label,
  });

  final Alignment alignment;
  final Color color;
  final IconData icon;
  final String label;

  @override
  Widget build(BuildContext context) => ColoredBox(
    color: color,
    child: Align(
      alignment: alignment,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 20),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, color: SuchiColors.of(context).onAccent),
            const SizedBox(width: 7),
            Text(
              label,
              style: TextStyle(
                color: SuchiColors.of(context).onAccent,
                fontWeight: FontWeight.w700,
              ),
            ),
          ],
        ),
      ),
    ),
  );
}
