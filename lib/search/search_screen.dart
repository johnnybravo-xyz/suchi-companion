import 'dart:async';

import 'package:flutter/material.dart';

import '../api/api_error.dart';
import '../api/api_models.dart';
import '../api/suchi_client.dart';
import '../auth/account_identity.dart';
import '../auth/session_controller.dart';
import '../documents/thumbnail_cache.dart';
import '../l10n/document_languages.dart';
import '../l10n/l10n.dart';
import '../theme/suchi_theme.dart';
import '../widgets/language_picker.dart';
import '../widgets/suchi_widgets.dart';
import 'saved_views.dart';
import 'view_coverage.dart';

class SearchScreen extends StatefulWidget {
  const SearchScreen({
    required this.client,
    required this.session,
    required this.cache,
    required this.onOpenDocument,
    required this.onOpenSavedView,
    this.onOpenResults,
    this.onOpenPassage,
    this.savedViews,
    this.focusRequest,
    this.active = true,
    this.now = DateTime.now,
    super.key,
  });

  final SuchiClient client;
  final SessionController session;
  final ThumbnailMemoryCache cache;
  final ValueChanged<int> onOpenDocument;
  final void Function(int id, List<int> ids)? onOpenResults;
  final void Function(SearchHit hit, String term)? onOpenPassage;
  final ValueChanged<SavedView> onOpenSavedView;
  final SavedViewController? savedViews;

  /// Whether the IndexedStack currently displays Search.
  final bool active;
  final DateTime Function() now;

  /// A Documents shortcut request; ordinary tab selection leaves this null.
  final int? focusRequest;

  @override
  State<SearchScreen> createState() => _SearchScreenState();
}

class _SearchScreenState extends State<SearchScreen> {
  final _query = TextEditingController();
  final _focusNode = FocusNode();
  final _scroll = ScrollController(keepScrollOffset: false);
  String _text = '';
  String? _language;
  bool _composing = false;
  Timer? _debounce;
  List<SearchHit> _results = const [];
  ApiException? _error;
  bool _loading = false;
  bool _loadingMore = false;
  bool _hasMore = false;
  int _page = 0;
  int _generation = 0;
  int _identityGeneration = 0;
  AccountIdentity? _identity;
  bool _showAll = false;
  final _summaries = <(int, DateTimeRange), Future<TrackerSummary>>{};
  late final AppLifecycleListener _lifecycle;
  Timer? _rollover;
  late DateTime _month;

  bool get _hasSearch => _text.isNotEmpty || _language != null;
  bool get _sameAccount =>
      mounted &&
      _identity != null &&
      _identity == widget.session.identity &&
      identical(widget.session.client, widget.client);

  @override
  void initState() {
    super.initState();
    _query.addListener(_queryChanged);
    _scroll.addListener(_onScroll);
    _identity = _currentIdentity;
    widget.session.addListener(_sessionChanged);
    widget.savedViews?.addListener(_savedViewsChanged);
    _month = widget.now();
    _lifecycle = AppLifecycleListener(onResume: _syncMonth);
    _syncMonth();
  }

  void _syncMonth() {
    _rollover?.cancel();
    if (!widget.active || widget.savedViews == null) return;
    final now = widget.now();
    if (!DateUtils.isSameMonth(_month, now)) {
      setState(() {
        _month = now;
        _summaries.clear();
      });
    }
    final next = DateTime(now.year, now.month + 1);
    _rollover = Timer(next.difference(now), _syncMonth);
  }

