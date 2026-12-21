import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import '../api/api_error.dart';
import '../api/api_models.dart';
import '../api/suchi_client.dart';
import '../auth/session_controller.dart';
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

String _label(String basis) => switch (basis) {
  'document' => 'Document date',
  'saved' => 'Saved date settings',
  'any' => 'Any accepted date',
  _ => '${basis[0].toUpperCase()}${basis.substring(1)}',
};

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
            tooltip: 'Previous year',
            onPressed: year > 1000 ? () => onYear(year - 1) : null,
            icon: const Icon(Icons.chevron_left),
          ),
          Flexible(
            child: Semantics(
              liveRegion: true,
              child: Text(
                '$year',
                style: Theme.of(context).textTheme.titleMedium,
              ),
            ),
          ),
          IconButton(
            tooltip: 'Next year',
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
        decoration: const InputDecoration(labelText: 'Date basis'),
        items: [
          for (final option in [if (allowSaved) 'saved', ...coverageBases])
            DropdownMenuItem(value: option, child: Text(_label(option))),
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

int coverageYear(CoverageWindow range) => DateTime.now().year.clamp(
  int.parse(range.from.substring(0, 4)),
  int.parse(range.to.substring(0, 4)),
);

Widget coverageSummary(
  BuildContext context,
  CoverageWindow range,
  int year,
  CoverageCounts? counts, {
  required bool failed,
}) {
  final colors = SuchiColors.of(context);
  final style = Theme.of(context).textTheme.bodySmall;
  final basis = '$year · ${_label(range.basis)}';
  if (counts == null) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 16),
      child: Text(failed ? '$basis · Tap to check' : basis, style: style),
    );
  }
  final period = _Period(year, range);
  final gaps = period.gaps(counts);
  final due = period.elapsed > 0;
  final status = switch (gaps.length) {
    0 => due ? 'Up to date' : 'Not due yet',
    1 || 2 =>
      'Check ${gaps.map((m) => DateFormat.MMM().format(DateTime(year, m))).join(', ')}',
    _ => '${gaps.length} months to check',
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
      _strip(colors, period, counts),
    ],
  );
}

