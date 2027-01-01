import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import '../api/api_error.dart';
import '../api/api_models.dart';
import '../api/suchi_client.dart';
import '../auth/session_controller.dart';
import '../l10n/l10n.dart';
import '../theme/suchi_theme.dart';
import '../widgets/adaptive_layout.dart';
import '../widgets/suchi_widgets.dart';

Future<void> showViewCoverage(
  BuildContext context, {
  SavedView? view,
  List<SavedView>? compare,
  String? query,
  CoverageOverview? overview,
  required SuchiClient client,
  required SessionController session,
  required void Function(int) onOpenDocument,
}) async {
  final identity = session.identity;
  bool current() =>
      identity != null &&
      session.identity == identity &&
      session.state == SessionState.signedIn &&
      identical(session.client, client);
  if (!current() || view?.available == false) return;
  assert([view, compare, query].nonNulls.length == 1);
  final id = await showModalBottomSheet<int>(
    context: context,
    useRootNavigator: true,
    isScrollControlled: true,
    useSafeArea: true,
    backgroundColor: SuchiColors.of(context).paper,
    sheetAnimationStyle: SuchiMotion.sheetStyle(context),
    builder: (context) => ListenableBuilder(
      listenable: session,
      builder: (context, child) {
        if (current()) return child!;
        final route = ModalRoute.of(context)!;
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (route.isActive) route.navigator!.removeRoute(route);
        });
        return const SizedBox.shrink();
      },
      child: _Coverage(
        view,
        compare,
        query,
        client,
        session,
        current,
        overview,
      ),
    ),
  );
  if (id != null && context.mounted && current()) onOpenDocument(id);
}

String _label(AppLocalizations l10n, String basis) => switch (basis) {
  'document' => l10n.searchDocumentDate,
  'saved' => l10n.searchSavedDates,
  'any' => l10n.searchAnyAcceptedDate,
  _ => l10n.dateRole(basis),
};

String _rangeLabel(AppLocalizations l10n, CoverageWindow range) =>
    l10n.searchCoverageRange(
      DateTime.parse('${range.from}-01'),
      DateTime.parse('${range.to}-01'),
    );

class CoverageControls extends StatelessWidget {
  const CoverageControls({
    required this.year,
    required this.basis,
    required this.onYear,
    required this.onBasis,
    this.allowSaved = false,
    super.key,
  });
  final int year;
  final String basis;
  final ValueChanged<int> onYear;
  final ValueChanged<String> onBasis;
  final bool allowSaved;

  @override
  Widget build(BuildContext context) => Column(
    children: [
      Row(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          IconButton(
            tooltip: context.l10n.searchPreviousYear,
            onPressed: year > 1000 ? () => onYear(year - 1) : null,
            icon: const Icon(Icons.chevron_left),
          ),
          Flexible(
            child: Semantics(
              liveRegion: true,
              child: Text(
                DateFormat.y(context.l10n.localeName).format(DateTime(year)),
                style: Theme.of(context).textTheme.titleMedium,
              ),
            ),
          ),
          IconButton(
            tooltip: context.l10n.searchNextYear,
            onPressed: year < 9999 ? () => onYear(year + 1) : null,
            icon: const Icon(Icons.chevron_right),
          ),
        ],
      ),
      DropdownButtonFormField<String>(
        initialValue: basis,
        isExpanded: true,
        isDense: false,
        itemHeight: null,
        borderRadius: BorderRadius.circular(14),
        decoration: InputDecoration(labelText: context.l10n.searchDateBasis),
        items: [
          for (final option in [if (allowSaved) 'saved', ...coverageBases])
            DropdownMenuItem(
              value: option,
              child: Text(_label(context.l10n, option)),
            ),
        ],
        onChanged: (value) {
          if (value != null && value != basis) onBasis(value);
        },
      ),
    ],
  );
}

typedef CoverageCounts = ({List<int> months, int unknown});
typedef CoverageOverview = ({int year, CoverageCounts? counts});
typedef TrackerSummary = ({
  List<int> months,
  int finished,
  List<DateTime> gaps,
  CoverageOverview focus,
});