  @override
  void didUpdateWidget(covariant SearchScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.session != widget.session) {
      oldWidget.session.removeListener(_sessionChanged);
      widget.session.addListener(_sessionChanged);
    }
    if (oldWidget.session != widget.session ||
        oldWidget.client != widget.client) {
      _resetAccount();
    }
    if (oldWidget.savedViews != widget.savedViews) {
      _summaries.clear();
      oldWidget.savedViews?.removeListener(_savedViewsChanged);
      widget.savedViews?.addListener(_savedViewsChanged);
    }
    if (oldWidget.active != widget.active ||
        oldWidget.savedViews != widget.savedViews) {
      _syncMonth();
    }
    if (!oldWidget.active && widget.active) {
      final savedViews = widget.savedViews;
      if (savedViews != null && !savedViews.loading && !savedViews.saving) {
        unawaited(savedViews.reload());
      }
    }
    if (!widget.active) {
      _focusNode.unfocus();
    } else if (widget.focusRequest != null &&
        widget.focusRequest != oldWidget.focusRequest) {
      final request = widget.focusRequest;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted &&
            widget.active &&
            widget.focusRequest == request &&
            widget.session.user != null) {
          _focusNode.requestFocus();
        }
      });
    }
  }

  @override
  void dispose() {
    _generation++;
    _rollover?.cancel();
    _lifecycle.dispose();
    _debounce?.cancel();
    _query.dispose();
    _focusNode.dispose();
    _scroll.dispose();
    widget.session.removeListener(_sessionChanged);
    widget.savedViews?.removeListener(_savedViewsChanged);
    super.dispose();
  }

  AccountIdentity? get _currentIdentity => widget.session.identity;

  void _sessionChanged() {
    if (_currentIdentity != _identity ||
        widget.client != widget.session.client) {
      _resetAccount();
    }
  }

  void _resetAccount() {
    _identity = _currentIdentity;
    _identityGeneration++;
    _summaries.clear();
    _showAll = false;
    _focusNode.unfocus();
    _language = null;
    _text = '';
    _composing = false;
    _query.clear();
    _reload();
  }

  void _savedViewsChanged() {
    if (widget.savedViews!.loading) _summaries.clear();
    if (mounted) setState(() {});
  }

  String get _searchQuery =>
      _language == null ? _text : '$_text lang:$_language'.trimLeft();

  void _coverage({
    SavedView? view,
    List<SavedView>? compare,
    CoverageOverview? overview,
  }) {
    if (!_sameAccount || _composing) return;
    _focusNode.unfocus();
    showViewCoverage(
      context,
      view: view,
      compare: compare,
      overview: overview,
      query: view == null && compare == null ? _searchQuery : null,
      client: widget.client,
      session: widget.session,
      onOpenDocument: widget.onOpenDocument,
    );
  }

  Future<void> _saveView() async {
    final savedViews = widget.savedViews;
    if (!_sameAccount ||
        !_hasSearch ||
        _composing ||
        savedViews == null ||
        !savedViews.ready) {
      return;
    }
    final query = _searchQuery;
    final identityGeneration = _identityGeneration;
    final choice = await showDialog<({String name, CoverageWindow? coverage})>(
      context: context,
      builder: (context) => const _SaveViewDialog(),
    );
    if (!_sameAccount ||
        choice == null ||
        identityGeneration != _identityGeneration ||
        savedViews != widget.savedViews) {
      return;
    }
    final saved = await savedViews.save(
      name: choice.name,
      query: query,
      coverage: choice.coverage,
    );
    if (mounted &&
        !saved &&
        identityGeneration == _identityGeneration &&
        savedViews.errorMessage != null) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(savedViews.errorMessage!(context.l10n))),
      );
    }
  }

  Future<void> _removeView(SavedView view) async {
    final savedViews = widget.savedViews;
    if (savedViews == null || !savedViews.ready) return;
    final identityGeneration = _identityGeneration;
    final removed = await savedViews.remove(view.id);
    if (mounted &&
        !removed &&
        identityGeneration == _identityGeneration &&
        savedViews == widget.savedViews &&
        savedViews.errorMessage != null) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(savedViews.errorMessage!(context.l10n))),
      );
    }
  }

  Future<void> _pickLanguage() async {
    if (!_sameAccount) return;
    final identityGeneration = _identityGeneration;
    _focusNode.unfocus();
    final code = await showLanguagePicker(
      context,
      client: widget.client,
      session: widget.session,
      archiveOnly: true,
      selected: {?_language},
    );
    if (!_sameAccount ||
        _identityGeneration != identityGeneration ||
        code == null ||
        code == _language) {
      return;
    }
    _language = code;
    _reload();
  }

  void _queryChanged() {
    final value = _query.value;
    final text = value.text.trim();
    final composing = !value.composing.isCollapsed;
    if (text == _text && composing == _composing) return;
    _text = text;
    _composing = composing;
    _reload(debounce: true);
  }

  void _reload({bool debounce = false}) {
    _debounce?.cancel();
    final generation = ++_generation;
    setState(() {
      _loading = _hasSearch || _composing;
      if (!_loading) _results = const [];
      _error = null;
      _loadingMore = false;
      _hasMore = false;
      _page = 0;
    });
    if (!_hasSearch || _composing) return;
    if (debounce) {
      _debounce = Timer(
        const Duration(milliseconds: 320),
        () => _search(1, generation),
      );
    } else {
      _search(1, generation);
    }
  }

  void _onScroll() {
    if (_scroll.position.extentAfter < 260 &&
        _hasMore &&
        _error == null &&
        !_loadingMore) {
      _search(_page + 1, _generation);
    }
  }

  Future<void> _search(int page, int generation) async {
    if (!_sameAccount || generation != _generation) return;
    if (page > 1) {
      setState(() {
        _loadingMore = true;
        _error = null;
      });
    }
    try {
      final response = await widget.client.search(
        query: _text,
        language: _language,
        page: page,
        pageSize: 25,
      );
      if (!_sameAccount || generation != _generation) return;
      if (page == 1 && _scroll.hasClients) _scroll.jumpTo(0);
      setState(() {
        _results = page == 1
            ? response.results
            : [..._results, ...response.results];
        _page = page;
        _hasMore = response.next != null;
      });
    } on ApiException catch (error) {
      if (!_sameAccount || generation != _generation) return;
      if (error.expiresSession) widget.session.expire(error);
      setState(() {
        if (page == 1) _results = const [];
        _error = error;
      });
    } finally {
      if (_sameAccount && generation == _generation) {
        setState(() {
          _loading = false;
          _loadingMore = false;
        });
      }
    }
  }

  void _openResult(SearchHit hit, int generation) {
    if (!_sameAccount || _loading || generation != _generation) return;
    final open = widget.onOpenResults;
    if (open == null) {
      widget.onOpenDocument(hit.id);
    } else {
      open(hit.id, [for (final result in _results) result.id]);
    }
  }

  @override
  Widget build(BuildContext context) => !_sameAccount
      ? const SizedBox.shrink()
      : SafeArea(
          bottom: false,
          child: LayoutBuilder(
            builder: (context, constraints) {
              final compact = constraints.maxHeight < 380;
              return Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (!compact) SuchiPageHeader(session: widget.session),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(17, 4, 17, 12),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        if (!compact) ...[
                          Text(
                            context.l10n.search,
                            style: Theme.of(context).textTheme.headlineMedium,
                          ),
                          const SizedBox(height: 12),
                        ],
                        TextField(
                          key: const ValueKey('archive-search'),
                          controller: _query,
                          focusNode: _focusNode,
                          keyboardType: TextInputType.text,
                          textInputAction: TextInputAction.search,
                          decoration: InputDecoration(
                            hintText: context.l10n.searchHint,
                            prefixIcon: const Icon(Icons.search),
                            suffixIcon: _text.isEmpty
                                ? null
                                : IconButton(
                                    tooltip: context.l10n.searchClear,
                                    onPressed: _query.clear,
                                    icon: const Icon(Icons.close),
                                  ),
                          ),
                        ),
                        const SizedBox(height: 4),
                        Row(
                          children: [
                            Flexible(
                              child: InputChip(
                                avatar: const Icon(Icons.translate, size: 18),
                                label: Text(
                                  _language == null
                                      ? context.l10n.language
                                      : context.l10n.languageLabel(_language!),
                                  overflow: TextOverflow.ellipsis,
                                ),
                                selected: _language != null,
                                showCheckmark: false,
                                onPressed: _pickLanguage,
                                deleteButtonTooltipMessage:
                                    context.l10n.searchClearLanguage,
                                onDeleted: _language == null
                                    ? null
                                    : () {
                                        _language = null;
                                        _reload();
                                      },
                              ),
                            ),
                            if (_hasSearch)
                              IconButton(
                                tooltip: context.l10n.searchCheckMonths,
                                onPressed: _composing
                                    ? null
                                    : () => _coverage(),
                                icon: const Icon(Icons.calendar_month_outlined),
                              ),
                            if (widget.savedViews != null && _hasSearch)
                              IconButton(
                                key: const ValueKey('save-view'),
                                tooltip: context.l10n.searchSaveView,
                                onPressed:
                                    widget.savedViews!.ready && !_composing
                                    ? _saveView
                                    : null,
                                icon: const Icon(Icons.bookmark_add_outlined),
                              ),
                          ],
                        ),
                      ],
                    ),
                  ),
                  Expanded(child: _body(constraints.maxWidth)),
                ],
              );
            },
          ),
        );

  Future<TrackerSummary> _summary(SavedView entry, DateTimeRange window) async {
    final generation = _identityGeneration;
    final first = window.start;
    final last = window.end;
    final month = _month;
    Future<CoverageCounts> loadYear(int year) async {
      try {
        return await widget.client.viewCoverage(
          viewId: entry.id,
          year: year,
          basis: entry.filter!.coverage!.basis,
        );
      } on ApiException catch (error) {
        // Future.wait only reports the first error, which may not be a 401.
        if (error.expiresSession &&
            _sameAccount &&
            generation == _identityGeneration) {
          await widget.session.expire(error);
        }
        rethrow;
      }
    }

    // v0.8 returns January–December, even if a start month is supplied.
    final years = await Future.wait([
      for (var year = first.year; year <= last.year; year++) loadYear(year),
    ]);
    final months = [
      for (var i = 0; i < years.length; i++)
        ...years[i].months.getRange(
          i == 0 ? first.month - 1 : 0,
          i == years.length - 1 ? last.month : 12,
        ),
    ];
    final finished = DateUtils.monthDelta(first, month).clamp(0, months.length);
    final gaps = [
      for (var i = 0; i < finished; i++)
        if (months[i] == 0) DateTime(first.year, first.month + i),
    ];
    final focus =
        gaps.firstOrNull ??
        (finished == 0
            ? first
            : DateTime(first.year, first.month + finished - 1));
    return (
      months: months,
      finished: finished,
      gaps: gaps,
      focus: (year: focus.year, counts: years[focus.year - first.year]),
    );
  }

  Widget _viewTitle(SavedView entry) {
    final title = Text(
      entry.name,
      style: Theme.of(context).textTheme.titleMedium,
    );
    if (entry.ownerId == null) return title;
    return Row(
      children: [
        Flexible(child: title),
        const SizedBox(width: 6),
        Tooltip(
          message: context.l10n.searchShared,
          child: Icon(
            Icons.people_outline,
            size: 17,
            color: SuchiColors.of(context).muted,
          ),
        ),
      ],
    );
  }

  Widget _tracker(SavedView entry) {
    final range = entry.filter!.coverage!;
    final window = trackerWindow(range, _month);
    final generation = _identityGeneration;
    final searches = widget.savedViews!;
    final key = (entry.id, window);
    return FutureBuilder<TrackerSummary>(
      key: ObjectKey(entry),
      future: widget.active && !searches.loading
          ? _summaries.putIfAbsent(key, () => _summary(entry, window))
          : null,
      builder: (context, snapshot) {
        final summary = snapshot.connectionState == ConnectionState.done
            ? snapshot.data
            : null;
        return InkWell(
          key: ValueKey('tracker-${entry.id}'),
          onTap: () => _coverage(view: entry, overview: summary?.focus),
          child: Row(
            children: [
              Expanded(
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(15, 14, 0, 14),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      _viewTitle(entry),
                      const SizedBox(height: 5),
                      coverageSummary(
                        context,
                        window,
                        range.basis,
                        summary,
                        failed: snapshot.hasError,
                      ),
                    ],
                  ),
                ),
              ),
              PopupMenuButton<String>(
                tooltip: context.l10n.searchActionsForView(entry.name),
                icon: const Icon(Icons.more_horiz, size: 20),
                onSelected: (action) {
                  if (!_sameAccount || generation != _identityGeneration) {
                    return;
                  }
                  if (action == 'open') {
                    widget.onOpenSavedView(entry);
                  } else if (action == 'delete') {
                    _removeView(entry);
                  }
                },
                itemBuilder: (_) => [
                  PopupMenuItem(
                    value: 'open',
                    child: Text(context.l10n.searchOpenDocuments),
                  ),
                  if (entry.ownerId == null)
                    PopupMenuItem(
                      value: 'delete',
                      enabled: searches.ready,
                      child: Text(context.l10n.searchDeleteView),
                    ),
                ],
              ),
            ],
          ),
        );
      },
    );
  }

  Widget _body(double width) {
    final colors = SuchiColors.of(context);
    final searches = widget.savedViews;
    final identityGeneration = _identityGeneration;
    if (!_hasSearch && !_composing) {
      final tracked = [
        if (searches != null)
          for (final view in searches.entries)
            if (view.filter?.coverage != null) view,
      ];
      final minWidth = MediaQuery.textScalerOf(context).scale(15) * 20;
      final columns = ((width - 34) / minWidth).floor().clamp(1, 3);
      final limit = columns == 1 ? 3 : columns * 2;
      final overflow = tracked.length > limit;
      final count = overflow && !_showAll ? limit : tracked.length;
      const corner = Radius.circular(17);
      return ListView(
        padding: const EdgeInsets.fromLTRB(17, 5, 17, 28),
        children: [
          Text(
            context.l10n.searchHelp,
            style: Theme.of(context).textTheme.bodyMedium
                ?.copyWith(color: colors.muted),
          ),
          if (searches != null) ...[
            const SizedBox(height: 18),
            Wrap(
              alignment: WrapAlignment.spaceBetween,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                SectionLabel(context.l10n.recurringDocuments),
                if (tracked.isNotEmpty)
                  TextButton.icon(
                    onPressed: () => _coverage(compare: tracked),
                    icon: const Icon(Icons.view_week_outlined, size: 18),
                    label: Text(context.l10n.compareAll),
                  ),
              ],
            ),
            // Keep rows in the scrollable so expanding a long list only loads nearby trackers.
            for (var i = 0; i < count; i += columns)
              Builder(
                builder: (context) {
                  final last = i + columns >= count;
                  return Material(
                    color: colors.surface,
                    borderRadius: BorderRadius.vertical(
                      top: i == 0 ? corner : Radius.zero,
                      bottom: last ? corner : Radius.zero,
                    ),
                    clipBehavior: Clip.antiAlias,
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        if (i > 0) Divider(height: 1, color: colors.line),
                        if (columns == 1)
                          _tracker(tracked[i])
                        else
                          IntrinsicHeight(
                            child: Row(
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              children: [
                                for (
                                  var j = i;
                                  j < i + columns && j < count;
                                  j++
                                ) ...[
                                  if (j > i)
                                    VerticalDivider(
                                      width: 1,
                                      color: colors.line,
                                    ),
                                  Expanded(child: _tracker(tracked[j])),
                                ],
                              ],
                            ),
                          ),
                        if (last && overflow) ...[
                          Divider(height: 1, color: colors.line),
                          TextButton.icon(
                            onPressed: () =>
                                setState(() => _showAll = !_showAll),
                            iconAlignment: IconAlignment.end,
                            icon: Icon(
                              _showAll ? Icons.expand_less : Icons.expand_more,
                              size: 18,
                            ),
                            label: Text(
                              _showAll
                                  ? context.l10n.searchShowFewer
                                  : context.l10n.searchShowViews(
                                      tracked.length,
                                    ),
                            ),
                          ),
                        ],
                      ],
                    ),
                  );
                },
              ),
            const SizedBox(height: 22),
            SectionLabel(context.l10n.savedViews),
            const SizedBox(height: 8),
            Text(
              context.l10n.searchViewsSynced,
              style: TextStyle(color: colors.muted),
            ),
            const SizedBox(height: 12),
            if (searches.errorMessage case final message?) ...[
              InlineError(
                message: message(context.l10n),
                onRetry: searches.reload,
              ),
              const SizedBox(height: 12),
            ],
            if (searches.loading) ...[
              const LinearProgressIndicator(),
              const SizedBox(height: 12),
            ],
            if (searches.entries.length == tracked.length &&
                !searches.loading &&
                searches.errorMessage == null)
              Text(
                context.l10n.searchNoSavedViews,
                style: TextStyle(color: colors.muted),
              ),
            for (final entry in searches.entries.where(
              (entry) => entry.filter?.coverage == null,
            ))
              Padding(
                padding: const EdgeInsets.only(bottom: 9),
                child: SuchiCard(
                  padding: const EdgeInsets.fromLTRB(14, 8, 4, 8),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Expanded(
                        child: InkWell(
                          key: ValueKey('saved-view-${entry.id}'),
                          onTap: () {
                            if (_sameAccount &&
                                identityGeneration == _identityGeneration) {
                              widget.onOpenSavedView(entry);
                            }
                          },
                          child: Padding(
                            padding: const EdgeInsets.symmetric(vertical: 8),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                _viewTitle(entry),
                                const SizedBox(height: 4),
                                Text(
                                  entry.available
                                      ? _filterSummary(
                                          context.l10n,
                                          entry.filter!,
                                        )
                                      : context.l10n.searchViewUnavailable,
                                  style: TextStyle(
                                    color: entry.available
                                        ? colors.muted
                                        : Theme.of(context).colorScheme.error,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                      if (entry.ownerId == null)
                        IconButton(
                          tooltip: context.l10n.searchDeleteNamedView(
                            entry.name,
                          ),
                          onPressed: searches.ready
                              ? () => _removeView(entry)
                              : null,
                          icon: const Icon(Icons.delete_outline, size: 21),
                        ),
                    ],
                  ),
                ),
              ),
          ],
        ],
      );
    }
    if (_loading && _results.isEmpty) {
      return ListView(
        padding: const EdgeInsets.symmetric(horizontal: 17),
        children: const [ListSkeleton(rows: 4)],
      );
    }
    final error = _error;
    if (error != null && _results.isEmpty) {
      return ListView(
        padding: const EdgeInsets.symmetric(horizontal: 17),
        children: [
          InlineError(
            message: error.statusCode == 400
                ? context.l10n.searchRejected
                : context.l10n.apiMessage(
                    error,
                    fallback: context.l10n.searchLoadFailed,
                  ),
            requestId: error.requestId,
            onRetry: _reload,
          ),
        ],
      );
    }
    if (_results.isEmpty) {
      return ListView(
        children: [
          EmptyState(
            title: context.l10n.noMatches,
            message: context.l10n.searchNoMatchesHelp,
            icon: Icons.search_off,
          ),
        ],
      );
    }
    return ExcludeFocus(
      excluding: _loading,
      child: ExcludeSemantics(
        excluding: _loading,
        child: IgnorePointer(
          ignoring: _loading,
          child: Opacity(opacity: _loading ? .5 : 1, child: _resultList(error)),
        ),
      ),
    );
  }

  Widget _resultList(ApiException? error) {
    final generation = _generation;
    final openPassage = widget.onOpenPassage;
    return ListView.builder(
      controller: _scroll,
      padding: const EdgeInsets.fromLTRB(17, 0, 17, 28),
      itemCount: _results.length + 2,
      itemBuilder: (context, index) {
        if (index == 0) {
          return Padding(
            padding: const EdgeInsets.fromLTRB(2, 0, 2, 9),
            child: SectionLabel(
              context.l10n.searchResultCount(_results.length),
            ),
          );
        }
        final resultIndex = index - 1;
        if (resultIndex < _results.length) {
          final hit = _results[resultIndex];
          return _SearchRow(
            hit: hit,
            client: widget.client,
            cache: widget.cache,
            onTap: () => _openResult(hit, generation),
            onPassage: openPassage == null
                ? null
                : (term) {
                    if (_sameAccount &&
                        !_loading &&
                        generation == _generation) {
                      openPassage(hit, term);
                    }
                  },
            onUnauthorized: widget.session.expire,
          );
        }
        if (_loadingMore) {
          return const Padding(
            padding: EdgeInsets.all(18),
            child: Center(child: CircularProgressIndicator()),
          );
        }
        if (error != null) {
          return Padding(
            padding: const EdgeInsets.only(top: 4),
            child: InlineError(
              message: context.l10n.apiMessage(
                error,
                fallback: context.l10n.searchLoadMoreFailed,
              ),
              requestId: error.requestId,
              onRetry: () => _search(_page + 1, generation),
            ),
          );
        }
        if (_hasMore) {
          return Center(
            child: TextButton(
              onPressed: () => _search(_page + 1, generation),
              child: Text(context.l10n.loadMore),
            ),
          );
        }
        return const SizedBox.shrink();
      },
    );
  }
}