Widget _strip(SuchiColors colors, _Period period, CoverageCounts counts) {
  Widget segment(int month) {
    final outside = !_inWindow(period.year, month, period.range);
    final color = outside
        ? colors.surface2
        : counts.months[month - 1] > 0
        ? colors.accent
        : period.due(month)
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

  return Row(spacing: 3, children: [for (var m = 1; m <= 12; m++) segment(m)]);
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
  String? _error;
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
          _error = switch (error.statusCode) {
            403 when error.code == 'token_route_forbidden' => 'Monthly checks aren’t available on this connection. They require Suchi v0.7.0 or later.',
            403 => 'The server denied this monthly check.',
            _ when widget.query != null =>
              'This server doesn’t support one-time coverage checks.',
            _ => 'This view is unavailable or your server doesn’t support Recurring Documents.',
          };
        } else {
          _error = friendlyApiMessage(
            error,
            fallback:
                'Could not load ${month == null ? 'coverage' : 'documents'}.',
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
                  Expanded(child: Text('Compare all', style: text.titleLarge)),
                  IconButton(
                    tooltip: 'Refresh coverage',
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
              Text(
                '? Check   ·   Number of files   ·   – Not due or outside range',
                style: text.bodySmall,
              ),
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
                final gaps = counts == null ? 0 : period.gaps(counts).length;
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    ListTile(
                      contentPadding: EdgeInsets.zero,
                      title: Text(view.name),
                      subtitle: Text(
                        outside
                            ? '${range.from} – ${range.to}'
                            : '${_label(basis)}${counts == null ? '' : ' · $gaps to check'}',
                      ),
                      trailing: const Icon(Icons.chevron_right),
                      onTap: () => open(counts),
                    ),
                    if (!outside && snapshot.hasError)
                      InlineError(
                        message: 'Could not check this view.',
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
                        'Unknown month · ${counts.unknown}',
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
                                ? 'Recurring Documents'
                                : month == 'unknown'
                                ? 'Unknown'
                                : DateFormat.yMMMM().format(
                                    DateTime(_year, int.parse(month)),
                                  ),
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
                          'Saved range: ${window.from} – ${window.to}',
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
                      Text(_label(_basis), style: text.bodySmall),
                    const SizedBox(height: 16),
                    if (_error case final message?)
                      InlineError(
                        message: message,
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
            ? 'No finished months in range'
            : gaps.isEmpty
            ? 'Every finished month has a match'
            : '${gaps.length} ${gaps.length == 1 ? 'month' : 'months'} to check',
        style: text.titleMedium,
      ),
    );
    if (elapsed > 0) {
      yield Text(
        '${elapsed - gaps.length} of $elapsed finished months matched in $_year.',
        style: text.bodySmall,
      );
    }
    yield const SizedBox(height: 12);
    yield _strip(colors, period, counts);
    for (final month in gaps) {
      yield const SizedBox(height: 8);
      yield SuchiCard(
        color: colors.manila,
        elevated: false,
        child: ListTile(
          title: Text(DateFormat.yMMMM().format(DateTime(_year, month))),
          subtitle: const Text('No match'),
          trailing: const Icon(Icons.chevron_right),
          onTap: () => _checkGap('$month'),
        ),
      );
    }
    if (matched.isNotEmpty) {
      yield ExpansionTile(
        key: ValueKey((_year, _basis)),
        title: Text('Matched months (${matched.length})'),
        children: [
          for (final month in matched)
            ListTile(
              title: Text(DateFormat.yMMMM().format(DateTime(_year, month))),
              subtitle: !_inWindow(_year, month, _window)
                  ? const Text('Outside saved range')
                  : null,
              trailing: Text('${counts.months[month - 1]}'),
              onTap: () => _load(month: '$month'),
            ),
        ],
      );
    }
    yield const SizedBox(height: 8);
    yield SuchiCard(
      child: ListTile(
        title: const Text('Unknown month'),
        subtitle: const Text('Files without a usable month, across all years.'),
        trailing: Text('${counts.unknown}'),
        onTap: counts.unknown == 0 ? null : () => _load(month: 'unknown'),
      ),
    );
    yield TextButton.icon(
      icon: const Icon(Icons.refresh),
      label: const Text('Refresh coverage'),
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
            tooltip: 'Previous page',
            onPressed: _page > 1
                ? () => _load(month: _month, page: _page - 1)
                : null,
            icon: const Icon(Icons.chevron_left),
          ),
          Flexible(child: Text('Page $_page')),
          IconButton(
            tooltip: 'Next page',
            onPressed: documents.hasMore
                ? () => _load(month: _month, page: _page + 1)
                : null,
            icon: const Icon(Icons.chevron_right),
          ),
        ],
      );
    }
    if (documents.results.isEmpty) {
      yield const Text('No matching documents.');
      if (_month != 'unknown') {
        yield const SizedBox(height: 8);
        yield const Text(
          'A file may have a different date or fall outside this view. Check undated files before uploading another copy.',
        );
        if (_counts!.unknown > 0) {
          yield OutlinedButton(
            onPressed: () => _load(month: 'unknown'),
            child: Text('Review unknown month (${_counts!.unknown})'),
          );
        }
        yield TextButton(
          onPressed: _back,
          child: const Text('Change date basis'),
        );
      }
    }
    for (final document in documents.results) {
      yield ListTile(
        title: Text(
          document.title.isEmpty ? 'Document ${document.id}' : document.title,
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
  final status = gap
      ? 'No matches'
      : count > 0
      ? '$count ${count == 1 ? 'document' : 'documents'}'
      : 'Not due or outside range';
  return Semantics(
    label: '${DateFormat.yMMMM().format(date)}, $status',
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
                  DateFormat.MMM().format(date),
                  style: TextStyle(fontSize: 12, color: colors.ink),
                ),
                Text(
                  gap
                      ? '?'
                      : count > 0
                      ? '$count'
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
