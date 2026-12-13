import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../api/api_error.dart';
import '../api/suchi_client.dart';
import '../auth/session_controller.dart';
import '../widgets/adaptive_layout.dart';
import '../widgets/suchi_widgets.dart';

class DocumentTextScreen extends StatefulWidget {
  const DocumentTextScreen({
    required this.documentId,
    required this.title,
    required this.sensitivity,
    required this.client,
    required this.session,
    this.initialFind,
    super.key,
  });

  final int documentId;
  final String title;
  final String sensitivity;
  final SuchiClient client;
  final SessionController session;
  final String? initialFind;

  @override
  State<DocumentTextScreen> createState() => _DocumentTextScreenState();
}

class _DocumentTextScreenState extends State<DocumentTextScreen>
    with WidgetsBindingObserver {
  late final _client = widget.client;
  late String? _initialFind = widget.initialFind;
  late String _sensitivity = widget.sensitivity;
  String? _text;
  ApiException? _error;
  bool _loading = false;
  bool _active = true;
  int _generation = 0;

  bool get _sameAccount =>
      widget.session.state == SessionState.signedIn &&
      identical(widget.session.client, _client);

  bool _current(int generation) =>
      mounted && _sameAccount && _active && generation == _generation;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    widget.session.addListener(_sessionChanged);
    _active =
        WidgetsBinding.instance.lifecycleState == null ||
        WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _load();
    });
  }

  @override
  void dispose() {
    _generation++;
    _text = null;
    widget.session.removeListener(_sessionChanged);
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _active = state == AppLifecycleState.resumed;
    if (!_active) {
      _clear();
    } else if (mounted) {
      setState(() {});
    }
  }

  @override
  void didHaveMemoryPressure() => _clear();

  void _sessionChanged() {
    if (!_sameAccount) _clear();
  }

  void _clear() {
    _generation++;
    if (!mounted) return;
    setState(() {
      _text = null;
      _error = null;
      _loading = false;
      _initialFind = null;
    });
  }

  bool _isSensitive(String sensitivity) =>
      sensitivity == 'confidential' || sensitivity == 'restricted';

  Future<bool> _confirm(String sensitivity) async =>
      await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          scrollable: true,
          title: const Text('Read sensitive text?'),
          content: Text(
            'This document is $sensitivity. Its extracted text will be shown '
            'on this device until you leave or background the app. '
            'Text you choose to copy can remain in the system clipboard.',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(context, true),
              child: const Text('Reveal text'),
            ),
          ],
        ),
      ) ==
      true;

  Future<void> _load() async {
    if (!_sameAccount || !_active || _loading) return;
    final generation = ++_generation;
    setState(() {
      _loading = true;
      _error = null;
      _text = null;
    });
    try {
      final confirmedSensitive = _isSensitive(_sensitivity);
      if (confirmedSensitive && !await _confirm(_sensitivity)) return;
      if (!_current(generation)) return;
      final result = await _client.documentText(widget.documentId);
      if (!_current(generation)) return;
      _sensitivity = result.sensitivity;
      // Classification can change between the metadata and explicit text read.
      if (_isSensitive(result.sensitivity) && !confirmedSensitive) {
        if (!await _confirm(result.sensitivity) || !_current(generation)) {
          return;
        }
      }
      setState(() => _text = result.text);
    } on ApiException catch (error) {
      if (!_current(generation)) return;
      if (error.expiresSession) {
        widget.session.expire(error);
        return;
      }
      setState(() => _error = error);
    } finally {
      if (_current(generation)) setState(() => _loading = false);
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(
      title: const Text('Extracted text', overflow: TextOverflow.ellipsis),
    ),
    body: SafeArea(child: AdaptiveCenteredContent(child: _body())),
  );

  Widget _body() {
    if (!_sameAccount) {
      return const Padding(
        padding: EdgeInsets.all(20),
        child: Text('The account changed. Reopen the document to read it.'),
      );
    }
    final text = _text;
    final error = _error;
    if (text != null && text.trim().isNotEmpty) {
      return _Reader(
        title: widget.title,
        text: text,
        initialFind: _initialFind,
      );
    }
    return ListView(
      padding: const EdgeInsets.all(20),
      children: [
        Text(widget.title, style: Theme.of(context).textTheme.titleLarge),
        const SizedBox(height: 12),
        if (_loading)
          const Center(child: CircularProgressIndicator())
        else if (error != null)
          InlineError(
            message: friendlyApiMessage(
              error,
              fallback: 'Extracted text could not be loaded.',
            ),
            requestId: error.requestId,
            onRetry: _active ? _load : null,
          )
        else if (text == null) ...[
          Text(
            _active
                ? 'Load text when you are ready to read it. Text is cleared when you leave or background the app.'
                : 'Text is hidden while the app is inactive.',
          ),
          const SizedBox(height: 12),
          FilledButton(
            onPressed: _active ? _load : null,
            child: const Text('Load text'),
          ),
        ] else
          const Text(
            'No extracted text is available yet. Processing may still be running, or this document may not contain readable text.',
          ),
      ],
    );
  }
}

