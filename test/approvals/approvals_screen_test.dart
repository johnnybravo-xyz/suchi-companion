import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:suchi_companion/api/api_error.dart';
import 'package:suchi_companion/api/suchi_client.dart';
import 'package:suchi_companion/approvals/approvals_controller.dart';
import 'package:suchi_companion/approvals/approvals_screen.dart';
import 'package:suchi_companion/auth/session_controller.dart';
import 'package:suchi_companion/detail/document_detail_screen.dart';
import 'package:suchi_companion/l10n/l10n.dart';
import 'package:suchi_companion/shell/shell.dart';
import 'package:suchi_companion/theme/suchi_theme.dart';
import 'package:suchi_companion/widgets/suchi_widgets.dart';

import '../support/mobile_app_harness.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late MobileAppHarness harness;
  late _ReviewBackend backend;

  setUp(() async {
    backend = _ReviewBackend();
    harness = MobileAppHarness();
    await harness.initialize(
      transportFactory: () => MockClient(backend.handle),
    );
  });

  tearDown(() async {
    await harness.close();
  });

  Future<ApprovalsController> openReviews(WidgetTester tester) async {
    await _pumpShell(tester, harness);
    await tester.tap(find.byKey(const ValueKey('approvals-inbox-card')));
    await tester.pumpAndSettle();
    final screen = tester.widget<ApprovalsScreen>(find.byType(ApprovalsScreen));
    return screen.controller;
  }

  testWidgets(
    'profile opens account details without losing Inbox or Documents',
    (tester) async {
      await _pumpShell(
        tester,
        harness,
        size: const Size(320, 700),
        textScale: 1,
      );

      expect(find.byType(SuchiPageHeader), findsOneWidget);
      expect(find.byType(CircleAvatar), findsOneWidget);
      expect(
        find.byKey(const ValueKey('approvals-inbox-card')),
        findsOneWidget,
      );
      expect(find.text('7 approvals need your review'), findsOneWidget);
      expect(find.textContaining('Suchi suggested'), findsNothing);
      expect(find.byIcon(Icons.compare_arrows), findsNothing);
      final cardBounds = tester.getRect(
        find.byKey(const ValueKey('approvals-inbox-card')),
      );
      expect(cardBounds.height, greaterThanOrEqualTo(80));
      expect(tester.takeException(), isNull);

      await tester.tap(find.byType(CircleAvatar));
      await tester.pumpAndSettle();
      expect(find.text('Account details'), findsOneWidget);
      expect(find.text('FILING TREE'), findsOneWidget);
      expect(find.widgetWithText(SelectableText, 'Household'), findsOneWidget);
      expect(find.text('https://suchi.example.com'), findsOneWidget);
      expect(find.byType(ApprovalsScreen), findsNothing);
      await tester.tap(find.text('Close'));
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const ValueKey('approvals-inbox-card')));
      await tester.pumpAndSettle(
        const Duration(milliseconds: 100),
        EnginePhase.sendSemanticsUpdate,
        const Duration(seconds: 2),
      );

      expect(find.byType(ApprovalsScreen), findsOneWidget);
      expect(
        ModalRoute.of(tester.element(find.byType(ApprovalsScreen)))
            ?.settings
            .name,
        '/approvals',
      );
      expect(find.text('Account 7 electricity bill'), findsOneWidget);
      expect(find.text('Below review threshold'), findsNothing);

      await tester.tap(find.byKey(const ValueKey('open-approval-document-93')));
      await tester.pumpAndSettle();
      expect(find.byType(DocumentDetailScreen), findsOneWidget);
      expect(
        ModalRoute.of(tester.element(find.byType(DocumentDetailScreen)))
            ?.settings
            .name,
        '/documents/93',
      );
      await tester.pageBack();
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);

      await tester.scrollUntilVisible(
        find.byKey(const ValueKey('approval-303')),
        400,
        scrollable: find.byType(Scrollable),
      );
      await tester.pumpAndSettle();
      expect(find.text('PIPELINE RESCAN'), findsOneWidget);

      await tester.scrollUntilVisible(
        find.byKey(const ValueKey('document-change-approval-306')),
        400,
        scrollable: find.byType(Scrollable),
      );
      await tester.pumpAndSettle();
      expect(find.text('Service agreement'), findsOneWidget);
      expect(find.text('CORRESPONDENT'), findsOneWidget);
      expect(find.text('Acme Utilities'), findsOneWidget);

      await tester.scrollUntilVisible(
        find.byKey(const ValueKey('approval-304')),
        400,
        scrollable: find.byType(Scrollable),
      );
      await tester.pumpAndSettle();
      expect(find.text('Supplier invoice'), findsOneWidget);

      await tester.scrollUntilVisible(
        find.byKey(const ValueKey('date-approval-401')),
        400,
        scrollable: find.byType(Scrollable),
      );
      await tester.pumpAndSettle();
      expect(find.text('Renewal date'), findsOneWidget);
      expect(tester.takeException(), isNull);

      await tester.pageBack();
      await tester.pumpAndSettle();
      await tester.tap(find.text('Documents').last);
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('approvals-inbox-card')), findsNothing);
      expect(find.byType(CircleAvatar), findsOneWidget);
      await tester.tap(find.byType(CircleAvatar));
      await tester.pumpAndSettle();
      expect(find.text('Account details'), findsOneWidget);
      expect(find.text('https://suchi.example.com'), findsOneWidget);
      expect(find.byType(ApprovalsScreen), findsNothing);
      await tester.tap(find.text('Close'));
      await tester.pumpAndSettle();

      await tester.tap(find.text('Inbox').last);
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('approvals-inbox-card')));
      await tester.pumpAndSettle();
      expect(
        ModalRoute.of(tester.element(find.byType(ApprovalsScreen)))
            ?.settings
            .name,
        '/approvals',
      );
      await tester.runAsync(harness.services.session.signOut);
      await tester.pumpAndSettle();
      expect(find.byType(ApprovalsScreen), findsNothing);
      expect(find.text('Signed out'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await _unmountShell(tester);
    },
  );

  testWidgets(
    'Inbox counts open, claimed and date reviews beyond the first batch',
    (tester) async {
      // One of the six returned approvals is claimed. One more is still open.
      backend.moreOpen = 1;
      await _pumpShell(tester, harness);
      await tester.tap(find.text('8 approvals need your review'));
      await tester.pumpAndSettle();
      expect(find.textContaining('Showing 6 of 7 approvals'), findsOneWidget);

      backend.moreOpen = 0;
      final screen = tester.widget<ApprovalsScreen>(
        find.byType(ApprovalsScreen),
      );
      await screen.controller.reload();
      await tester.pumpAndSettle();
      expect(find.textContaining('Showing '), findsNothing);
      await tester.pageBack();
      await tester.pumpAndSettle();
      expect(find.text('7 approvals need your review'), findsOneWidget);
      await _unmountShell(tester);
    },
  );

  testWidgets('approval cards fit a 320px viewport at 200% text', (
    tester,
  ) async {
    final controller = ApprovalsController(session: harness.services.session);
    addTearDown(controller.dispose);
    await controller.reload();
    await tester.binding.setSurfaceSize(const Size(320, 700));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        theme: SuchiTheme.light,
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context)
              .copyWith(textScaler: const TextScaler.linear(2)),
          child: child!,
        ),
        home: ApprovalsScreen(
          controller: controller,
          session: harness.services.session,
          identity: harness.services.session.identity!,
          client: harness.services.session.client!,
          onOpenDocument: (_) async {},
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(
      find.byKey(const ValueKey('document-change-approval-301')),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);
    await tester.scrollUntilVisible(
      find.byKey(const ValueKey('document-change-approval-302')),
      400,
      scrollable: find.byType(Scrollable),
    );
    await tester.pumpAndSettle();
    expect(find.text('Add tag: Renewals'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.scrollUntilVisible(
      find.byKey(const ValueKey('document-change-approval-305')),
      400,
      scrollable: find.byType(Scrollable),
    );
    await tester.pumpAndSettle();
    expect(find.text('Unfiled'), findsOneWidget);
    expect(find.text('12 Banking'), findsOneWidget);
    final categoryCard = find.byKey(
      const ValueKey('document-change-approval-305'),
    );
    final currentCategory = find.descendant(
      of: categoryCard,
      matching: find.text('Unfiled'),
    );
    final transitionArrow = find.descendant(
      of: categoryCard,
      matching: find.text('→'),
    );
    final proposedCategory = find.descendant(
      of: categoryCard,
      matching: find.text('12 Banking'),
    );
    expect(
      tester.getTopLeft(currentCategory).dy,
      tester.getTopLeft(transitionArrow).dy,
    );
    expect(
      tester.getTopLeft(proposedCategory).dy,
      tester.getTopLeft(transitionArrow).dy,
    );
    await tester.scrollUntilVisible(
      find.byKey(const ValueKey('document-change-details-305')),
      300,
      scrollable: find.byType(Scrollable),
    );
    await tester.tap(find.byKey(const ValueKey('document-change-details-305')));
    await tester.pumpAndSettle();
    expect(find.text('Why this was suggested'), findsOneWidget);
    expect(find.text('Archive match'), findsOneWidget);
    final explanationLabel = find.descendant(
      of: categoryCard,
      matching: find.text('Why this was suggested'),
    );
    final explanationValue = find.descendant(
      of: categoryCard,
      matching: find.text('Archive match'),
    );
    expect(
      tester.getTopLeft(explanationLabel).dy,
      tester.getTopLeft(explanationValue).dy,
    );
    expect(find.text('Similar documents'), findsOneWidget);
    expect(find.text('Reason'), findsNothing);
    expect(find.text('Threshold'), findsNothing);
    expect(find.text('Evidence'), findsNothing);
    expect(tester.takeException(), isNull);
    await tester.scrollUntilVisible(
      find.byKey(const ValueKey('date-approval-401')),
      400,
      scrollable: find.byType(Scrollable),
    );
    await tester.pumpAndSettle();
    expect(find.text('Renewal date'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await _unmountShell(tester);
  });

  testWidgets('cards remain until confirmed and use exact review decisions', (
    tester,
  ) async {
    await _pumpShell(tester, harness);
    await tester.tap(find.byKey(const ValueKey('approvals-inbox-card')));
    await tester.pumpAndSettle();

    final pendingMutation = Completer<http.Response>();
    backend.nextDocumentChangeMutation = pendingMutation;
    await tester.tap(find.byKey(const ValueKey('accept-document-change-301')));
    await tester.pump();
    expect(
      find.byKey(const ValueKey('document-change-approval-301')),
      findsOneWidget,
    );
    expect(
      jsonDecode(
        backend.singleRequest('POST', '/api/approvals/tasks/301/resolve').body,
      ),
      {'choice': 'apply'},
    );

    pendingMutation.complete(http.Response('', 204));
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey('document-change-approval-301')),
      findsNothing,
    );

    await tester.scrollUntilVisible(
      find.byKey(const ValueKey('dismiss-document-change-302')),
      400,
      scrollable: find.byType(Scrollable),
    );
    await tester.tap(find.byKey(const ValueKey('dismiss-document-change-302')));
    await tester.pumpAndSettle();
    expect(
      jsonDecode(
        backend.singleRequest('POST', '/api/approvals/tasks/302/resolve').body,
      ),
      {'choice': 'reject'},
    );
    expect(
      find.byKey(const ValueKey('document-change-approval-302')),
      findsNothing,
    );

    await tester.scrollUntilVisible(
      find.byKey(const ValueKey('accept-document-change-305')),
      400,
      scrollable: find.byType(Scrollable),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('accept-document-change-305')));
    await tester.pumpAndSettle();
    expect(
      jsonDecode(
        backend.singleRequest('POST', '/api/approvals/tasks/305/resolve').body,
      ),
      {'choice': 'apply'},
    );
    expect(
      find.byKey(const ValueKey('document-change-approval-305')),
      findsNothing,
    );

    await tester.scrollUntilVisible(
      find.byKey(const ValueKey('approval-303-rescan_all')),
      400,
      scrollable: find.byType(Scrollable),
    );
    await tester.ensureVisible(
      find.byKey(const ValueKey('approval-303-rescan_all')),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('approval-303-rescan_all')));
    await tester.pumpAndSettle();
    expect(
      jsonDecode(
        backend.singleRequest('POST', '/api/approvals/tasks/303/resolve').body,
      ),
      {'choice': 'rescan_all'},
    );
    expect(find.byKey(const ValueKey('approval-303')), findsNothing);

    await tester.scrollUntilVisible(
      find.byKey(const ValueKey('accept-document-change-306')),
      400,
      scrollable: find.byType(Scrollable),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('accept-document-change-306')));
    await tester.pumpAndSettle();
    expect(
      jsonDecode(
        backend.singleRequest('POST', '/api/approvals/tasks/306/resolve').body,
      ),
      {'choice': 'apply'},
    );
    expect(
      find.byKey(const ValueKey('document-change-approval-306')),
      findsNothing,
    );

    await tester.scrollUntilVisible(
      find.byKey(const ValueKey('approval-304-approve')),
      400,
      scrollable: find.byType(Scrollable),
    );
    await tester.ensureVisible(
      find.byKey(const ValueKey('approval-304-approve')),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('approval-304-approve')));
    await tester.pumpAndSettle();
    expect(
      jsonDecode(
        backend.singleRequest('POST', '/api/approvals/tasks/304/resolve').body,
      ),
      {'choice': 'approve'},
    );
    expect(find.byKey(const ValueKey('approval-304')), findsNothing);

    await tester.scrollUntilVisible(
      find.byKey(const ValueKey('dismiss-date-401')),
      400,
      scrollable: find.byType(Scrollable),
    );
    await tester.pumpAndSettle();
    backend.nextDateMutation = Completer<http.Response>();
    await tester.tap(find.byKey(const ValueKey('dismiss-date-401')));
    await tester.pump();
    expect(find.byKey(const ValueKey('date-approval-401')), findsOneWidget);
    expect(
      jsonDecode(
        backend.singleRequest('POST', '/api/intelligence/resolve').body,
      ),
      {
        'candidate_ids': [401],
        'decision': 'rejected',
      },
    );

    backend.nextDateMutation!.complete(_dateMutationResponse(401));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('date-approval-401')), findsNothing);
    expect(find.text('All caught up.'), findsOneWidget);

    await tester.pageBack();
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('approvals-inbox-card')), findsNothing);
    expect(
      find.descendant(
        of: find.byType(SuchiPageHeader),
        matching: find.byType(CircleAvatar),
      ),
      findsOneWidget,
    );
    expect(find.byIcon(Icons.compare_arrows), findsNothing);
    await _unmountShell(tester);
  });

  testWidgets('stale legacy days are dismissal-only beside current dates', (
    tester,
  ) async {
    backend.approvals.clear();
    backend.dates.insert(0, {
      ...backend.dates.single,
      'id': 402,
      'value': {'date': '2027-02-19'},
      'sort_value': '2027-02-19',
      'source_current': false,
      'reason': 'source_changed',
      'raw_text': 'February 19, 2027',
      'evidence_text': 'Renew on February 19, 2027.',
    });
    final controller = await openReviews(tester);
    expect(find.text('February 19, 2027'), findsOneWidget);
    expect(find.textContaining('only dismiss this date'), findsOneWidget);
    final stale = find.byKey(const ValueKey('accept-date-402'));
    final current = find.byKey(const ValueKey('accept-date-401'));
    expect(tester.widget<FilledButton>(stale).onPressed, isNull);
    expect(tester.widget<FilledButton>(current).onPressed, isNotNull);
    expect(await controller.resolveDate(402, ReviewDecision.accept), isFalse);

    await tester.tap(find.byKey(const ValueKey('dismiss-date-402')));
    await tester.pumpAndSettle();
    expect(
      jsonDecode(
        backend.singleRequest('POST', '/api/intelligence/resolve').body,
      ),
      {
        'candidate_ids': [402],
        'decision': 'rejected',
      },
    );
    expect(stale, findsNothing);
    expect(current, findsOneWidget);
    expect(find.text('Date suggestion dismissed.'), findsOneWidget);
    await _unmountShell(tester);
  });

  for (final code in ['invalid_evidence', 'stale_source']) {
    testWidgets('$code refreshes a date as dismissal-only', (tester) async {
      backend.approvals.clear();
      await openReviews(tester);
      final accept = find.byKey(const ValueKey('accept-date-401'));
      backend.dates.single.addAll({
        'source_current': false,
        'reason': 'source_changed',
      });
      backend.nextDateMutation = Completer<http.Response>()
        ..complete(
          jsonResponse({
            'total': 1,
            'applied': 0,
            'results': [
              {'id': 401, 'ok': false, 'code': code},
            ],
          }),
        );
      await tester.tap(accept);
      await tester.pumpAndSettle();
      expect(
        jsonDecode(
          backend.singleRequest('POST', '/api/intelligence/resolve').body,
        ),
        {
          'candidate_ids': [401],
          'decision': 'accepted',
        },
      );
      expect(find.text('Date added to Calendar.'), findsNothing);
      expect(tester.widget<FilledButton>(accept).onPressed, isNull);
      final dismiss = find.byKey(const ValueKey('dismiss-date-401'));
      expect(tester.widget<OutlinedButton>(dismiss).onPressed, isNotNull);
      await _unmountShell(tester);
    });
  }

  testWidgets(
    'deleted custom fields allow rejection without blocking other workflows',
    (tester) async {
      backend.approvals.retainWhere(
        (task) => const {301, 302, 304}.contains(task['id']),
      );
      final vars = backend.approvals.first['vars'] as Map<String, dynamic>;
      vars.addAll({
        'field': 'custom_field',
        'current_value': '',
        'proposed_value': 'Unavailable',
        'review_conflict': true,
      });
      backend.approvals.last.addAll({
        'prompt': '',
        'choices': ['apply', 'reject'],
      });
      final controller = await openReviews(tester);
      expect(find.text('CUSTOM FIELD'), findsOneWidget);
      expect(find.text('Unavailable'), findsOneWidget);
      expect(find.textContaining('can no longer be applied'), findsOneWidget);
      final blocked = find.byKey(const ValueKey('accept-document-change-301'));
      final active = find.byKey(const ValueKey('accept-document-change-302'));
      expect(tester.widget<FilledButton>(blocked).onPressed, isNull);
      expect(tester.widget<FilledButton>(active).onPressed, isNotNull);
      expect(await controller.resolveApproval(301, 'apply'), isFalse);
      final dismiss = find.byKey(const ValueKey('dismiss-document-change-301'));
      await tester.tap(dismiss);
      await tester.pumpAndSettle();
      final rejection = backend.singleRequest(
        'POST',
        '/api/approvals/tasks/301/resolve',
      );
      expect(jsonDecode(rejection.body), {'choice': 'reject'});
      expect(blocked, findsNothing);
      expect(find.text('invoice-approval · manager review'), findsOneWidget);
      final apply = find.byKey(const ValueKey('approval-304-apply'));
      await tester.ensureVisible(apply);
      await tester.pumpAndSettle();
      await tester.tap(apply);
      await tester.pumpAndSettle();
      final approval = backend.singleRequest(
        'POST',
        '/api/approvals/tasks/304/resolve',
      );
      expect(jsonDecode(approval.body), {'choice': 'apply'});
      expect(active, findsOneWidget);
      await _unmountShell(tester);
    },
  );

  test('malformed rows still fail their section until corrected', () async {
    final vars = backend.approvals.first['vars'] as Map<String, dynamic>;
    vars['field'] = 'custom_field';
    backend.dates.add({
      ...backend.dates.single,
      'id': 402,
      'reason': 'source_changed',
    });
    final controller = ApprovalsController(session: harness.services.session);
    addTearDown(controller.dispose);
    await controller.reload();
    expect(controller.approvalError?.kind, ApiFailureKind.malformedResponse);
    expect(controller.dateError?.kind, ApiFailureKind.malformedResponse);
    expect(controller.hasPending, isFalse);

    vars['field_name'] = 'Reference';
    backend.dates.last['source_current'] = false;
    await controller.reload();
    expect(controller.approvalError, isNull);
    expect(controller.dateError, isNull);
    expect(controller.approvals.first.documentChange!.canApply, isTrue);
    expect(controller.dates.map((entry) => entry.sourceCurrent), [true, false]);
  });

  testWidgets('one failed section stays retryable and stale reviews reload', (
    tester,
  ) async {
    backend.failDates = true;
    await _pumpShell(tester, harness);
    await tester.tap(find.byKey(const ValueKey('approvals-inbox-card')));
    await tester.pumpAndSettle();

    expect(
      find.byKey(const ValueKey('document-change-approval-301')),
      findsOneWidget,
    );
    await tester.scrollUntilVisible(
      find.textContaining('Dates could not be loaded.'),
      400,
      scrollable: find.byType(Scrollable),
    );
    expect(find.textContaining('Dates could not be loaded.'), findsOneWidget);

    backend.failDates = false;
    await tester.tap(find.text('Retry'));
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(
      find.byKey(const ValueKey('date-approval-401')),
      400,
      scrollable: find.byType(Scrollable),
    );
    expect(find.byKey(const ValueKey('date-approval-401')), findsOneWidget);

    final readsBefore = backend.taskReads;
    backend.staleDocumentChangeOnce = true;
    await tester.scrollUntilVisible(
      find.byKey(const ValueKey('dismiss-document-change-301')),
      -400,
      scrollable: find.byType(Scrollable),
    );
    await tester.tap(find.byKey(const ValueKey('dismiss-document-change-301')));
    await tester.pumpAndSettle();

    expect(backend.taskReads, greaterThan(readsBefore));
    expect(
      find.byKey(const ValueKey('document-change-approval-301')),
      findsOneWidget,
    );
    await _unmountShell(tester);
  });

  test(
    'old-account reads, 401s, and mutations cannot affect a new account',
    () async {
      final controller = ApprovalsController(session: harness.services.session);
      addTearDown(controller.dispose);
      await controller.reload();
      String currentTitle() => controller.approvals
          .singleWhere((review) => review.id == 301)
          .documentTitle!;
      expect(currentTitle(), 'Account 7 electricity bill');

      final oldMutationResponse = Completer<http.Response>();
      backend.nextDocumentChangeMutation = oldMutationResponse;
      final oldMutation = controller.resolveApproval(301, 'apply');
      await Future<void>.delayed(Duration.zero);

      expect(await harness.services.session.signOut(), isTrue);
      backend.userId = 8;
      await harness.services.session.pairWithToken(
        serverAddress: 'https://suchi.example.com',
        token: 'b' * 64,
      );
      await controller.reload();
      expect(currentTitle(), 'Account 8 electricity bill');

      oldMutationResponse.complete(_unauthorizedResponse());
      await oldMutation;
      expect(harness.services.session.state, SessionState.signedIn);
      expect(harness.services.session.user!.userId, 8);
      expect(currentTitle(), 'Account 8 electricity bill');

      final oldReadResponse = Completer<http.Response>();
      backend.nextTasksRead = oldReadResponse;
      final oldRead = controller.reload();
      await Future<void>.delayed(Duration.zero);

      expect(await harness.services.session.signOut(), isTrue);
      backend.userId = 9;
      await harness.services.session.pairWithToken(
        serverAddress: 'https://suchi.example.com',
        token: 'c' * 64,
      );
      await controller.reload();
      expect(currentTitle(), 'Account 9 electricity bill');

      oldReadResponse.complete(_unauthorizedResponse());
      await oldRead;
      expect(harness.services.session.state, SessionState.signedIn);
      expect(harness.services.session.user!.userId, 9);
      expect(currentTitle(), 'Account 9 electricity bill');
    },
  );
}