String _filterSummary(AppLocalizations l10n, SavedViewFilter filter) {
  final parts = <String>[
    if (filter.query?.trim().isNotEmpty == true) filter.query!.trim(),
    if (filter.version == 'older') l10n.searchOlderVersions,
    if (filter.version == 'all') l10n.searchAllVersions,
    if (filter.documentIds.isNotEmpty)
      l10n.searchSelectedDocuments(filter.documentIds.length),
    if (filter.jdCategoryId case final id?) l10n.searchJdCategory(id),
    if (filter.tagIds.isNotEmpty) l10n.searchTagCount(filter.tagIds.length),
    if (filter.correspondentIds.isNotEmpty)
      l10n.searchCorrespondentCount(filter.correspondentIds.length),
    if (filter.sensitivity?.isNotEmpty == true)
      l10n.sensitivityLabel(filter.sensitivity!),
  ];
  return parts.isEmpty ? l10n.allDocuments : parts.join(' · ');
}

class _SaveViewDialog extends StatefulWidget {
  const _SaveViewDialog();

  @override
  State<_SaveViewDialog> createState() => _SaveViewDialogState();
}

class _SaveViewDialogState extends State<_SaveViewDialog> {
  final _name = TextEditingController();
  bool _track = false;
  int _year = DateTime.now().year;
  String _basis = 'document';

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  void _save() {
    final name = _name.text.trim();
    if (name.isEmpty) return;
    final CoverageWindow? coverage = _track
        ? (from: '$_year-01', to: '$_year-12', basis: _basis)
        : null;
    Navigator.of(context).pop((name: name, coverage: coverage));
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: Text(context.l10n.searchSaveView),
    scrollable: true,
    content: Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        TextField(
          key: const ValueKey('saved-view-name'),
          controller: _name,
          autofocus: true,
          textCapitalization: TextCapitalization.sentences,
          textInputAction: TextInputAction.done,
          decoration: InputDecoration(labelText: context.l10n.name),
          onChanged: (_) => setState(() {}),
          onSubmitted: (_) => _save(),
        ),
        CheckboxListTile(
          contentPadding: EdgeInsets.zero,
          title: Text(context.l10n.searchTrackGaps),
          value: _track,
          onChanged: (value) {
            FocusScope.of(context).unfocus();
            setState(() => _track = value!);
          },
        ),
        if (_track) ...[
          Text(context.l10n.searchTrackGapsHelp),
          CoverageControls(
            year: _year,
            basis: _basis,
            onYear: (year) => setState(() => _year = year),
            onBasis: (basis) => setState(() => _basis = basis),
          ),
        ],
      ],
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.of(context).pop(),
        child: Text(context.l10n.cancel),
      ),
      FilledButton(
        onPressed: _name.text.trim().isEmpty ? null : _save,
        child: Text(context.l10n.save),
      ),
    ],
  );
}