// Retain one offset per block, not millions of Match objects for a common letter.
class _Matches {
  _Matches(this.pattern);

  static const _stride = 128;
  final RegExp pattern;
  final _offsets = <int>[];
  int count = 0;

  static _Matches find((String, String) input) {
    final (text, query) = input;
    final result = _Matches(
      RegExp(RegExp.escape(query), caseSensitive: false, unicode: true),
    );
    for (final match in result.pattern.allMatches(text)) {
      if (result.count % _stride == 0) result._offsets.add(match.start);
      result.count++;
    }
    return result;
  }

  Match at(String text, int index) => pattern
      .allMatches(text, _offsets[index ~/ _stride])
      .elementAt(index % _stride);
}

class _Reader extends StatefulWidget {
  const _Reader({required this.title, required this.text, this.initialFind});

  final String title;
  final String text;
  final String? initialFind;

  @override
  State<_Reader> createState() => _ReaderState();
}

class _ReaderState extends State<_Reader> {
  static const _pageSize = 12000;
  final _passage = GlobalKey();
  late final _focus = FocusNode(
    onKeyEvent: (_, event) {
      if (event is KeyDownEvent &&
          event.logicalKey == LogicalKeyboardKey.enter &&
          _find.value.composing.isCollapsed &&
          _match != null) {
        _moveTo(_index + (HardwareKeyboard.instance.isShiftPressed ? -1 : 1));
        return KeyEventResult.handled;
      }
      return KeyEventResult.ignored;
    },
  );
  late final _find = TextEditingController(text: widget.initialFind);
  int _page = 0;
  int _search = 0;
  _Matches? _matches;
  int _index = 0;
  Match? _match;

  @override
  void initState() {
    super.initState();
    if (_find.text.isNotEmpty) _searchText(_find.text);
  }

  @override
  void dispose() {
    _find.dispose();
    _focus.dispose();
    super.dispose();
  }

  Future<void> _searchText(String query) async {
    final search = ++_search;
    setState(() {
      _matches = null;
      _match = null;
    });
    if (query.isEmpty || query.length > _pageSize) return;
    final text = widget.text;
    final _Matches matches;
    if (text.length > _pageSize * 10) {
      // Avoid rescanning multi-megabyte documents on the UI thread as you type.
      await Future<void>.delayed(const Duration(milliseconds: 150));
      if (!mounted || search != _search) return;
      matches = await compute(_Matches.find, (text, query));
      if (!mounted || search != _search) return;
    } else {
      matches = _Matches.find((text, query));
    }
    setState(() => _matches = matches);
    if (matches.count > 0) _moveTo(0);
  }