Future<void> _unmountShell(WidgetTester tester) async {
  await tester.pumpWidget(const SizedBox.shrink());
  await tester.pumpAndSettle();
}

Future<void> _pumpShell(
  WidgetTester tester,
  MobileAppHarness harness, {
  Size size = const Size(390, 844),
  double textScale = 1,
}) async {
  await tester.binding.setSurfaceSize(size);
  addTearDown(() => tester.binding.setSurfaceSize(null));
  await tester.pumpWidget(
    MaterialApp(
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      theme: SuchiTheme.light,
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context)
            .copyWith(textScaler: TextScaler.linear(textScale)),
        child: child!,
      ),
      home: ListenableBuilder(
        listenable: harness.services.session,
        builder: (context, _) =>
            harness.services.session.state == SessionState.signedIn
            ? SuchiShell(services: harness.services)
            : const Scaffold(body: Text('Signed out')),
      ),
    ),
  );
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 500));
  await tester.pump();
}

final class _ReviewBackend {
  _ReviewBackend() {
    final agreement = approvals.singleWhere((task) => task['id'] == 306);
    (agreement['vars'] as Map<String, dynamic>).addAll({
      'field': 'correspondent',
      'current_value': 'Acme Power',
      'proposed_value': 'Acme Utilities',
    });
  }

