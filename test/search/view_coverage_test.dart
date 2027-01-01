import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:suchi_companion/api/api_models.dart';
import 'package:suchi_companion/api/suchi_client.dart';
import 'package:suchi_companion/auth/session_controller.dart';
import 'package:suchi_companion/l10n/l10n.dart';
import 'package:suchi_companion/search/view_coverage.dart';
import 'package:suchi_companion/theme/suchi_theme.dart';

import '../support/mobile_app_harness.dart';

void main() {
  test(
    'tracker windows keep December visible and stop at the saved bounds',
    () {
      DateTimeRange window(String from, String to, DateTime now) =>
          trackerWindow((from: from, to: to, basis: 'issued'), now);

      final january = DateTime(2027);
      final short = window('2026-11', '2027-02', january);
      expect(short.start, DateTime(2026, 11));
      expect(short.end, DateTime(2027, 2));
      final ongoing = window('2025-06', '2027-12', january);
      expect(ongoing.start, DateTime(2026));
      expect(ongoing.end, DateTime(2026, 12));
      final past = window('2023-01', '2026-08', january);
      expect(past.start, DateTime(2025, 9));
      expect(past.end, DateTime(2026, 8));
      final future = window('2027-05', '2029-01', january);
      expect(future.start, DateTime(2027, 5));
      expect(future.end, DateTime(2028, 4));
    },
  );

  final view = SavedView.fromJson({
    'id': 7,
    'name': 'Statements',
    'display': 'list',
    'position': 0,
    'created_at': 1,
    'updated_at': 1,
    'filter_json':
        '{"coverage":{"from":"2023-12","to":"2024-02","basis":"issued"}}',
  });
  http.Response counts({int december = 2}) => jsonResponse({
    'months': [0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, december],
    'unknown': 3,
  });
  http.Response page(int id, {bool more = false}) => jsonResponse({
    'results': [
      {'id': id, 'title': 'Statement $id'},
    ],
    'has_more': more,
  });

  Future<SessionController> open(
    WidgetTester tester,
    FutureOr<http.Response> Function(Map<String, String>) respond, {
    void Function(int)? onOpen,
    SavedView? customView,
    String? search,
  }) async {
    final session = SessionController(
      vault: TestCredentialVault(),
      clientFactory: (origin, token) => SuchiClient(
        origin: origin,
        token: token,
        httpClient: MockClient((request) async {
          if (request.url.path == '/api/saved_views/7/coverage' ||
              request.url.path == '/api/documents/coverage') {
            return respond(request.url.queryParameters);
          }
          return archiveResponse(request);
        }),
      ),
    );
    addTearDown(session.dispose);
    await session.pairWithToken(
      serverAddress: 'https://suchi.example.com',
      token: 'a' * 64,
    );
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        theme: SuchiTheme.light,
        home: const Scaffold(),
      ),
    );
    unawaited(
      showViewCoverage(
        tester.element(find.byType(Scaffold)),
        view: search == null ? customView ?? view : null,
        query: search,
        client: session.client!,
        session: session,
        onOpenDocument: onOpen ?? (id) => fail('Unexpected open: $id'),
      ),
    );
    await tester.pumpAndSettle();
    return session;
  }

  testWidgets(
    'uses the saved window, loads only the requested page and opens its document',
    (tester) async {
      final requests = <Map<String, String>>[];
      int? opened;
      await open(tester, (query) {
        requests.add(query);
        return switch (query['page']) {
          '1' => page(21, more: true),
          '2' => page(22),
          _ => counts(),
        };
      }, onOpen: (id) => opened = id);
      expect(requests.single, {'basis': 'issued', 'year': '2024'});
      await tester.tap(find.byTooltip('Previous year'));
      await tester.pumpAndSettle();
      expect(requests.last, {'basis': 'issued', 'year': '2023'});
      expect(find.text('Saved range: Dec 2023 – Feb 2024'), findsOneWidget);
      expect(find.text('December 2023'), findsNothing);
      await tester.tap(find.text('Matched months (1)'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('December 2023'));
      await tester.pumpAndSettle();
      expect(requests, hasLength(3));
      expect(requests.last['month'], '12');
      expect(find.text('Statement 21'), findsOneWidget);
      await tester.tap(find.byTooltip('Next page'));
      await tester.pumpAndSettle();
      expect(requests.last, {
        'year': '2023',
        'basis': 'issued',
        'month': '12',
        'page': '2',
      });
      await tester.tap(find.text('Statement 22'));
      await tester.pumpAndSettle();
      expect(opened, 22);
      expect(find.text('Statements'), findsNothing);
    },
  );

  testWidgets(
    'changing basis supersedes a pending year, even on a narrow screen with large text',
    (tester) async {
      tester.view.physicalSize = const Size(320, 568);
      tester.view.devicePixelRatio = 1;
      tester.platformDispatcher.textScaleFactorTestValue = 2;
      addTearDown(tester.view.reset);
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      final pending = Completer<http.Response>();
      await open(tester, (query) {
        if (query['year'] == '2024') return counts();
        if (query['basis'] == 'issued') return pending.future;
        return counts(december: 19);
      });
      await tester.tap(find.byTooltip('Previous year'));
      await tester.pump();
      final field = tester.getRect(
        find.byType(DropdownButtonFormField<String>),
      );
      await tester.tap(find.text('Issued'));
      await tester.pump(const Duration(milliseconds: 400));
      final menu = tester.getRect(find.byType(ListView).last);
      expect(menu.left, field.left);
      expect(menu.right, field.right);
      await tester.ensureVisible(find.text('Document date').last);
      await tester.tap(find.text('Document date').last);
      await tester.pumpAndSettle();
      pending.complete(counts(december: 81));
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.text('Matched months (1)'));
      await tester.tap(find.text('Matched months (1)'));
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.text('19'));
      expect(find.text('19').hitTestable(), findsOneWidget);
      expect(find.text('81'), findsNothing);
    },
  );

  testWidgets(
    'missing endpoint explains unavailability; retry can open the unknown bucket',
    (tester) async {
      var unavailable = true;
      await open(tester, (query) {
        if (unavailable) return jsonResponse({}, status: 404);
        return query['month'] == 'unknown' ? page(34) : counts();
      });
      expect(find.textContaining('server doesn’t support'), findsOneWidget);
      unavailable = false;
      await tester.tap(find.text('Retry'));
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.text('Unknown month'));
      await tester.tap(find.text('Unknown month'));
      await tester.pumpAndSettle();
      expect(find.text('Statement 34'), findsOneWidget);
    },
  );

  testWidgets(
    'only elapsed months inside the saved range are gaps; unknown is separate',
    (tester) async {
      final requests = <Map<String, String>>[];
      await open(tester, (query) {
        requests.add(query);
        return query['month'] == 'unknown' ? page(42) : counts(december: 0);
      });
      await tester.tap(find.byTooltip('Previous year'));
      await tester.pumpAndSettle();
      expect(find.text('1 month to check'), findsOneWidget);
      expect(find.text('January 2023'), findsNothing);
      await tester.tap(find.text('December 2023'));
      await tester.pumpAndSettle();
      expect(requests, hasLength(2));
      expect(find.text('No matching documents.'), findsOneWidget);
      await tester.tap(find.text('Review unknown month (3)'));
      await tester.pumpAndSettle();
      expect(requests.last['month'], 'unknown');
      expect(find.text('Statement 42'), findsOneWidget);
    },
  );

  testWidgets(
    'multiple files count as one matched month, never as multiple months',
    (tester) async {
      await open(tester, (_) => counts(december: 4));
      expect(find.text('2 months to check'), findsOneWidget);
      expect(
        find.text('0 of 2 finished months matched in 2024.'),
        findsOneWidget,
      );
      await tester.tap(find.byTooltip('Previous year'));
      await tester.pumpAndSettle();
      expect(find.text('Every finished month has a match'), findsOneWidget);
    },
  );

  testWidgets('a refused monthly check does not imply the view is private', (
    tester,
  ) async {
    var code = 'token_route_forbidden';
    await open(
      tester,
      (_) => jsonResponse({'code': code, 'error': 'forbidden'}, status: 403),
    );
    expect(find.textContaining('Suchi v0.7.0 or later'), findsOneWidget);
    code = 'insufficient_scope';
    await tester.tap(find.byTooltip('Next year'));
    await tester.pumpAndSettle();
    expect(find.text('The server denied this monthly check.'), findsOneWidget);
    expect(find.text('No match'), findsNothing);
  });

  testWidgets('older servers rejecting coverage as an ID do not report gaps', (
    tester,
  ) async {
    await open(
      tester,
      (_) => jsonResponse({
        'error': {'code': 'bad_id', 'message': 'invalid id'},
      }, status: 400),
      search: 'sender:Northwind',
    );
    expect(
      find.text('This server doesn’t support one-time coverage checks.'),
      findsOneWidget,
    );
    expect(find.text('No match'), findsNothing);
  });

  testWidgets('current and future months cannot trigger a gap', (tester) async {
    final now = DateTime.now();
    final year = now.year;
    final month = now.month.toString().padLeft(2, '0');
    final upcoming = SavedView.fromJson({
      'id': 7,
      'name': 'Upcoming',
      'display': 'list',
      'position': 0,
      'created_at': 1,
      'updated_at': 1,
      'filter_json':
          '{"coverage":{"from":"$year-$month","to":"$year-12","basis":"issued"}}',
    });
    await open(tester, (_) => counts(december: 0), customView: upcoming);
    expect(find.text('No finished months in range'), findsOneWidget);
    expect(find.text('No match'), findsNothing);
  });

  testWidgets('sign-out dismisses coverage and discards a pending page', (
    tester,
  ) async {
    final pending = Completer<http.Response>();
    final session = await open(
      tester,
      (query) => query.containsKey('month') ? pending.future : counts(),
    );
    await tester.tap(find.byTooltip('Previous year'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Matched months (1)'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('December 2023'));
    await tester.pump();
    await session.signOut();
    pending.complete(page(99));
    await tester.pumpAndSettle();
    expect(find.text('Statement 99'), findsNothing);
    expect(find.byType(BottomSheet), findsNothing);
  });
}
