import 'package:flutter/material.dart';

import '../api/api_error.dart';
import '../api/suchi_client.dart';
import '../auth/session_controller.dart';
import '../l10n/document_languages.dart';
import '../l10n/l10n.dart';
import '../theme/suchi_theme.dart';
import 'adaptive_layout.dart';
import 'suchi_widgets.dart';

Future<String?> showLanguagePicker(
  BuildContext context, {
  required SuchiClient client,
  required SessionController session,
  required bool archiveOnly,
  Set<String> selected = const {},
}) => showModalBottomSheet<String>(
  context: context,
  useRootNavigator: true,
  isScrollControlled: true,
  useSafeArea: true,
  sheetAnimationStyle: SuchiMotion.sheetStyle(context),
  constraints: const BoxConstraints(maxWidth: kSuchiSheetMaxWidth),
  builder: (_) => _LanguagePicker(
    client: client,
    session: session,
    archiveOnly: archiveOnly,
    selected: selected,
  ),
);

class _LanguagePicker extends StatefulWidget {
  const _LanguagePicker({
    required this.client,
    required this.session,
    required this.archiveOnly,
    required this.selected,
  });

  final SuchiClient client;
  final SessionController session;
  final bool archiveOnly;
  final Set<String> selected;

  @override
  State<_LanguagePicker> createState() => _LanguagePickerState();
}

class _LanguagePickerState extends State<_LanguagePicker> {
  Map<String, int>? _counts;
  ApiException? _error;
  String _query = '';

  bool get _current =>
      mounted && identical(widget.session.client, widget.client);

  @override
  void initState() {
    super.initState();
    widget.session.addListener(_sessionChanged);
    if (widget.archiveOnly) _load();
  }

  @override
  void dispose() {
    widget.session.removeListener(_sessionChanged);
    super.dispose();
  }

  void _sessionChanged() {
    if (_current) return;
    final route = ModalRoute.of(context);
    if (route != null && route.isActive) {
      Navigator.of(context).removeRoute(route);
    }
  }

  Future<void> _load() async {
    if (!_current) return;
    if (_error != null) setState(() => _error = null);
    try {
      final counts = await widget.client.languages();
      if (_current) setState(() => _counts = counts);
    } on ApiException catch (error) {
      if (!_current) return;
      if (error.expiresSession) {
        widget.session.expire(error);
      } else {
        setState(() => _error = error);
      }
    }
  }

  @override
  Widget build(BuildContext context) => FractionallySizedBox(
    heightFactor: 0.85,
    child: AdaptiveSheetContent(
      child: SafeArea(
        child: Column(
          children: [
            Row(
              children: [
                Expanded(
                  child: TextField(
                    decoration: InputDecoration(
                      labelText: context.l10n.languageSearch,
                      prefixIcon: const Icon(Icons.search),
                    ),
                    autocorrect: false,
                    enableSuggestions: false,
                    onChanged: (value) =>
                        setState(() => _query = value.trim().toLowerCase()),
                  ),
                ),
                const CloseButton(),
              ],
            ),
            const SizedBox(height: 12),
            Expanded(child: _choices()),
          ],
        ),
      ),
    ),
  );

  Widget _choices() {
    final l10n = context.l10n;
    if (_error case final error?) {
      return ListView(
        children: [
          InlineError(
            message: error.statusCode == 404
                ? l10n.languageUnavailable
                : l10n.apiMessage(error, fallback: l10n.languageLoadFailed),
            onRetry: error.statusCode == 404 ? null : _load,
          ),
        ],
      );
    }
    if (widget.archiveOnly && _counts == null) {
      return const Center(child: CircularProgressIndicator());
    }
    final codes = _counts?.keys ?? documentLanguages.keys;
    final exact = documentShortCodes[_query] ?? _query;
    final matches = <String>[
      if (codes.contains(exact) ||
          (!widget.archiveOnly && RegExp(r'^[a-z]{2,3}$').hasMatch(exact)))
        exact,
      for (final code in codes)
        if (code != exact &&
            (_query.isEmpty ||
                code.startsWith(_query) ||
                l10n.languageLabel(code).toLowerCase().contains(_query)))
          code,
    ];
    if (matches.isEmpty) {
      return ListView(
        children: [
          Text(
            widget.archiveOnly
                ? codes.isEmpty
                      ? l10n.languageEmpty
                      : l10n.languageNoMatch
                : l10n.languageHelp,
          ),
        ],
      );
    }
    return ListView.builder(
      keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
      itemCount: matches.length,
      itemBuilder: (context, index) {
        final code = matches[index];
        final count = _counts?[code];
        final selected = widget.selected.contains(code);
        return ListTile(
          contentPadding: const EdgeInsets.symmetric(horizontal: 8),
          title: Text(
            count == null && !documentLanguages.containsKey(code)
                ? l10n.languageCode(code)
                : l10n.languageLabel(code),
          ),
          subtitle: count == null ? null : Text(l10n.documentCount(count)),
          trailing: selected ? const Icon(Icons.check) : null,
          selected: selected,
          onTap: selected && !widget.archiveOnly
              ? null
              : () => Navigator.pop(context, code),
        );
      },
    );
  }
}