  final requests = <http.Request>[];
  int userId = 7;
  int taskReads = 0;
  int moreOpen = 0;
  final tasks = _fixture('tasks-approvals.json');
  late final approvals = (tasks['approval_tasks'] as List)
      .cast<Map<String, dynamic>>();
  final dates = (_fixture('intelligence-pending-dates.json')['results'] as List)
      .cast<Map<String, dynamic>>();
  bool failDates = false;
  bool staleDocumentChangeOnce = false;
  Completer<http.Response>? nextDocumentChangeMutation;
  Completer<http.Response>? nextDateMutation;
  Completer<http.Response>? nextTasksRead;

  Future<http.Response> handle(http.Request request) async {
    requests.add(request);
    if (request.url.path == '/api/whoami') return _whoamiResponse(userId);
    if (request.method == 'GET' && request.url.path == '/api/tasks/') {
      taskReads++;
      final pending = nextTasksRead;
      if (pending != null) {
        nextTasksRead = null;
        return pending.future;
      }
      for (final task in approvals) {
        if (task['id'] == 301) {
          task['doc_title'] = 'Account $userId electricity bill';
        }
      }
      tasks['counts']['approvals_open'] =
          approvals.where((task) => task['status'] == 'open').length + moreOpen;
      return jsonResponse(tasks);
    }
    if (request.method == 'GET' && request.url.path == '/api/intelligence/') {
      if (failDates) {
        return http.Response(
          jsonEncode({'error': 'Dates are temporarily unavailable.'}),
          503,
          headers: {'content-type': 'application/json'},
        );
      }
      return jsonResponse({'count': dates.length, 'results': dates});
    }
    if (request.method == 'POST' &&
        request.url.path.startsWith('/api/approvals/tasks/') &&
        request.url.path.endsWith('/resolve')) {
      final id = int.parse(request.url.pathSegments[3]);
      if (id == 301 && staleDocumentChangeOnce) {
        staleDocumentChangeOnce = false;
        return http.Response(
          jsonEncode({
            'code': 'stale_proposal',
            'error': 'The document suggestion changed.',
          }),
          409,
          headers: {'content-type': 'application/json'},
        );
      }
      final pending = nextDocumentChangeMutation;
      nextDocumentChangeMutation = null;
      final response = pending == null
          ? http.Response('', 204)
          : await pending.future;
      if (response.statusCode == 204) {
        approvals.removeWhere((task) => task['id'] == id);
      }
      return response;
    }
    if (request.method == 'POST' &&
        request.url.path == '/api/intelligence/resolve') {
      final ids = jsonDecode(request.body)['candidate_ids'] as List;
      final id = ids.single as int;
      final pending = nextDateMutation;
      final response = pending == null
          ? _dateMutationResponse(id)
          : await pending.future;
      nextDateMutation = null;
      if (response.statusCode == 200 &&
          jsonDecode(response.body)['applied'] == 1) {
        dates.removeWhere((date) => date['id'] == id);
      }
      return response;
    }
    return archiveResponse(request);
  }

