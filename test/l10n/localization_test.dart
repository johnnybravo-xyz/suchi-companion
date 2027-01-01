import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:suchi_companion/api/api_error.dart';
import 'package:suchi_companion/l10n/document_languages.dart';
import 'package:suchi_companion/l10n/l10n.dart';
import 'package:suchi_companion/widgets/suchi_widgets.dart';

void main() {
  testWidgets('an unsupported device locale falls back to English offline', (
    tester,
  ) async {
    tester.platformDispatcher.localesTestValue = const [Locale('zz')];
    addTearDown(tester.platformDispatcher.clearLocalesTestValue);
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(
          body: Builder(
            builder: (context) => InlineError(
              message: context.l10n.apiMessage(
                const ApiException(kind: ApiFailureKind.network, message: null),
              ),
              onRetry: () {},
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('Retry'), findsOneWidget);
    expect(find.textContaining('Check your connection'), findsOneWidget);
    expect(deviceL10n.localeName, 'en');
  });

  test(
    'document languages preserve the archive code and unknown identifiers',
    () async {
      final en = await AppLocalizations.delegate.load(const Locale('en'));
      expect(en.languageLabel('de'), 'German (de)');
      expect(en.languageLabel('deu'), 'German (deu)');
      expect(en.languageLabel('script/Devanagari'), 'script/Devanagari');
    },
  );

  test('empty 429 responses override generic copy', () async {
    final en = await AppLocalizations.delegate.load(const Locale('en'));
    const error = ApiException(
      kind: ApiFailureKind.rejected,
      statusCode: 429,
      message: null,
    );
    expect(en.apiMessage(error, fallback: en.apiRejected), en.apiRateLimited);
  });

  test('queue feedback agrees with the number of documents', () async {
    final en = await AppLocalizations.delegate.load(const Locale('en'));
    expect(en.activityUnassigned(0), '0 documents need an account');
    expect(en.activityUnassigned(1), '1 document needs an account');
    expect(en.activityUnassigned(2), '2 documents need an account');
  });
}