class _SearchRow extends StatelessWidget {
  const _SearchRow({
    required this.hit,
    required this.client,
    required this.cache,
    required this.onTap,
    required this.onPassage,
    required this.onUnauthorized,
  });

  final SearchHit hit;
  final SuchiClient client;
  final ThumbnailMemoryCache cache;
  final VoidCallback onTap;
  final void Function(ApiException error) onUnauthorized;
  final ValueChanged<String>? onPassage;

  Widget _excerpt(BuildContext context) {
    final colors = SuchiColors.of(context);
    final spans = sanitizedHighlightSpans(
      hit.snippet.trim(),
      highlightStyle: TextStyle(
        color: colors.ink,
        backgroundColor: colors.manila,
        fontWeight: FontWeight.w700,
      ),
    );
    final open = onPassage;
    final term = spans
        .whereType<TextSpan>()
        .where((span) => span.style != null && span.text!.trim().isNotEmpty)
        .firstOrNull
        ?.text
        ?.trim();
    if (open != null && term != null) {
      spans.add(
        WidgetSpan(
          alignment: PlaceholderAlignment.baseline,
          baseline: TextBaseline.alphabetic,
          // WidgetSpan already scales its child with the surrounding text.
          child: TextButton.icon(
            onPressed: () => open(term),
            style: TextButton.styleFrom(
              textStyle: Theme.of(context).textTheme.labelLarge
                  ?.copyWith(fontSize: 13),
              iconAlignment: IconAlignment.end,
              padding: const EdgeInsets.fromLTRB(6, 2, 4, 22),
              minimumSize: const Size(44, 44),
              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
            ),
            icon: const Icon(Icons.north_east, size: 14),
            label: Text(
              context.l10n.detailFindInText,
              textScaler: TextScaler.noScaling,
            ),
          ),
        ),
      );
    }
    return Text.rich(
      TextSpan(children: spans),
      style: Theme.of(context).textTheme.bodySmall
          ?.copyWith(fontSize: 13, height: 1.5),
    );
  }

