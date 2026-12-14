import 'package:flutter/material.dart';

import '../api/api_error.dart';
import '../api/suchi_client.dart';
import '../auth/session_controller.dart';
import '../theme/suchi_theme.dart';
import 'adaptive_layout.dart';
import 'suchi_widgets.dart';

// Common document languages, not a whitelist. Only label exact ISO codes;
// server plugins and OCR models can supply other identifiers.
const _languages = {
  'af': ('Afrikaans', 'afr'),
  'sq': ('Albanian', 'sqi'),
  'am': ('Amharic', 'amh'),
  'ar': ('Arabic', 'ara'),
  'hy': ('Armenian', 'hye'),
  'as': ('Assamese', 'asm'),
  'az': ('Azerbaijani', 'aze'),
  'eu': ('Basque', 'eus'),
  'be': ('Belarusian', 'bel'),
  'bn': ('Bengali', 'ben'),
  'bs': ('Bosnian', 'bos'),
  'bg': ('Bulgarian', 'bul'),
  'my': ('Burmese', 'mya'),
  'ca': ('Catalan', 'cat'),
  'zh': ('Chinese', 'zho'),
  'hr': ('Croatian', 'hrv'),
  'cs': ('Czech', 'ces'),
  'da': ('Danish', 'dan'),
  'nl': ('Dutch', 'nld'),
  'en': ('English', 'eng'),
  'et': ('Estonian', 'est'),
  'fil': ('Filipino', 'fil'),
  'fi': ('Finnish', 'fin'),
  'fr': ('French', 'fra'),
  'gl': ('Galician', 'glg'),
  'ka': ('Georgian', 'kat'),
  'de': ('German', 'deu'),
  'el': ('Greek', 'ell'),
  'gu': ('Gujarati', 'guj'),
  'he': ('Hebrew', 'heb'),
  'hi': ('Hindi', 'hin'),
  'hu': ('Hungarian', 'hun'),
  'is': ('Icelandic', 'isl'),
  'id': ('Indonesian', 'ind'),
  'ga': ('Irish', 'gle'),
  'it': ('Italian', 'ita'),
  'ja': ('Japanese', 'jpn'),
  'kn': ('Kannada', 'kan'),
  'ks': ('Kashmiri', 'kas'),
  'kk': ('Kazakh', 'kaz'),
  'km': ('Khmer', 'khm'),
  'kok': ('Konkani', 'kok'),
  'ko': ('Korean', 'kor'),
  'lo': ('Lao', 'lao'),
  'la': ('Latin', 'lat'),
  'lv': ('Latvian', 'lav'),
  'lt': ('Lithuanian', 'lit'),
  'mk': ('Macedonian', 'mkd'),
  'mai': ('Maithili', 'mai'),
  'ms': ('Malay', 'msa'),
  'ml': ('Malayalam', 'mal'),
  'mr': ('Marathi', 'mar'),
  'mn': ('Mongolian', 'mon'),
  'ne': ('Nepali', 'nep'),
  'no': ('Norwegian', 'nor'),
  'or': ('Odia', 'ori'),
  'fa': ('Persian', 'fas'),
  'pl': ('Polish', 'pol'),
  'pt': ('Portuguese', 'por'),
  'pa': ('Punjabi', 'pan'),
  'ro': ('Romanian', 'ron'),
  'ru': ('Russian', 'rus'),
  'sa': ('Sanskrit', 'san'),
  'sr': ('Serbian', 'srp'),
  'sd': ('Sindhi', 'snd'),
  'si': ('Sinhala', 'sin'),
  'sk': ('Slovak', 'slk'),
  'sl': ('Slovenian', 'slv'),
  'es': ('Spanish', 'spa'),
  'sw': ('Swahili', 'swa'),
  'sv': ('Swedish', 'swe'),
  'ta': ('Tamil', 'tam'),
  'te': ('Telugu', 'tel'),
  'th': ('Thai', 'tha'),
  'bo': ('Tibetan', 'bod'),
  'tr': ('Turkish', 'tur'),
  'uk': ('Ukrainian', 'ukr'),
  'ur': ('Urdu', 'urd'),
  'uz': ('Uzbek', 'uzb'),
  'vi': ('Vietnamese', 'vie'),
  'cy': ('Welsh', 'cym'),
};

final _shortCodes = {
  for (final language in _languages.entries) language.value.$2: language.key,
};

String languageLabel(String code) {
  final name = _languages[_shortCodes[code] ?? code]?.$1;
  return name == null ? code : '$name ($code)';
}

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
                    decoration: const InputDecoration(
                      labelText: 'Language name or code',
                      prefixIcon: Icon(Icons.search),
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
    if (_error case final error?) {
      return ListView(
        children: [
          InlineError(
            message: error.statusCode == 404
                ? 'Language filters are unavailable on this server.'
                : friendlyApiMessage(
                    error,
                    fallback: 'Could not load languages.',
                  ),
            onRetry: error.statusCode == 404 ? null : _load,
          ),
        ],
      );
    }
    if (widget.archiveOnly && _counts == null) {
      return const Center(child: CircularProgressIndicator());
    }
    final codes = _counts?.keys ?? _languages.keys;
    final exact = _shortCodes[_query] ?? _query;
    final matches = <String>[
      if (codes.contains(exact) ||
          (!widget.archiveOnly && RegExp(r'^[a-z]{2,3}$').hasMatch(exact)))
        exact,
      for (final code in codes)
        if (code != exact &&
            (_query.isEmpty ||
                code.startsWith(_query) ||
                languageLabel(code).toLowerCase().contains(_query)))
          code,
    ];
    if (matches.isEmpty) {
      return ListView(
        children: [
          Text(
            widget.archiveOnly
                ? codes.isEmpty
                      ? 'No document languages found.'
                      : 'No matching languages.'
                : 'Search by name or enter a two- or three-letter language code.',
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
            count == null && !_languages.containsKey(code)
                ? 'Use code “$code”'
                : languageLabel(code),
          ),
          subtitle: count == null
              ? null
              : Text(count == 1 ? '1 document' : '$count documents'),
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