DateTimeRange trackerWindow(CoverageWindow range, DateTime now) {
  final from = DateTime.parse('${range.from}-01');
  final to = DateTime.parse('${range.to}-01');
  final length = DateUtils.monthDelta(from, to) + 1;
  if (length <= 12) return DateTimeRange(start: from, end: to);

  // Slide only once more than twelve saved months have finished.
  final offset = (DateUtils.monthDelta(from, now) - 12).clamp(0, length - 12);
  return DateTimeRange(
    start: DateTime(from.year, from.month + offset),
    end: DateTime(from.year, from.month + offset + 11),
  );
}

int coverageYear(CoverageWindow range) => DateTime.now().year.clamp(
  int.parse(range.from.substring(0, 4)),
  int.parse(range.to.substring(0, 4)),
);

Widget coverageSummary(
  BuildContext context,
  DateTimeRange window,
  String dateBasis,
  TrackerSummary? summary, {
  required bool failed,
}) {
  final colors = SuchiColors.of(context);
  final style = Theme.of(context).textTheme.bodySmall;
  final l10n = context.l10n;
  final label = window.start == window.end
      ? DateFormat.yMMM(l10n.localeName).format(window.start)
      : window.start.month == 1 && window.end.month == 12
      ? DateFormat.y(l10n.localeName).format(window.start)
      : l10n.searchCoverageRange(window.start, window.end);
  final basis = l10n.searchYearBasis(label, _label(l10n, dateBasis));
  if (summary == null) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 16),
      child: Text(failed ? l10n.searchTapToCheck(basis) : basis, style: style),
    );
  }
  final gaps = summary.gaps;
  final due = summary.finished > 0;
  final status = switch (gaps.length) {
    0 => due ? l10n.searchUpToDate : l10n.searchNotDue,
    1 => l10n.searchCheckMonth(gaps.first),
    2 => l10n.searchCheckMonthsPair(gaps.first, gaps.last),
    _ => l10n.searchMonthsToCheck(gaps.length),
  };
  return Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      Text.rich(
        TextSpan(
          text: '$basis  ·  ',
          children: [
            TextSpan(
              text: status,
              style: TextStyle(
                fontWeight: FontWeight.w600,
                color: gaps.isNotEmpty
                    ? colors.warning
                    : due
                    ? colors.success
                    : colors.muted,
              ),
            ),
          ],
        ),
        style: style,
      ),
      const SizedBox(height: 9),
      _strip(colors, summary.months, (month) => month <= summary.finished),
    ],
  );
}

Widget _strip(
  SuchiColors colors,
  List<int> months,
  bool Function(int) due, {
  bool Function(int)? outside,
}) {
  Widget segment(int month) {
    final color = outside?.call(month) == true
        ? colors.surface2
        : months[month - 1] > 0
        ? colors.accent
        : due(month)
        ? Color.lerp(colors.manila, colors.warning, .48)
        : null;
    return Expanded(
      child: Container(
        height: 7,
        decoration: BoxDecoration(
          color: color,
          border: color == null ? Border.all(color: colors.line) : null,
          borderRadius: BorderRadius.circular(3),
        ),
      ),
    );
  }

  return Row(
    spacing: 3,
    children: [for (var m = 1; m <= months.length; m++) segment(m)],
  );
}

class _Coverage extends StatefulWidget {
  const _Coverage(
    this.view,
    this.compare,
    this.query,
    this.client,
    this.session,
    this.current,
    this.overview,
  );

  final CoverageOverview? overview;
  final SavedView? view;
  final List<SavedView>? compare;
  final String? query;
  final SuchiClient client;
  final SessionController session;
  final bool Function() current;

  @override
  State<_Coverage> createState() => _CoverageState();
}

class _CoverageState extends State<_Coverage> {
  late SavedView? _view = widget.view;
  CoverageWindow? get _window => _view?.filter?.coverage;
  bool get _comparing => widget.compare != null && _view == null;
  late int _year =
      widget.overview?.year ??
      (_window == null
          ? DateTime.now().year
          : int.parse(_window!.from.substring(0, 4)));
  late String _basis = _window?.basis ?? 'document';
  late int _compareYear;
  String _compareBasis = 'saved';
  final _rows = <int, Future<CoverageCounts>>{};
  CoverageCounts? _counts;
  String? _month;
  int _page = 1;
  ({List<({int id, String title})> results, bool hasMore})? _documents;
  LocalizedMessage? _error;
  int _request = 0;