  @override
  Widget build(BuildContext context) => Ink(
    decoration: BoxDecoration(
      border: Border(bottom: BorderSide(color: SuchiColors.of(context).line)),
    ),
    child: InkWell(
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.only(top: 16, bottom: 12),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            DocumentThumb(
              client: client,
              cache: cache,
              documentId: hit.id,
              sensitive: hit.isSensitive,
              onUnauthorized: onUnauthorized,
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Expanded(
                        child: Text(
                          hit.title,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: Theme.of(context).textTheme.titleMedium,
                        ),
                      ),
                      Icon(
                        Icons.chevron_right,
                        size: 20,
                        color: SuchiColors.of(context).muted,
                      ),
                    ],
                  ),
                  const SizedBox(height: 5),
                  if (hit.isSensitive)
                    Row(
                      children: [
                        Icon(
                          Icons.lock_outline,
                          size: 14,
                          color: SuchiColors.of(context).muted,
                        ),
                        const SizedBox(width: 5),
                        Flexible(
                          child: Text(
                            context.l10n.searchExcerptHidden(
                              context.l10n.sensitivityLabel(hit.sensitivity),
                            ),
                            style: Theme.of(context).textTheme.bodySmall,
                          ),
                        ),
                      ],
                    )
                  else if (hit.snippet.isNotEmpty)
                    _excerpt(context),
                ],
              ),
            ),
          ],
        ),
      ),
    ),
  );
}

List<InlineSpan> sanitizedHighlightSpans(
  String snippet, {
  required TextStyle highlightStyle,
}) {
  final spans = <InlineSpan>[];
  final tags = RegExp(r'</?mark>');
  var cursor = 0;
  var highlighted = false;
  for (final match in tags.allMatches(snippet)) {
    if (match.start > cursor) {
      spans.add(
        TextSpan(
          text: snippet.substring(cursor, match.start),
          style: highlighted && match.group(0) == '</mark>'
              ? highlightStyle
              : null,
        ),
      );
    }
    highlighted = match.group(0) == '<mark>';
    cursor = match.end;
  }
  if (cursor < snippet.length) {
    spans.add(TextSpan(text: snippet.substring(cursor)));
  }
  return spans;
}
