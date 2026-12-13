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
  required SavedView view,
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
  if (!current() || !view.available) return;
  final id = await showModalBottomSheet<int>(
    context: context,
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
      child: _Coverage(view, client, session, current),
    ),
  );
  if (id != null && context.mounted && current()) onOpenDocument(id);
}

String _label(String basis) => switch (basis) {
  'document' => 'Document date',
  'any' => 'Any accepted date',
  _ => '${basis[0].toUpperCase()}${basis.substring(1)}',
};

class CoverageControls extends StatelessWidget {
  const CoverageControls({
    required this.year,
    required this.basis,
    required this.onYear,
    required this.onBasis,
    super.key,
  });
  final int year;
  final String basis;
  final ValueChanged<int> onYear;
  final ValueChanged<String> onBasis;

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
        decoration: const InputDecoration(labelText: 'Date basis'),
        items: [
          for (final option in coverageBases)
            DropdownMenuItem(value: option, child: Text(_label(option))),
        ],
        onChanged: (value) {
          if (value != null && value != basis) onBasis(value);
        },
      ),
    ],
  );
}

class _Coverage extends StatefulWidget {
  const _Coverage(this.view, this.client, this.session, this.current);

  final SavedView view;
  final SuchiClient client;
  final SessionController session;
  final bool Function() current;

  @override
  State<_Coverage> createState() => _CoverageState();
}

class _CoverageState extends State<_Coverage> {
  late final _window = widget.view.filter?.coverage;
  late int _year = _window == null
      ? DateTime.now().year
      : int.parse(_window.from.substring(0, 4));
  late String _basis = _window?.basis ?? 'document';
  ({List<int> months, int unknown})? _counts;
  String? _month;
  int _page = 1;
  ({List<({int id, String title})> results, bool hasMore})? _documents;
  String? _error;
  int _request = 0;

  @override
  void initState() {
    super.initState();
    _load();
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
          widget.view.id,
          year: _year,
          basis: _basis,
        );
        if (current()) setState(() => _counts = counts);
      } else {
        final documents = await widget.client.viewMonth(
          widget.view.id,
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
        if (error.statusCode == 403 ||
            error.statusCode == 404 ||
            error.statusCode == 405) {
          _month = null;
          _counts = null;
          _error = error.statusCode == 403
              ? 'You don’t have access to this view.'
              : 'This view is unavailable or your server doesn’t support monthly coverage.';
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
    _month = null;
    _documents = null;
    _error = null;
  });

  bool _gapsOnly = false;

  bool _inRange(int month) {
    final range = _window;
    if (range == null) return true;
    final date = '$_year-${month.toString().padLeft(2, '0')}';
    return date.compareTo(range.from) >= 0 && date.compareTo(range.to) <= 0;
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
        child: SingleChildScrollView(
          key: ValueKey((month, _page)),
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 20),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  if (month != null) BackButton(onPressed: _back),
                  Expanded(
                    child: Text(
                      month == null
                          ? 'Monthly coverage'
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
                widget.view.name,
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
                    _gapsOnly = false;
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
                ..._calendar()
              else
                const Center(child: CircularProgressIndicator()),
            ],
          ),
        ),
      ),
    );
  }

  Iterable<Widget> _calendar() sync* {
    final counts = _counts!;
    final label = DateFormat.MMM();
    final now = DateTime.now();
    final finished = _year < now.year
        ? 12
        : _year > now.year
        ? 0
        : now.month - 1;
    final elapsed = [
      for (var m = 1; m <= finished; m++)
        if (_inRange(m)) m,
    ];
    final gaps = elapsed.where((m) => counts.months[m - 1] == 0).toSet();
    final showGaps = _gapsOnly && gaps.isNotEmpty;
    final text = Theme.of(context).textTheme;
    yield Semantics(
      liveRegion: true,
      child: Text(
        elapsed.isEmpty
            ? 'No finished months in range'
            : gaps.isEmpty
            ? 'Every finished month has a match'
            : '${gaps.length} ${gaps.length == 1 ? 'month' : 'months'} to check',
        style: text.titleMedium,
      ),
    );
    if (elapsed.isNotEmpty) {
      yield Text(
        '${elapsed.length - gaps.length} of ${elapsed.length} finished months matched in $_year.',
        style: text.bodySmall,
      );
    }
    if (gaps.isNotEmpty) {
      yield Align(
        alignment: AlignmentDirectional.centerStart,
        child: FilterChip(
          selected: showGaps,
          label: const Text('Gaps only'),
          onSelected: (value) => setState(() => _gapsOnly = value),
        ),
      );
    }
    yield const SizedBox(height: 8);
    yield LayoutBuilder(
      builder: (context, constraints) {
        final columns =
            ((constraints.maxWidth + 8) /
                    MediaQuery.textScalerOf(context).scale(72))
                .floor()
                .clamp(1, 4);
        return Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            for (int m = 1; m <= 12; m++)
              if (!showGaps || gaps.contains(m))
                SizedBox(
                  width: (constraints.maxWidth + 8) / columns - 8,
                  child: _bucket(
                    '$m',
                    label.format(DateTime(_year, m)),
                    counts.months[m - 1],
                    gap: gaps.contains(m),
                    inactive: !_inRange(m)
                        ? 'Outside'
                        : m == finished + 1 && _year == now.year
                        ? 'Ongoing'
                        : 'Later',
                  ),
                ),
          ],
        );
      },
    );
    yield const SizedBox(height: 8);
    yield _bucket('unknown', 'Unknown', counts.unknown);
    yield const SizedBox(height: 6);
    yield Text(
      'Unknown includes documents with no usable month in any year.',
      style: Theme.of(context).textTheme.bodySmall,
    );
    yield TextButton.icon(
      icon: const Icon(Icons.refresh),
      label: const Text('Refresh coverage'),
      onPressed: () => _load(),
    );
  }

  Widget _bucket(
    String month,
    String label,
    int count, {
    bool gap = false,
    String? inactive,
  }) {
    final colors = SuchiColors.of(context);
    final title = month == 'unknown'
        ? 'Unknown month'
        : DateFormat.yMMMM().format(DateTime(_year, int.parse(month)));
    final status = gap
        ? 'Check'
        : count == 0 && inactive != null
        ? inactive
        : '$count';
    final description = gap
        ? 'No matches, check this month'
        : count == 0 && inactive != null
        ? inactive
        : '$count ${count == 1 ? 'document' : 'documents'}';
    return Semantics(
      label: '$title, $description',
      button: gap || count > 0,
      child: Material(
        color: gap
            ? colors.manila
            : count == 0
            ? colors.surface2
            : colors.tint,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(12),
          side: gap ? BorderSide(color: colors.lineStrong) : BorderSide.none,
        ),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: gap
              ? () => _checkGap(month)
              : count == 0
              ? null
              : () => _load(month: month),
          child: ExcludeSemantics(
            child: Padding(
              padding: const EdgeInsets.all(8),
              child: Column(
                children: [
                  Text(
                    label,
                    style: Theme.of(context).textTheme.labelLarge
                        ?.copyWith(color: colors.ink),
                  ),
                  Text(
                    status,
                    style: Theme.of(context).textTheme.labelLarge?.copyWith(
                      color: gap
                          ? colors.ink
                          : count == 0
                          ? colors.muted
                          : colors.accent,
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