  @override
  void initState() {
    super.initState();
    if (_comparing) {
      final now = DateTime.now().year;
      _compareYear = widget.compare!
          .map((v) => coverageYear(v.filter!.coverage!))
          .reduce((a, b) => (now - a).abs() <= (now - b).abs() ? a : b);
    } else {
      _counts = widget.overview?.counts;
      if (_counts == null) _load();
    }
  }

  Future<void> _load({String? month, int page = 1}) async {
    if (!widget.current()) return;
    final request = ++_request;
    bool current() => mounted && request == _request && widget.current();
    setState(() {
      _error = null;
      _month = month;
      _page = page;
      _documents = null;
      if (month == null) _counts = null;
    });
    try {
      if (month == null) {
        final counts = await widget.client.viewCoverage(
          viewId: _view?.id,
          query: widget.query,
          year: _year,
          basis: _basis,
        );
        if (!current()) return;
        setState(() {
          _counts = counts;
          final view = _view;
          if (widget.compare != null &&
              view != null &&
              _year == _compareYear &&
              _basis ==
                  (_compareBasis == 'saved' ? _window!.basis : _compareBasis)) {
            _rows[view.id] = Future.value(counts);
          }
        });
      } else {
        final documents = await widget.client.viewMonth(
          viewId: _view?.id,
          query: widget.query,
          year: _year,
          basis: _basis,
          month: month,
          page: page,
        );
        if (current()) setState(() => _documents = documents);
      }
    } on ApiException catch (error) {
      if (!current()) return;
      if (error.expiresSession) {
        await widget.session.expire(error);
        return;
      }
      setState(() {
        // Older servers route /documents/coverage to /documents/{id}.
        if (error.statusCode == 403 ||
            error.statusCode == 404 ||
            error.statusCode == 405 ||
            (widget.query != null &&
                error.statusCode == 400 &&
                error.code == 'bad_id')) {
          if (_view != null) _rows.remove(_view!.id);
          _month = null;
          _counts = null;
          _error = (l10n) => switch (error.statusCode) {
            403 when error.code == 'token_route_forbidden' =>
              l10n.searchCoverageVersionRequired,
            403 => l10n.searchCoverageDenied,
            _ when widget.query != null => l10n.searchCheckUnsupported,
            _ => l10n.searchViewUnsupported,
          };
        } else {
          _error = (l10n) => l10n.apiMessage(
            error,
            fallback: month == null
                ? l10n.searchCoverageLoadFailed
                : l10n.searchDocumentsLoadFailed,
          );
        }
      });
    }
  }

  void _back() => setState(() {
    _request++;
    if (_month == null && widget.compare != null) {
      _view = null;
      _counts = null;
    }
    _month = null;
    _documents = null;
    _error = null;
  });

  Future<CoverageCounts> _compareRow(SavedView view, String basis) async {
    try {
      return await widget.client.viewCoverage(
        viewId: view.id,
        year: _compareYear,
        basis: basis,
      );
    } on ApiException catch (error) {
      if (mounted && widget.current() && error.expiresSession) {
        await widget.session.expire(error);
      }
      rethrow;
    }
  }