  void _moveTo(int index) {
    final matches = _matches;
    if (matches == null || matches.count == 0) return;
    setState(() {
      _index = index % matches.count;
      final match = _match = matches.at(widget.text, _index);
      _page = match.start ~/ _pageSize;
      if (match.start == _textOffset((_page + 1) * _pageSize)) _page++;
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || _match == null) return;
      final delegate =
          _passage.currentState as TextSelectionGestureDetectorBuilderDelegate;
      final text = delegate.editableTextKey.currentState!.renderEditable;
      final caret = text.getLocalRectForCaret(
        TextPosition(offset: _match!.start - _start),
      );
      text.showOnScreen(rect: caret.inflate(24));
    });
  }

  void _clear() {
    _find.clear();
    _searchText('');
    _focus.unfocus();
  }

  int _textOffset(int offset) {
    final text = widget.text;
    if (offset >= text.length) return text.length;
    // Never divide a UTF-16 surrogate pair between reader pages.
    if (offset > 0 &&
        text.codeUnitAt(offset) >= 0xdc00 &&
        text.codeUnitAt(offset) <= 0xdfff &&
        text.codeUnitAt(offset - 1) >= 0xd800 &&
        text.codeUnitAt(offset - 1) <= 0xdbff) {
      return offset - 1;
    }
    return offset;
  }

  // A phrase can straddle a part boundary. Shift the bounded window just
  // enough to show it whole without changing ordinary page navigation.
  int get _end =>
      math.max(_textOffset((_page + 1) * _pageSize), _match?.end ?? 0);
  int get _start => _textOffset(math.max(_page * _pageSize, _end - _pageSize));

  Widget _text() {
    final start = _start;
    final match = _match;
    if (match == null) {
      return SelectableText(widget.text.substring(start, _end), key: _passage);
    }
    final colors = Theme.of(context).colorScheme;
    return SelectableText.rich(
      TextSpan(
        children: [
          TextSpan(text: widget.text.substring(start, match.start)),
          TextSpan(
            text: widget.text.substring(match.start, match.end),
            style: TextStyle(
              backgroundColor: colors.primary,
              color: colors.onPrimary,
            ),
          ),
          TextSpan(text: widget.text.substring(match.end, _end)),
        ],
      ),
      key: _passage,
    );
  }

  Widget _findBar() {
    final query = _find.text;
    final count = _matches?.count;
    final status = switch (count) {
      _ when query.isEmpty => null,
      _ when query.length > _pageSize => 'Use a shorter phrase',
      null => 'Finding…',
      0 => 'No matches',
      _ => '${_index + 1} of $count',
    };
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: TextField(
                  controller: _find,
                  focusNode: _focus,
                  autocorrect: false,
                  enableSuggestions: false,
                  enableIMEPersonalizedLearning: false,
                  textInputAction: TextInputAction.search,
                  decoration: InputDecoration(
                    isDense: true,
                    labelText: 'Find in text',
                    prefixIcon: query.isEmpty ? const Icon(Icons.search) : null,
                    suffixIcon: query.isEmpty
                        ? null
                        : IconButton(
                            tooltip: 'Clear find',
                            icon: const Icon(Icons.close),
                            onPressed: _clear,
                          ),
                  ),
                  onChanged: _searchText,
                  onSubmitted: (_) => _moveTo(_index + 1),
                ),
              ),
              if (query.isNotEmpty) ...[
                IconButton(
                  tooltip: 'Previous match',
                  icon: const Icon(Icons.keyboard_arrow_up),
                  onPressed: _match == null ? null : () => _moveTo(_index - 1),
                ),
                IconButton(
                  tooltip: 'Next match',
                  icon: const Icon(Icons.keyboard_arrow_down),
                  onPressed: _match == null ? null : () => _moveTo(_index + 1),
                ),
              ],
            ],
          ),
          if (status != null)
            Padding(
              padding: const EdgeInsetsDirectional.only(start: 4, top: 4),
              child: Semantics(
                liveRegion: true,
                child: FittedBox(
                  fit: BoxFit.scaleDown,
                  child: Text(
                    status,
                    style: Theme.of(context).textTheme.bodySmall,
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }

  void _focusFind() {
    _focus.requestFocus();
    _find.selection = TextSelection(
      baseOffset: 0,
      extentOffset: _find.text.length,
    );
  }

  void _changePage(int page) {
    _clear();
    setState(() => _page = page);
  }

  @override
  Widget build(BuildContext context) {
    final pages = (widget.text.length / _pageSize).ceil();
    return CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.keyF, control: true):
            _focusFind,
        const SingleActivator(LogicalKeyboardKey.keyF, meta: true): _focusFind,
        if (_find.text.isNotEmpty || _focus.hasFocus)
          const SingleActivator(LogicalKeyboardKey.escape): _clear,
        if (_match != null) ...{
          const SingleActivator(LogicalKeyboardKey.f3): () =>
              _moveTo(_index + 1),
          const SingleActivator(LogicalKeyboardKey.f3, shift: true): () =>
              _moveTo(_index - 1),
        },
      },
      child: Focus(
        autofocus: true,
        child: Column(
          children: [
            _findBar(),
            Expanded(
              child: SingleChildScrollView(
                padding: const EdgeInsets.all(20),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Text(
                      widget.title,
                      style: Theme.of(context).textTheme.titleLarge,
                    ),
                    const SizedBox(height: 12),
                    const Text(
                      'Extracted text can contain recognition errors. Check the original document for accuracy.',
                    ),
                    if (pages > 1) ...[
                      const SizedBox(height: 12),
                      Wrap(
                        spacing: 12,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        children: [
                          Text('Part ${_page + 1} of $pages'),
                          OutlinedButton(
                            onPressed: _page > 0
                                ? () => _changePage(_page - 1)
                                : null,
                            child: const Text('Previous'),
                          ),
                          OutlinedButton(
                            onPressed: _page + 1 < pages
                                ? () => _changePage(_page + 1)
                                : null,
                            child: const Text('Next'),
                          ),
                        ],
                      ),
                    ],
                    const SizedBox(height: 16),
                    _text(),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
