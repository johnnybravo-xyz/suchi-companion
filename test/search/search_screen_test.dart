import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:suchi_companion/api/api_models.dart';
import 'package:suchi_companion/api/suchi_client.dart';
import 'package:suchi_companion/auth/credential_vault.dart';
import 'package:suchi_companion/auth/session_controller.dart';
import 'package:suchi_companion/documents/thumbnail_cache.dart';
import 'package:suchi_companion/l10n/l10n.dart';
import 'package:suchi_companion/search/search_screen.dart';
import 'package:suchi_companion/search/saved_views.dart';
import 'package:suchi_companion/theme/suchi_theme.dart';

const _token =
    'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa';
final _origin = Uri.parse('https://suchi.example.com');
String _fixture(String name) =>
    File('test/fixtures/api/v1/$name').readAsStringSync();

void main() {
  test('snippet renderer interprets only exact mark tags', () {
    final spans = sanitizedHighlightSpans(
      'before <mark>match</mark> <script>unsafe</script>',
      highlightStyle: const TextStyle(fontWeight: FontWeight.w700),
    ).whereType<TextSpan>().toList();

    expect(
      spans.map((span) => span.text).join(),
      'before match <script>unsafe</script>',
    );
    expect(
      spans.singleWhere((span) => span.text == 'match').style?.fontWeight,
      FontWeight.w700,
    );
    expect(spans.last.text, contains('<script>'));
  });

  testWidgets('a late response cannot replace a newer query', (tester) async {
    final first = Completer<http.Response>();
    final transport = MockClient((request) async {
      if (request.url.path == '/api/handshake') {
        return http.Response(
          _fixture('handshake.json'),
          200,
          headers: {'content-type': 'application/json'},
        );
      }
      if (request.url.path == '/api/whoami') {
        return http.Response(
          _fixture('whoami.json'),
          200,
          headers: {'content-type': 'application/json'},
        );
      }
      final query = request.url.queryParameters['q'];
      if (query == 'first') return first.future;
      return _searchResponse(title: 'Newer result');
    });
    final session = SessionController(
      vault: _MemoryVault(),
      clientFactory: (origin, token) =>
          SuchiClient(origin: origin, token: token, httpClient: transport),
    );
    await session.pairWithToken(
      serverAddress: _origin.toString(),
      token: _token,
    );
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        theme: SuchiTheme.light,
        home: Scaffold(
          body: SearchScreen(
            client: session.client!,
            session: session,
            cache: ThumbnailMemoryCache(),
            onOpenDocument: (_) {},
            onOpenSavedView: (_) {},
          ),
        ),
      ),
    );

    await tester.enterText(
      find.byKey(const ValueKey('archive-search')),
      'first',
    );
    await tester.pump(const Duration(milliseconds: 321));
    await tester.enterText(
      find.byKey(const ValueKey('archive-search')),
      'second',
    );
    await tester.pump(const Duration(milliseconds: 321));
    await tester.pump();

    expect(find.text('Newer result'), findsOneWidget);

    first.complete(_searchResponse(title: 'Stale result'));
    await tester.pumpAndSettle();

    expect(find.text('Newer result'), findsOneWidget);
    expect(find.text('Stale result'), findsNothing);
  });

  testWidgets(
    'only Find in text opens a passage, and pending rows stay inert',
    (tester) async {
      final pending = Completer<http.Response>();
      final page =
          jsonDecode(_fixture('search-page.json')) as Map<String, dynamic>;
      page['results'][0]['snippet'] = 'March <mark>Electricity</mark> bill';
      final server = _SavedViewServer()
        ..search = (request) async =>
            request.url.queryParameters['q'] == 'electric'
            ? _jsonResponse(page)
            : pending.future;
      final session = await _pairedSession(server);
      addTearDown(session.dispose);
      final opened = <int>[];
      final passages = <(int, String)>[];
      await _showSearch(
        tester,
        session,
        onOpenResults: (id, ids) {
          expect(ids, [91, 92]);
          opened.add(id);
        },
        onOpenPassage: (hit, term) => passages.add((hit.id, term)),
      );
      final field = find.byKey(const ValueKey('archive-search'));
      await tester.enterText(field, 'electric');
      await tester.pump(const Duration(milliseconds: 321));
      await tester.pumpAndSettle();
      final excerpt = find.textContaining(
        'March Electricity bill',
        findRichText: true,
      );
      final title = find.text('March electricity bill');
      final findInText = find.text('Find in text');
      expect(findInText, findsOneWidget);
      expect(find.text('Restricted excerpt hidden'), findsOneWidget);
      await tester.tapAt(tester.getTopLeft(excerpt) + const Offset(100, 8));
      await tester.tap(title);
      await tester.tap(find.text('Restricted statement'));
      expect(opened, [91, 91, 92]);
      expect(passages, isEmpty);
      await tester.tap(findInText);
      expect(passages, [(91, 'Electricity')]);
      expect(opened, [91, 91, 92]);

      await tester.showKeyboard(field);
      tester.testTextInput.updateEditingValue(
        const TextEditingValue(
          text: '税金',
          composing: TextRange(start: 0, end: 2),
          selection: TextSelection.collapsed(offset: 2),
        ),
      );
      await tester.pump(const Duration(milliseconds: 400));
      expect(
        server.requests.where((r) => r.url.path == '/api/search/'),
        hasLength(1),
      );
      expect(title, findsOneWidget);
      await tester.tap(title, warnIfMissed: false);
      tester.testTextInput.updateEditingValue(
        const TextEditingValue(
          text: '税金',
          selection: TextSelection.collapsed(offset: 2),
        ),
      );
      await tester.pump();
      await tester.tap(excerpt, warnIfMissed: false);
      await tester.tap(findInText, warnIfMissed: false);
      await tester.pump(const Duration(milliseconds: 321));
      expect(server.requests.last.url.queryParameters['q'], '税金');
      expect(title, findsOneWidget);
      await tester.tap(title, warnIfMissed: false);
      expect(passages, hasLength(1));
      expect(opened, [91, 91, 92]);
      pending.complete(_searchResponse(title: 'Tax bill'));
      await tester.pumpAndSettle();
      expect(title, findsNothing);
      expect(find.text('Tax bill'), findsOneWidget);
    },
  );

  testWidgets('Find in text stays reachable after a wrapped excerpt', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(360, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final page =
        jsonDecode(_fixture('search-page.json')) as Map<String, dynamic>;
    page['results'][0]['snippet'] =
        'Connection agreement for the supply of low tension '
        '<mark>electrical</mark> energy at the address given above.';
    final server = _SavedViewServer()
      ..search = (_) async => _jsonResponse(page);
    final session = await _pairedSession(server);
    addTearDown(session.dispose);
    final passages = <String>[];
    await _showSearch(
      tester,
      session,
      scale: 1.5,
      onOpenPassage: (_, term) => passages.add(term),
    );
    await tester.enterText(
      find.byKey(const ValueKey('archive-search')),
      'electric',
    );
    await tester.pump(const Duration(milliseconds: 321));
    await tester.pumpAndSettle();
    final link = find.text('Find in text');
    await tester.ensureVisible(link);
    await tester.pumpAndSettle();
    await tester.tap(link);
    expect(passages, ['electrical']);
  });

  testWidgets('plain excerpts open only the document at large text sizes', (
    tester,
  ) async {
    final page =
        jsonDecode(_fixture('search-page.json')) as Map<String, dynamic>;
    page['results'][0]['snippet'] = 'Meter reading for March';
    final server = _SavedViewServer()
      ..search = (_) async => _jsonResponse(page);
    final session = await _pairedSession(server);
    addTearDown(session.dispose);
    final opened = <int>[];
    await _showSearch(
      tester,
      session,
      scale: 2,
      onOpenResults: (id, _) => opened.add(id),
      onOpenPassage: (_, _) => fail('No passage was highlighted'),
    );
    await tester.enterText(
      find.byKey(const ValueKey('archive-search')),
      'bill',
    );
    await tester.pump(const Duration(milliseconds: 321));
    await tester.pumpAndSettle();
    expect(find.text('Find in text'), findsNothing);
    await tester.tap(find.text('Meter reading for March', findRichText: true));
    expect(opened, [91]);
  });

  testWidgets('opening Search refreshes Saved Views from the server', (
    tester,
  ) async {
    final server = _SavedViewServer();
    final session = await _pairedSession(server);
    addTearDown(session.dispose);
    final views = SavedViewController(session: session);
    addTearDown(views.dispose);
    await _showSearch(tester, session, views: views, active: false);
    server.viewsBySystem[1] = [
      _savedView(id: 7, name: 'Server view', filterJson: '{"q":"updated"}'),
    ];

    await _showSearch(tester, session, views: views);
    expect(find.text('Server view'), findsOneWidget);
  });

  testWidgets(
    'language counts filter without text and save with a query at large text',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(320, 700));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final server = _SavedViewServer();
      final session = await _pairedSession(server);
      addTearDown(session.dispose);
      final views = SavedViewController(session: session);
      addTearDown(views.dispose);
      await views.reload();
      await _showSearch(tester, session, views: views, scale: 2);
      await tester.tap(find.text('Language'));
      await tester.pumpAndSettle();
      expect(find.text('17 documents'), findsOneWidget);
      await tester.tap(find.text('German (de)'));
      await tester.pumpAndSettle();
      expect(find.text('Saved-query result'), findsOneWidget);
      final searches = server.requests.where(
        (r) => r.url.path == '/api/search/',
      );
      expect(searches.single.url.queryParameters['lang'], 'de');
      expect(searches.single.url.queryParameters['q'], '');
      await tester.enterText(
        find.byKey(const ValueKey('archive-search')),
        'tax',
      );
      await tester.pump(const Duration(milliseconds: 321));
      await tester.pumpAndSettle();
      expect(searches.last.url.queryParameters['lang'], 'de');
      expect(searches.last.url.queryParameters['q'], 'tax');
      await tester.tap(find.byKey(const ValueKey('save-view')));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byKey(const ValueKey('saved-view-name')),
        'German bills',
      );
      await tester.pump();
      await tester.tap(find.widgetWithText(FilledButton, 'Save'));
      await tester.pumpAndSettle();
      expect(views.entries.single.filter?.query, 'tax lang:de');
      await tester.tap(find.byTooltip('Clear language filter'));
      await tester.pumpAndSettle();
      expect(searches.last.url.queryParameters['lang'], isNull);
      expect(searches.last.url.queryParameters['q'], 'tax');
    },
  );

  testWidgets('tracking stores the chosen year without narrowing the search', (
    tester,
  ) async {
    final server = _SavedViewServer();
    final session = await _pairedSession(server);
    addTearDown(session.dispose);
    final views = SavedViewController(session: session);
    addTearDown(views.dispose);
    await views.reload();
    await _showSearch(tester, session, views: views);
    await tester.enterText(
      find.byKey(const ValueKey('archive-search')),
      'electricity',
    );
    await tester.pump(const Duration(milliseconds: 321));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('save-view')));
    await tester.pumpAndSettle();
    await tester.enterText(
      find.byKey(const ValueKey('saved-view-name')),
      'Monthly bills',
    );
    await tester.tap(find.text('Track monthly gaps'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Previous year'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(FilledButton, 'Save'));
    await tester.pumpAndSettle();
    final year = DateTime.now().year - 1;
    final filter = views.entries.single.filter!;
    expect(filter.coverage, (
      from: '$year-01',
      to: '$year-12',
      basis: 'document',
    ));
    expect(filter.query, 'electricity');
  });

  testWidgets(
    'older servers can still search when language counts are unavailable',
    (tester) async {
      final server = _SavedViewServer()
        ..languages = () async => http.Response('', 404);
      final session = await _pairedSession(server);
      addTearDown(session.dispose);
      await _showSearch(tester, session);
      await tester.tap(find.text('Language'));
      await tester.pumpAndSettle();
      expect(
        find.text('Language filters are unavailable on this server.'),
        findsOneWidget,
      );
      await tester.tap(find.byType(CloseButton));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byKey(const ValueKey('archive-search')),
        'normal',
      );
      await tester.pump(const Duration(milliseconds: 321));
      await tester.pumpAndSettle();
      expect(find.text('Saved-query result'), findsOneWidget);
    },
  );

  testWidgets(
    'one-time coverage uses the active search for counts and undated files without saving',
    (tester) async {
      final server = _SavedViewServer();
      final session = await _pairedSession(server);
      addTearDown(session.dispose);
      await _showSearch(tester, session);
      await tester.enterText(
        find.byKey(const ValueKey('archive-search')),
        'sender:Northwind',
      );
      await tester.pump(const Duration(milliseconds: 321));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Check months'));
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.text('Unknown month'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Unknown month'));
      await tester.pumpAndSettle();
      expect(find.text('Unsorted statement'), findsOneWidget);
      final reads = server.requests.where(
        (r) => r.url.path == '/api/documents/coverage',
      );
      expect(reads.map((r) => r.url.queryParameters['q']), [
        'sender:Northwind',
        'sender:Northwind',
      ]);
      expect(reads.last.url.queryParameters['month'], 'unknown');
      expect(server.requests.where((r) => r.method == 'POST'), isEmpty);
    },
  );

  testWidgets(
    'Search loads tracker rows on demand and discards a late account response',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(390, 900));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final pending = Completer<http.Response>();
      final server = _SavedViewServer()
        ..viewsBySystem[1] = [
          for (var id = 1; id <= 36; id++)
            _savedView(
              id: id,
              name: id == 1
                  ? 'HDFC Bank Infinia Credit Card Statements'
                  : 'Rent $id',
              filterJson: '{"coverage":{"from":"2023-12","to":"2024-03","basis":"issued","start_month":4}}',
            ),
        ]
        ..coverage = (request) async {
          if (request.url.path == '/api/saved_views/1/coverage') {
            return pending.future;
          }
          if (request.url.path == '/api/saved_views/2/coverage') {
            return _jsonResponse({}, status: 403);
          }
          return _jsonResponse({
            'months': request.url.queryParameters['year'] == '2023'
                ? [...List.filled(11, 0), 2]
                : [1, 0, 0, ...List.filled(9, 0)],
            'unknown': 0,
          });
        };
      final session = await _pairedSession(server);
      addTearDown(session.dispose);
      final views = SavedViewController(session: session);
      addTearDown(views.dispose);
      await views.reload();
      final reads = server.requests.where(
        (r) => r.url.path.endsWith('/coverage'),
      );
      await _showSearch(tester, session, views: views, active: false);
      expect(reads, isEmpty);
      await _showSearch(tester, session, views: views);
      expect(reads.map((r) => r.url.queryParameters['year']), [
        for (var i = 0; i < 3; i++) ...['2023', '2024'],
      ]);
      expect(find.textContaining('Tap to check'), findsOneWidget);
      expect(
        find.textContaining(
          RegExp('Dec 2023 – Mar 2024.*Check Feb, Mar'),
          findRichText: true,
        ),
        findsOneWidget,
      );
      expect(find.text('Rent 4'), findsNothing);
      await tester.tap(find.text('Rent 3'));
      await tester.pumpAndSettle();
      expect(find.text('February 2024'), findsOneWidget);
      expect(reads, hasLength(6));
      await tester.tap(find.byType(CloseButton));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Show all 36 views'));
      await tester.pumpAndSettle();
      expect(find.text('Rent 4'), findsOneWidget);
      expect(reads.length, lessThan(36));
      await session.signOut();
      pending.complete(
        _jsonResponse({'months': List.filled(12, 1), 'unknown': 0}),
      );
      await tester.pumpAndSettle();
      expect(
        find.textContaining('Up to date', findRichText: true),
        findsNothing,
      );
      expect(find.text('Rent 3'), findsNothing);
    },
  );

  testWidgets('a later 401 expires the session after another year fails', (
    tester,
  ) async {
    final pending = Completer<http.Response>();
    final server = _trackerServer('2023-12', '2024-01')
      ..coverage = (request) async =>
          request.url.queryParameters['year'] == '2023'
          ? _jsonResponse({}, status: 500)
          : pending.future;
    final session = await _pairedSession(server);
    addTearDown(session.dispose);
    final views = SavedViewController(session: session);
    addTearDown(views.dispose);
    await views.reload();
    await _showSearch(tester, session, views: views);
    pending.complete(_jsonResponse({}, status: 401));
    await tester.pumpAndSettle();
    expect(session.state, SessionState.expired);
  });

  testWidgets('a failed tracker opens the nearest saved year', (tester) async {
    final server = _trackerServer('2020-01', '2023-12')
      ..coverage = (_) async => _jsonResponse({}, status: 500);
    final session = await _pairedSession(server);
    addTearDown(session.dispose);
    final views = SavedViewController(session: session);
    addTearDown(views.dispose);
    await views.reload();
    await _showSearch(tester, session, views: views);
    await tester.tap(find.byKey(const ValueKey('tracker-1')));
    await tester.pumpAndSettle();
    expect(server.requests.last.url.queryParameters['year'], '2023');
  });

  testWidgets('a fixed strip refreshes at month end and after suspension', (
    tester,
  ) async {
    var now = DateTime(2026, 1, 31, 23, 59, 55);
    final server = _trackerServer('2026-01', '2026-12')
      ..coverage = (_) async =>
          _jsonResponse({'months': List.filled(12, 0), 'unknown': 0});
    final session = await _pairedSession(server);
    addTearDown(session.dispose);
    final views = SavedViewController(session: session);
    addTearDown(views.dispose);
    await views.reload();
    await _showSearch(tester, session, views: views, now: () => now);
    Finder status(String text) => find.textContaining(text, findRichText: true);
    expect(status('Not due yet'), findsOneWidget);

    now = DateTime(2026, 2);
    await tester.pump(const Duration(seconds: 5));
    await tester.pumpAndSettle();
    expect(status('Check Jan'), findsOneWidget);

    final lifecycle = tester.binding.handleAppLifecycleStateChanged;
    lifecycle(AppLifecycleState.inactive);
    lifecycle(AppLifecycleState.hidden);
    lifecycle(AppLifecycleState.paused);
    now = DateTime(2026, 3);
    lifecycle(AppLifecycleState.hidden);
    lifecycle(AppLifecycleState.inactive);
    lifecycle(AppLifecycleState.resumed);
    await tester.pumpAndSettle();
    expect(status('Check Jan, Feb'), findsOneWidget);
  });

  testWidgets('a December gap opens the previous year, not January', (
    tester,
  ) async {
    final server = _SavedViewServer()
      ..viewsBySystem[1] = [
        _savedView(
          id: 1,
          name: 'Rent',
          filterJson:
              '{"coverage":{"from":"2023-12","to":"2024-01","basis":"issued"}}',
        ),
      ]
      ..coverage = (request) async => _jsonResponse({
        'months': request.url.queryParameters['year'] == '2023'
            ? List.filled(12, 0)
            : [2, ...List.filled(11, 0)],
        'unknown': 0,
      });
    final session = await _pairedSession(server);
    addTearDown(session.dispose);
    final views = SavedViewController(session: session);
    addTearDown(views.dispose);
    await views.reload();
    await _showSearch(tester, session, views: views);
    expect(
      find.textContaining('Check Dec', findRichText: true),
      findsOneWidget,
    );
    await tester.tap(find.text('Rent'));
    await tester.pumpAndSettle();
    expect(find.text('December 2023'), findsOneWidget);
    expect(find.text('No match'), findsOneWidget);
  });

  testWidgets(
    'large type keeps the tracker menu and expansion available on a narrow phone',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(320, 844));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final server = _SavedViewServer()
        ..viewsBySystem[1] = [
          for (var id = 1; id <= 4; id++)
            _savedView(
              id: id,
              name: 'Building society monthly statement $id',
              filterJson: '{"coverage":{"from":"2099-01","to":"2099-12","basis":"document"}}',
            ),
        ]
        ..coverage = (_) async =>
            _jsonResponse({'months': List.filled(12, 0), 'unknown': 0});
      final session = await _pairedSession(server);
      addTearDown(session.dispose);
      final views = SavedViewController(session: session);
      addTearDown(views.dispose);
      await views.reload();
      await _showSearch(tester, session, views: views, scale: 2);
      expect(
        find.textContaining('Not due yet', findRichText: true),
        findsWidgets,
      );
      final list = find
          .descendant(
            of: find.byType(ListView),
            matching: find.byType(Scrollable),
          )
          .first;
      await tester.scrollUntilVisible(
        find.text('Show all 4 views').hitTestable(),
        200,
        scrollable: list,
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Show all 4 views'));
      await tester.pumpAndSettle();
      final menu = find.byTooltip(
        'Actions for Building society monthly statement 4',
      );
      await tester.scrollUntilVisible(
        menu.hitTestable(),
        180,
        scrollable: list,
      );
      await tester.pumpAndSettle();
      await tester.tap(menu);
      await tester.pumpAndSettle();
      expect(find.text('Open documents'), findsOneWidget);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.text('Show fewer'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Show fewer'));
      await tester.pumpAndSettle();
      expect(menu, findsNothing);
    },
  );

  testWidgets(
    'compare only tracked views above Saved Views; drill in, retry and preserve each basis',
    (tester) async {
      final server = _SavedViewServer()
        ..viewsBySystem[1] = [
          _savedView(
            id: 7,
            name: 'Bills',
            filterJson: '{"coverage":{"from":"2025-01","to":"2025-12","basis":"issued"}}',
          ),
          _savedView(
            id: 8,
            name: 'Payslips',
            ownerId: 5,
            filterJson: '{"coverage":{"from":"2025-02","to":"2025-12","basis":"service"}}',
          ),
          _savedView(id: 9, name: 'Annual', filterJson: '{"q":"annual"}'),
        ];
      final session = await _pairedSession(server);
      addTearDown(session.dispose);
      final views = SavedViewController(session: session);
      addTearDown(views.dispose);
      await views.reload();
      await _showSearch(tester, session, views: views);
      expect(
        tester.getTopLeft(find.text('RECURRING DOCUMENTS')).dy,
        lessThan(tester.getTopLeft(find.text('SAVED VIEWS')).dy),
      );
      final reads = server.requests.where(
        (r) => r.url.path.endsWith('/coverage'),
      );
      expect(reads.map((r) => r.url.queryParameters['basis']), [
        'issued',
        'service',
      ]);
      expect(
        find.textContaining('12 months to check', findRichText: true),
        findsOneWidget,
      );
      expect(find.byTooltip('Shared with you'), findsOneWidget);
      await tester.tap(find.byTooltip('Actions for Payslips'));
      await tester.pumpAndSettle();
      expect(find.text('Open documents'), findsOneWidget);
      expect(find.text('Delete view'), findsNothing);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(find.text('Bills'), findsOneWidget);
      await tester.tap(find.byTooltip('Actions for Bills'));
      await tester.pumpAndSettle();
      expect(find.text('Open documents'), findsOneWidget);
      expect(find.text('Delete view'), findsOneWidget);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('tracker-7')));
      await tester.pumpAndSettle();
      expect(find.text('January 2025'), findsOneWidget);
      expect(find.text('No match'), findsNWidgets(12));
      await tester.tap(find.byType(CloseButton));
      await tester.pumpAndSettle();
      expect(reads, hasLength(2));
      server.failComparison = true;
      await tester.tap(find.text('Compare all'));
      await tester.pumpAndSettle();
      expect(reads.map((r) => r.url.queryParameters['basis']), [
        'issued',
        'service',
        'issued',
        'service',
      ]);
      expect(
        reads.every((r) => !r.url.queryParameters.containsKey('q')),
        isTrue,
      );
      expect(find.text('Issued · 12 to check'), findsOneWidget);
      await tester.ensureVisible(find.text('Retry'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Retry'));
      await tester.pumpAndSettle();
      expect(find.text('Service · 10 to check'), findsOneWidget);
      expect(reads, hasLength(5));
      await tester.ensureVisible(find.text('Mar').last);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Mar').last);
      await tester.pumpAndSettle();
      expect(find.text('March 2025'), findsOneWidget);
      expect(find.text('No matching documents.'), findsOneWidget);
      expect(reads, hasLength(5));
      await tester.tap(find.byType(BackButton));
      await tester.pumpAndSettle();
      expect(find.text('10 months to check'), findsOneWidget);
      await tester.tap(find.byType(BackButton));
      await tester.pumpAndSettle();
      expect(find.text('Service · 10 to check'), findsOneWidget);
      final basis = find.byType(DropdownButtonFormField<String>);
      await tester.ensureVisible(basis);
      await tester.pumpAndSettle();
      final field = tester.getRect(basis);
      await tester.tap(basis);
      await tester.pumpAndSettle();
      final menu = tester.getRect(find.byType(ListView).last);
      expect(menu.left, field.left);
      expect(menu.right, field.right);
      await tester.tap(find.text('Issued').last);
      await tester.pumpAndSettle();
      expect(find.text('Issued · 10 to check'), findsOneWidget);
      await session.signOut();
      await tester.pumpAndSettle();
      expect(find.byType(BottomSheet), findsNothing);
    },
  );

  testWidgets('Saved Views sync, open, create, and delete through the server', (
    tester,
  ) async {
    final server = _SavedViewServer()
      ..viewsBySystem[1] = [
        _savedView(
          id: 7,
          name: 'Annual statements',
          filterJson: '{"q":"annual statements"}',
        ),
        _savedView(
          id: 9,
          name: 'Family bills',
          filterJson: '{"q":"utilities"}',
          ownerId: 5,
          position: 42,
        ),
      ];
    final session = await _pairedSession(server);
    addTearDown(session.dispose);
    final views = SavedViewController(session: session);
    addTearDown(views.dispose);
    await views.reload();
    SavedView? opened;

    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        theme: SuchiTheme.light,
        home: Scaffold(
          body: SearchScreen(
            client: session.client!,
            session: session,
            cache: ThumbnailMemoryCache(),
            savedViews: views,
            onOpenDocument: (_) {},
            onOpenSavedView: (view) => opened = view,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('RECURRING DOCUMENTS'), findsOneWidget);
    expect(find.textContaining('Save a search with'), findsNothing);
    expect(find.text('SAVED VIEWS'), findsOneWidget);
    expect(find.text('Synced with your Suchi server.'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('saved-view-9')));
    expect(opened?.filter?.query, 'utilities');
    expect(find.byTooltip('Delete Family bills'), findsNothing);
    expect(await views.remove(9), isFalse);
    expect(server.requests.where((r) => r.method == 'DELETE'), isEmpty);
    await tester.tap(find.byKey(const ValueKey('saved-view-7')));
    expect(opened?.id, 7);
    expect(opened?.filter?.query, 'annual statements');
    expect(find.byIcon(Icons.calendar_month_outlined), findsNothing);

    await tester.enterText(
      find.byKey(const ValueKey('archive-search')),
      'quarterly tax',
    );
    await tester.pump(const Duration(milliseconds: 321));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('save-view')));
    await tester.pumpAndSettle();
    await tester.enterText(
      find.byKey(const ValueKey('saved-view-name')),
      'Quarterly review',
    );
    await tester.pump();
    await tester.tap(find.widgetWithText(FilledButton, 'Save'));
    await tester.pumpAndSettle();

    final create = server.requests.lastWhere(
      (request) =>
          request.method == 'POST' && request.url.path == '/api/saved_views/',
    );
    expect(jsonDecode(create.body), {
      'name': 'Quarterly review',
      'filter_json': '{"q":"quarterly tax"}',
      'display': 'list',
      'position': 1,
      'shared': false,
    });
    expect(
      views.entries.map((view) => view.name),
      contains('Quarterly review'),
    );

    await tester.enterText(find.byKey(const ValueKey('archive-search')), '');
    await tester.pumpAndSettle();
    expect(find.text('Quarterly review'), findsOneWidget);
    await tester.tap(find.byTooltip('Delete Quarterly review'));
    await tester.pumpAndSettle();
    expect(
      views.entries.map((view) => view.name),
      isNot(contains('Quarterly review')),
    );
    expect(
      server.requests.any(
        (request) =>
            request.method == 'DELETE' &&
            request.url.path == '/api/saved_views/8',
      ),
      isTrue,
    );
  });

  test('Saved View failures retain the last server-backed list', () async {
    final l10n = await AppLocalizations.delegate.load(const Locale('en'));
    final server = _SavedViewServer()
      ..viewsBySystem[1] = [
        _savedView(
          id: 7,
          name: 'Annual statements',
          filterJson: '{"q":"annual statements"}',
        ),
      ];
    final session = await _pairedSession(server);
    addTearDown(session.dispose);
    final views = SavedViewController(session: session);
    addTearDown(views.dispose);
    await views.reload();

    server.failDelete = true;
    expect(await views.remove(7), isFalse);
    expect(views.entries.single.id, 7);
    expect(views.errorMessage!(l10n), contains('could not be deleted'));

    server.failDelete = false;
    server.failCreate = true;
    expect(await views.save(name: 'New View', query: 'tax'), isFalse);
    expect(views.entries.single.id, 7);
    expect(views.errorMessage!(l10n), contains('could not be created'));

    server.failCreate = false;
    server.failList = true;
    await views.reload();
    expect(views.entries.single.id, 7);
    expect(views.errorMessage!(l10n), contains('could not be loaded'));
  });

  test('late Saved View reads cannot cross account transitions', () async {
    var systemId = 1;
    final pending = Completer<http.Response>();
    final started = Completer<void>();
    final server = _SavedViewServer(systemId: () => systemId)
      ..viewsBySystem[2] = [
        _savedView(
          id: 22,
          name: 'Family archive',
          filterJson: '{"q":"family"}',
        ),
      ]
      ..nextList = pending
      ..nextListStarted = started;
    final session = await _pairedSession(server);
    addTearDown(session.dispose);
    final views = SavedViewController(session: session);
    addTearDown(views.dispose);
    await started.future;

    await session.signOut();
    expect(views.entries, isEmpty);
    systemId = 2;
    await session.pairWithToken(
      serverAddress: _origin.toString(),
      token: _token,
    );
    await views.reload();
    expect(views.entries.single.name, 'Family archive');

    pending.complete(
      _savedViewsResponse([
        _savedView(
          id: 7,
          name: 'Private archive',
          filterJson: '{"q":"private"}',
        ),
      ]),
    );
    await Future<void>.delayed(Duration.zero);
    expect(views.entries.single.name, 'Family archive');
  });
}