  Widget _comparison() {
    final views = widget.compare!;
    final colors = SuchiColors.of(context);
    final text = Theme.of(context).textTheme;
    return ListView.builder(
      key: const PageStorageKey('coverage-comparison'),
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 20),
      itemCount: views.length + 1,
      itemBuilder: (context, index) {
        if (index == 0) {
          return Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Text(
                      context.l10n.compareAll,
                      style: text.titleLarge,
                    ),
                  ),
                  IconButton(
                    tooltip: context.l10n.searchRefreshCoverage,
                    icon: const Icon(Icons.refresh),
                    onPressed: () => setState(_rows.clear),
                  ),
                  const CloseButton(),
                ],
              ),
              CoverageControls(
                year: _compareYear,
                basis: _compareBasis,
                allowSaved: true,
                onYear: (year) => setState(() {
                  _compareYear = year;
                  _rows.clear();
                }),
                onBasis: (basis) => setState(() {
                  _compareBasis = basis;
                  _rows.clear();
                }),
              ),
              const SizedBox(height: 12),
              Text(context.l10n.searchCompareLegend, style: text.bodySmall),
            ],
          );
        }
        final view = views[index - 1];
        final range = view.filter!.coverage!;
        final basis = _compareBasis == 'saved' ? range.basis : _compareBasis;
        final outside =
            _compareYear < int.parse(range.from.substring(0, 4)) ||
            _compareYear > int.parse(range.to.substring(0, 4));
        void open(CoverageCounts? counts, [int? month]) {
          if (!widget.current()) return;
          setState(() {
            _view = view;
            _year = outside
                ? int.parse(range.from.substring(0, 4))
                : _compareYear;
            _basis = basis;
            _counts = counts;
          });
          if (counts == null) {
            _load();
          } else if (month != null) {
            if (counts.months[month - 1] == 0) {
              _checkGap('$month');
            } else {
              _load(month: '$month');
            }
          }
        }

        return Padding(
          padding: const EdgeInsets.only(top: 14),
          child: SuchiCard(
            padding: const EdgeInsets.fromLTRB(12, 4, 12, 12),
            child: FutureBuilder<CoverageCounts>(
              key: ValueKey((view.id, _compareYear, basis)),
              future: outside
                  ? null
                  : _rows.putIfAbsent(view.id, () => _compareRow(view, basis)),
              builder: (context, snapshot) {
                final counts = snapshot.connectionState == ConnectionState.done
                    ? snapshot.data
                    : null;
                final period = _Period(_compareYear, range);
                final l10n = context.l10n;
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    ListTile(
                      contentPadding: EdgeInsets.zero,
                      title: Text(view.name),
                      subtitle: Text(
                        outside
                            ? _rangeLabel(l10n, range)
                            : counts == null
                            ? _label(l10n, basis)
                            : l10n.searchComparisonGaps(
                                _label(l10n, basis),
                                period.gaps(counts).length,
                              ),
                      ),
                      trailing: const Icon(Icons.chevron_right),
                      onTap: () => open(counts),
                    ),
                    if (!outside && snapshot.hasError)
                      InlineError(
                        message: context.l10n.searchViewCheckFailed,
                        onRetry: () => setState(() {
                          _rows.remove(view.id);
                        }),
                      )
                    else if (!outside && counts == null)
                      const LinearProgressIndicator()
                    else if (counts != null)
                      LayoutBuilder(
                        builder: (context, constraints) {
                          final scale = MediaQuery.textScalerOf(context)
                              .scale(48);
                          final columns = constraints.maxWidth >= scale * 6
                              ? 6
                              : constraints.maxWidth >= scale * 3
                              ? 3
                              : 2;
                          return Wrap(
                            spacing: 4,
                            runSpacing: 4,
                            children: [
                              for (var m = 1; m <= 12; m++)
                                SizedBox(
                                  width:
                                      (constraints.maxWidth + 4) / columns - 4,
                                  child: _monthButton(
                                    context,
                                    period,
                                    m,
                                    counts.months[m - 1],
                                    () => open(counts, m),
                                  ),
                                ),
                            ],
                          );
                        },
                      ),
                    if (counts != null && counts.unknown > 0)
                      Text(
                        l10n.searchUnknownCount(counts.unknown),
                        style: text.bodySmall?.copyWith(color: colors.muted),
                      ),
                  ],
                );
              },
            ),
          ),
        );
      },
    );
  }

  void _checkGap(String month) {
    setState(() {
      _month = month;
      _page = 1;
      _documents = (results: [], hasMore: false);
    });
  }

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    final month = _month;
    final window = _window;
    return SafeArea(
      top: false,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: kSuchiSheetMaxWidth),
        child: _comparing
            ? FractionallySizedBox(heightFactor: 0.93, child: _comparison())
            : SingleChildScrollView(
                key: ValueKey((month, _page)),
                padding: const EdgeInsets.fromLTRB(16, 12, 16, 20),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Row(
                      children: [
                        if (month != null || widget.compare != null)
                          BackButton(onPressed: _back),
                        Expanded(
                          child: Text(
                            month == null
                                ? context.l10n.recurringDocuments
                                : month == 'unknown'
                                ? context.l10n.searchUnknown
                                : DateFormat.yMMMM(
                                    context.l10n.localeName,
                                  ).format(DateTime(_year, int.parse(month))),
                            style: text.titleLarge,
                          ),
                        ),
                        const CloseButton(),
                      ],
                    ),
                    Text(
                      _view?.name ?? widget.query!,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: text.bodyMedium,
                    ),
                    if (month == null) ...[
                      if (window != null)
                        Text(
                          context.l10n.searchSavedRange(
                            _rangeLabel(context.l10n, window),
                          ),
                          style: text.bodySmall,
                        ),
                      CoverageControls(
                        year: _year,
                        basis: _basis,
                        onYear: (year) {
                          _year = year;
                          _load();
                        },
                        onBasis: (basis) {
                          _basis = basis;
                          _load();
                        },
                      ),
                    ] else
                      Text(_label(context.l10n, _basis), style: text.bodySmall),
                    const SizedBox(height: 16),
                    if (_error case final message?)
                      InlineError(
                        message: message(context.l10n),
                        onRetry: () => _load(month: month, page: _page),
                      )
                    else if (month != null && _documents != null)
                      ..._results()
                    else if (month == null && _counts != null)
                      ..._checklist()
                    else
                      const Center(child: CircularProgressIndicator()),
                  ],
                ),
              ),
      ),
    );
  }

  Iterable<Widget> _checklist() sync* {
    final l10n = context.l10n;
    final monthYear = DateFormat.yMMMM(l10n.localeName);
    final numbers = NumberFormat.decimalPattern(l10n.localeName);
    final counts = _counts!;
    final period = _Period(_year, _window);
    final gaps = period.gaps(counts);
    final elapsed = period.elapsed;
    final matched = [
      for (int m = 1; m <= 12; m++)
        if (counts.months[m - 1] > 0) m,
    ];
    final text = Theme.of(context).textTheme;
    final colors = SuchiColors.of(context);
    yield Semantics(
      liveRegion: true,
      child: Text(
        elapsed == 0
            ? l10n.searchNoFinishedMonths
            : gaps.isEmpty
            ? l10n.searchAllMatched
            : l10n.searchMonthsToCheck(gaps.length),
        style: text.titleMedium,
      ),
    );
    if (elapsed > 0) {
      yield Text(
        l10n.searchFinishedMatches(
          elapsed,
          elapsed - gaps.length,
          DateTime(_year),
        ),
        style: text.bodySmall,
      );
    }
    yield const SizedBox(height: 12);
    yield _strip(
      colors,
      counts.months,
      period.due,
      outside: (month) => !_inWindow(_year, month, _window),
    );
    for (final month in gaps) {
      yield const SizedBox(height: 8);
      yield SuchiCard(
        color: colors.manila,
        elevated: false,
        child: ListTile(
          title: Text(monthYear.format(DateTime(_year, month))),
          subtitle: Text(context.l10n.searchNoMatch),
          trailing: const Icon(Icons.chevron_right),
          onTap: () => _checkGap('$month'),
        ),
      );
    }
    if (matched.isNotEmpty) {
      yield ExpansionTile(
        key: ValueKey((_year, _basis)),
        title: Text(l10n.searchMatchedMonths(matched.length)),
        children: [
          for (final month in matched)
            ListTile(
              title: Text(monthYear.format(DateTime(_year, month))),
              subtitle: !_inWindow(_year, month, _window)
                  ? Text(context.l10n.searchOutsideRange)
                  : null,
              trailing: Text(numbers.format(counts.months[month - 1])),
              onTap: () => _load(month: '$month'),
            ),
        ],
      );
    }
    yield const SizedBox(height: 8);
    yield SuchiCard(
      child: ListTile(
        title: Text(context.l10n.searchUnknownMonth),
        subtitle: Text(context.l10n.searchUnknownMonthHelp),
        trailing: Text(numbers.format(counts.unknown)),
        onTap: counts.unknown == 0 ? null : () => _load(month: 'unknown'),
      ),
    );
    yield TextButton.icon(
      icon: const Icon(Icons.refresh),
      label: Text(context.l10n.searchRefreshCoverage),
      onPressed: () => _load(),
    );
  }

  Iterable<Widget> _results() sync* {
    final documents = _documents!;
    if (_page > 1 || documents.hasMore) {
      yield Row(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          IconButton(
            tooltip: context.l10n.previousPage,
            onPressed: _page > 1
                ? () => _load(month: _month, page: _page - 1)
                : null,
            icon: const Icon(Icons.chevron_left),
          ),
          Flexible(child: Text(context.l10n.searchPage(_page))),
          IconButton(
            tooltip: context.l10n.nextPage,
            onPressed: documents.hasMore
                ? () => _load(month: _month, page: _page + 1)
                : null,
            icon: const Icon(Icons.chevron_right),
          ),
        ],
      );
    }
    if (documents.results.isEmpty) {
      yield Text(context.l10n.searchNoDocuments);
      if (_month != 'unknown') {
        yield const SizedBox(height: 8);
        yield Text(context.l10n.searchNoDocumentsHelp);
        if (_counts!.unknown > 0) {
          yield OutlinedButton(
            onPressed: () => _load(month: 'unknown'),
            child: Text(context.l10n.searchReviewUnknown(_counts!.unknown)),
          );
        }
        yield TextButton(
          onPressed: _back,
          child: Text(context.l10n.searchChangeBasis),
        );
      }
    }
    for (final document in documents.results) {
      yield ListTile(
        title: Text(
          document.title.isEmpty
              ? context.l10n.searchDocumentId(document.id)
              : document.title,
          maxLines: 3,
          overflow: TextOverflow.ellipsis,
        ),
        trailing: const Icon(Icons.chevron_right),
        onTap: () {
          if (widget.current() && ModalRoute.isCurrentOf(context) == true) {
            Navigator.pop(context, document.id);
          }
        },
      );
    }
  }
}