  http.Request singleRequest(String method, String path) =>
      requests.singleWhere(
        (request) => request.method == method && request.url.path == path,
      );
}

Map<String, dynamic> _fixture(String name) =>
    jsonDecode(File('test/fixtures/api/v1/$name').readAsStringSync())
        as Map<String, dynamic>;

http.Response _whoamiResponse(int userId) => jsonResponse({
  'kind': 'token',
  'user_id': userId,
  'email': 'reviewer$userId@example.com',
  'display_name': 'Reviewer $userId',
  'instance_host': 'suchi.example.com',
  'role': 'admin',
  'authn_by': 'local-auth',
  'email_change_mode': 'password',
  'avatar_url': '/api/users/$userId/avatar',
  'system_id': 1,
  'system_name': 'Archive',
  'system_code': '',
  'filing_tree_name': 'Household',
  'capabilities': ['archive_intelligence'],
  'scopes': ['documents:read', 'documents:write'],
});

http.Response _dateMutationResponse(int id) => jsonResponse({
  'total': 1,
  'applied': 1,
  'results': [
    {'id': id, 'ok': true},
  ],
});

http.Response _unauthorizedResponse() => http.Response(
  jsonEncode({'error': 'Token expired.'}),
  401,
  headers: {'content-type': 'application/json'},
);