Future<void> _showSearch(
  WidgetTester tester,
  SessionController session, {
  SavedViewController? views,
  bool active = true,
  DateTime Function() now = DateTime.now,
  double scale = 1,
  void Function(int, List<int>)? onOpenResults,
  void Function(SearchHit, String)? onOpenPassage,
}) async {
  await tester.pumpWidget(
    MaterialApp(
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      theme: SuchiTheme.light,
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context)
            .copyWith(textScaler: TextScaler.linear(scale)),
        child: child!,
      ),
      home: Scaffold(
        body: SearchScreen(
          client: session.client!,
          session: session,
          cache: ThumbnailMemoryCache(),
          savedViews: views,
          active: active,
          now: now,
          onOpenDocument: (_) => fail('Should open in result context'),
          onOpenSavedView: (_) {},
          onOpenResults: onOpenResults,
          onOpenPassage: onOpenPassage,
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

Future<SessionController> _pairedSession(_SavedViewServer server) async {
  final session = SessionController(
    vault: _MemoryVault(),
    clientFactory: (origin, token) => SuchiClient(
      origin: origin,
      token: token,
      httpClient: MockClient(server.handle),
    ),
  );
  await session.pairWithToken(serverAddress: _origin.toString(), token: _token);
  return session;
}

_SavedViewServer _trackerServer(String from, String to) => _SavedViewServer()
  ..viewsBySystem[1] = [
    _savedView(
      id: 1,
      name: 'Rent',
      filterJson: '{"coverage":{"from":"$from","to":"$to","basis":"issued"}}',
    ),
  ];

final class _SavedViewServer {
  _SavedViewServer({int Function()? systemId})
    : _systemId = systemId ?? (() => 1);

  final int Function() _systemId;
  final viewsBySystem = <int, List<Map<String, Object?>>>{};
  final requests = <http.Request>[];
  Future<http.Response> Function(http.Request request)? search;
  Future<http.Response> Function(http.Request request)? coverage;
  bool failComparison = false;
  Future<http.Response> Function()? languages;
  bool failList = false;
  bool failCreate = false;
  bool failDelete = false;
  int nextId = 8;
  Completer<http.Response>? nextList;
  Completer<void>? nextListStarted;

  Future<http.Response> handle(http.Request request) async {
    requests.add(request);
    final path = request.url.path;
    if (path == '/api/handshake') {
      return http.Response(
        _fixture('handshake.json'),
        200,
        headers: {'content-type': 'application/json'},
      );
    }
    if (path == '/api/whoami') {
      final who = jsonDecode(_fixture('whoami.json')) as Map<String, dynamic>;
      final systemId = _systemId();
      who['system_id'] = systemId;
      who['system_name'] = systemId == 1 ? 'Archive' : 'Family archive';
      who['system_code'] = systemId == 1 ? '' : 'F02';
      return _jsonResponse(who);
    }
    if (path == '/api/logout') return http.Response('', 204);
    if (path == '/api/documents/coverage') {
      if (request.url.queryParameters['month'] == 'unknown') {
        return _jsonResponse({
          'results': [
            {'id': 27, 'title': 'Unsorted statement'},
          ],
          'has_more': false,
        });
      }
      return _jsonResponse({'months': List.filled(12, 1), 'unknown': 1});
    }
    if (path.endsWith('/coverage') && coverage != null) {
      return coverage!(request);
    }
    if (path == '/api/saved_views/8/coverage') {
      if (failComparison) {
        failComparison = false;
        return _jsonResponse({}, status: 503);
      }
      return _jsonResponse({
        'months': [0, 2, ...List.filled(10, 0)],
        'unknown': 2,
      });
    }
    if (path == '/api/saved_views/7/coverage') {
      return _jsonResponse({'months': List.filled(12, 0), 'unknown': 0});
    }
    if (path == '/api/languages/') {
      if (languages != null) return languages!();
      return _jsonResponse({
        'languages': [
          {'code': 'de', 'count': 17},
        ],
      });
    }
    if (path == '/api/search/') {
      if (search != null) return search!(request);
      return _searchResponse(title: 'Saved-query result');
    }
    if (path == '/api/saved_views/' && request.method == 'GET') {
      final pending = nextList;
      nextList = null;
      final started = nextListStarted;
      nextListStarted = null;
      if (started != null && !started.isCompleted) started.complete();
      if (pending != null) return pending.future;
      if (failList) {
        return _jsonResponse({
          'message': 'Saved Views are unavailable.',
        }, status: 503);
      }
      final views = viewsBySystem[_systemId()] ?? const [];
      return _savedViewsResponse(
        request.url.queryParameters['include'] == 'shared'
            ? views
            : views.where((view) => view['owner_id'] == null),
      );
    }
    if (path == '/api/saved_views/' && request.method == 'POST') {
      if (failCreate) {
        return _jsonResponse({
          'message': 'Saved View already exists.',
        }, status: 409);
      }
      final body = jsonDecode(request.body) as Map<String, dynamic>;
      final id = nextId++;
      (viewsBySystem[_systemId()] ??= []).add(
        _savedView(
          id: id,
          name: body['name'] as String,
          filterJson: body['filter_json'] as String,
          position: body['position'] as int,
        ),
      );
      return _jsonResponse({'id': id}, status: 201);
    }
    final delete = RegExp(r'^/api/saved_views/(\d+)$').firstMatch(path);
    if (delete != null && request.method == 'DELETE') {
      if (failDelete) {
        return _jsonResponse({
          'message': 'Saved View could not be deleted.',
        }, status: 503);
      }
      final id = int.parse(delete.group(1)!);
      viewsBySystem[_systemId()]?.removeWhere((view) => view['id'] == id);
      return http.Response('', 204);
    }
    return http.Response('', 404);
  }
}

Map<String, Object?> _savedView({
  required int id,
  required String name,
  required String filterJson,
  int position = 0,
  int? ownerId,
}) => {
  'id': id,
  'name': name,
  'filter_json': filterJson,
  'display': 'list',
  'position': position,
  'shared': ownerId != null,
  'owner_id': ?ownerId,
  'created_at': 1770000000,
  'updated_at': 1770000000,
};

http.Response _savedViewsResponse(Iterable<Map<String, Object?>> views) {
  final results = views.toList();
  return _jsonResponse({
    'count': results.length,
    'next': null,
    'previous': null,
    'results': results,
  });
}

http.Response _jsonResponse(Object body, {int status = 200}) => http.Response(
  jsonEncode(body),
  status,
  headers: {'content-type': 'application/json'},
);

http.Response _searchResponse({required String title}) => http.Response(
  jsonEncode({
    'count': 1,
    'next': null,
    'previous': null,
    'results': [
      {
        'id': 17,
        'title': title,
        'snippet': '',
        'rank': 1.0,
        'created_at': 1770000000,
        'mime_type': 'application/pdf',
        'sensitivity': 'restricted',
      },
    ],
  }),
  200,
  headers: {'content-type': 'application/json'},
);

final class _MemoryVault implements CredentialVault {
  @override
  Future<void> clear() async {}

  @override
  Future<StoredCredentials?> read() async => null;

  @override
  Future<void> save(StoredCredentials credentials) async {}
}