bool _inWindow(int year, int month, CoverageWindow? range) {
  if (range == null) return true;
  final date = '$year-${month.toString().padLeft(2, '0')}';
  return date.compareTo(range.from) >= 0 && date.compareTo(range.to) <= 0;
}

class _Period {
  _Period(this.year, this.range);
  final int year;
  final CoverageWindow? range;
  final now = DateTime.now();

  bool due(int month) =>
      _inWindow(year, month, range) &&
      (year < now.year || year == now.year && month < now.month);
  int get elapsed => Iterable.generate(12, (i) => i + 1).where(due).length;
  List<int> gaps(CoverageCounts counts) => [
    for (int m = 1; m <= 12; m++)
      if (due(m) && counts.months[m - 1] == 0) m,
  ];
}

Widget _monthButton(
  BuildContext context,
  _Period period,
  int month,
  int count,
  VoidCallback open,
) {
  final colors = SuchiColors.of(context);
  final date = DateTime(period.year, month);
  final gap = count == 0 && period.due(month);
  final enabled = count > 0 || gap;
  final l10n = context.l10n;
  final status = gap
      ? l10n.noMatches
      : count > 0
      ? l10n.documentCount(count)
      : l10n.searchNotDueOrOutsideRange;
  return Semantics(
    label: l10n.searchMonthStatus(date, status),
    button: enabled,
    child: Material(
      color: gap
          ? colors.manila
          : count > 0
          ? colors.tint
          : colors.surface2,
      borderRadius: BorderRadius.circular(9),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: enabled ? open : null,
        child: ExcludeSemantics(
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 7),
            child: Column(
              children: [
                Text(
                  DateFormat.MMM(l10n.localeName).format(date),
                  style: TextStyle(fontSize: 12, color: colors.ink),
                ),
                Text(
                  gap
                      ? '?'
                      : count > 0
                      ? NumberFormat.decimalPattern(l10n.localeName)
                            .format(count)
                      : '–',
                  style: TextStyle(
                    fontWeight: FontWeight.bold,
                    color: count > 0 ? colors.accent : colors.ink,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    ),
  );
}
