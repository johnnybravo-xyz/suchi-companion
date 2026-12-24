import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:suchi_companion/api/api_models.dart';
import 'package:suchi_companion/api/suchi_client.dart';
import 'package:suchi_companion/auth/credential_vault.dart';
import 'package:suchi_companion/auth/session_controller.dart';
import 'package:suchi_companion/detail/document_detail_screen.dart';
import 'package:suchi_companion/detail/email_preview.dart';
import 'package:suchi_companion/detail/document_files.dart';
import 'package:suchi_companion/documents/jd_category_store.dart';
import 'package:suchi_companion/documents/thumbnail_cache.dart';
import 'package:suchi_companion/l10n/l10n.dart';
import 'package:suchi_companion/scan/storage_protection.dart';
import 'package:suchi_companion/widgets/adaptive_layout.dart';
import 'package:suchi_companion/theme/suchi_theme.dart';
import 'package:webview_flutter_platform_interface/webview_flutter_platform_interface.dart';

import '../support/fake_webview.dart';

const _token =
    'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa';
final _origin = Uri.parse('https://suchi.example.com');
final _png = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=',
);
String _fixture(String name) =>
    File('test/fixtures/api/v1/$name').readAsStringSync();

void main() {
  group('Rescan', () {
    Future<void> prompt(WidgetTester tester) async {
      await tester.pumpAndSettle();
      await tester.scrollUntilVisible(find.text('Rescan document'), 180);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Rescan document'));
      await tester.pumpAndSettle();
    }

    testWidgets(
      'only sends the one-time OCR override after confirmation, in selection order',
      (tester) async {
        final requests = <http.Request>[];
        await _openDetail(
          tester,
          requests: requests,
          respond: (request) async {
            if (request.url.path == '/api/documents/rescan-languages') {
              return _json('{"available":["deu","eng"]}');
            }
            if (request.url.path == '/api/documents/bulk_edit') {
              return _json(
                '{"method":"rescan_enqueue","total":1,"applied":1,"results":[{"id":91,"ok":true}]}',
              );
            }
            return null;
          },
        );
        await prompt(tester);
        final writes = requests.where((request) => request.method == 'POST');
        expect(writes, isEmpty);
        await tester.tap(find.text('English (eng)'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('German (deu)'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Queue rescan'));
        await tester.pumpAndSettle();
        expect(jsonDecode(writes.single.body), {
          'documents': [91],
          'method': 'rescan_enqueue',
          'parameters': {
            'ocr_languages': ['eng', 'deu'],
          },
        });
        expect(find.text('Rescan queued.'), findsOneWidget);
      },
    );

    for (final available in [
      <String>[],
      ['eng'],
      ['eng', 'eng'],
    ]) {
      testWidgets('rescan queues once without a picker for $available', (
        tester,
      ) async {
        final requests = <http.Request>[];
        await _openDetail(
          tester,
          requests: requests,
          respond: (request) async {
            if (request.url.path == '/api/documents/rescan-languages') {
              return _json(jsonEncode({'available': available}));
            }
            if (request.url.path == '/api/documents/bulk_edit') {
              return _json(
                '{"method":"rescan_enqueue","total":1,"applied":1,"results":[{"id":91,"ok":true}]}',
              );
            }
            return null;
          },
        );
        await prompt(tester);
        expect(find.byType(AlertDialog), findsNothing);
        final write = requests.singleWhere((r) => r.method == 'POST');
        expect(jsonDecode(write.body)['parameters'], isEmpty);
        expect(find.text('Rescan queued.'), findsOneWidget);
      });
    }

    testWidgets(
      'older archives use defaults and per-file refusals are not successes',
      (tester) async {
        final requests = <http.Request>[];
        await _openDetail(
          tester,
          requests: requests,
          respond: (request) async {
            if (request.url.path == '/api/documents/bulk_edit') {
              return _json(
                '{"method":"rescan_enqueue","total":1,"applied":0,"results":[{"id":91,"ok":false,"code":"forbidden"}]}',
              );
            }
            return null;
          },
        );
        await prompt(tester);
        expect(find.byType(AlertDialog), findsNothing);
        expect(
          jsonDecode(
            requests.singleWhere((r) => r.method == 'POST').body,
          )['parameters'],
          isEmpty,
        );
        expect(find.text('Rescan queued.'), findsNothing);
        expect(find.byType(SnackBar), findsOneWidget);
      },
    );
  });

  group('Calendar dates', () {
    const channel = MethodChannel('test.suchi/calendar');
    const reviewed = {
      'id': 81,
      'document_id': 91,
      'document_title': 'March electricity bill',
      'type': 'date',
      'role': 'due',
      'status': 'accepted',
      'reviewed_at': 1780200000,
      'value': {'date': '2028-02-29', 'precision': 'day'},
      'sort_value': '2028-02-29',
      'evidence_text': 'Private quotation',
    };
    final user = jsonDecode(_fixture('whoami.json')) as Map<String, dynamic>
      ..['capabilities'] = ['archive_intelligence'];
    http.Response dates(List<Object> rows) =>
        _json(jsonEncode({'count': rows.length, 'results': rows}));
    Future<void> open(WidgetTester tester) async {
      await tester.pumpAndSettle();
      await tester.scrollUntilVisible(find.text('Calendar dates'), 180);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Calendar dates'));
      await tester.pumpAndSettle();
    }

    testWidgets('without permission there is no action or dates request', (
      tester,
    ) async {
      final requests = <http.Request>[];
      await _openDetail(tester, requests: requests);
      await tester.pumpAndSettle();
      await tester.scrollUntilVisible(find.text('File under…'), 180);
      expect(find.text('Calendar dates'), findsNothing);
      expect(
        requests.where((r) => r.url.path == '/api/intelligence/'),
        isEmpty,
      );
    });

    testWidgets(
      'reviewed days load on demand and share one chosen reminder at 200%',
      (tester) async {
        await tester.binding.setSurfaceSize(const Size(320, 700));
        addTearDown(() => tester.binding.setSurfaceSize(null));
        final messenger =
            TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
        addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
        var reads = 0;
        await _openDetail(
          tester,
          user: user,
          fileChannel: channel,
          textScale: 2,
          respond: (request) async {
            if (request.url.path != '/api/intelligence/') return null;
            reads++;
            return dates([
              {...reviewed, 'id': 80, 'role': 'issued', 'reviewed_at': null},
              reviewed,
              {...reviewed, 'id': 82, 'role': 'expiry'},
            ]);
          },
        );
        await tester.pumpAndSettle();
        expect(reads, 0);
        await open(tester);
        expect(find.text('1 day before'), findsOneWidget);
        await tester.ensureVisible(find.textContaining('Due ·'));
        await tester.tap(find.textContaining('Due ·'));
        await tester.pumpAndSettle();
        expect(find.textContaining('Issued ·'), findsNothing);
        await tester.tap(find.textContaining('Expiry ·').last);
        await tester.pumpAndSettle();
        await tester.ensureVisible(find.text('7 days before'));
        await tester.tap(find.text('7 days before'));
        await tester.pumpAndSettle();
        await tester.ensureVisible(find.text('30 days before').last);
        await tester.tap(find.text('30 days before').last);
        await tester.pumpAndSettle();
        await tester.ensureVisible(find.text('Share .ics'));
        final calls = <MethodCall>[];
        messenger.setMockMethodCallHandler(channel, (call) async {
          calls.add(call);
          return null;
        });
        await tester.pumpAndSettle();
        await tester.tap(find.text('Share .ics'));
        // Flush the real filesystem between the test binding's virtual frames.
        for (var i = 0; i < 50 && calls.isEmpty; i++) {
          await tester.pump(const Duration(milliseconds: 16));
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 5)),
          );
        }
        final call = calls.single;
        await tester.runAsync(() async {
          expect(call.method, 'share');
          final args = call.arguments as Map;
          expect(args['mime_type'], 'text/calendar');
          final file = File(args['path'] as String);
          expect(file.uri.pathSegments.last, 'suchi-date-82-2028-02-29.ics');
          final contents = (await file.readAsString()).replaceAll('\r\n ', '');
          expect(
            contents,
            contains('URL:https://suchi.example.com/#/doc/91\r\n'),
          );
          expect(contents, contains('SUMMARY:Expiry: March electricity bill'));
          expect(contents, contains('TRIGGER:-P30D'));
          expect(contents, isNot(contains('Private quotation')));
          expect(contents, isNot(contains(_token)));
        });
        await tester.pumpAndSettle();
        expect(find.text('Add to calendar'), findsNothing);
      },
    );

    testWidgets(
      'sensitive dates require Reveal and are concealed on background',
      (tester) async {
        final detail =
            jsonDecode(_fixture('document-detail.json')) as Map<String, dynamic>
              ..['sensitivity'] = 'restricted';
        await _openDetail(
          tester,
          detail: detail,
          user: user,
          respond: (request) async {
            if (request.url.path != '/api/intelligence/') return null;
            return dates([
              {...reviewed, 'document_sensitivity': 'restricted'},
            ]);
          },
        );
        await tester.pumpAndSettle();
        expect(find.text('Calendar dates'), findsNothing);
        await tester.tap(find.text('Reveal preview'));
        await open(tester);
        expect(find.textContaining('Due ·'), findsOneWidget);
        await tester.tap(find.text('1 day before'));
        await tester.pumpAndSettle();
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.inactive,
        );
        await tester.pumpAndSettle();
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.resumed,
        );
        await tester.pumpAndSettle();
        expect(find.text('Add to calendar'), findsNothing);
        expect(find.text('Calendar dates'), findsNothing);
        expect(find.textContaining('Due ·'), findsNothing);
      },
    );

    testWidgets(
      'revoked access blocks handoff and retry never offers automatic dates',
      (tester) async {
        var reads = 0;
        await _openDetail(
          tester,
          user: user,
          respond: (request) async {
            if (request.url.path != '/api/intelligence/') return null;
            return switch (++reads) {
              1 => dates([reviewed]),
              2 => http.Response(
                '{}',
                403,
                headers: {'content-type': 'application/json'},
              ),
              _ => dates([
                {...reviewed, 'reviewed_at': null},
              ]),
            };
          },
        );
        await open(tester);
        await tester.tap(find.text('Share .ics'));
        await tester.pumpAndSettle();
        expect(
          find.text('Your token does not permit this action.'),
          findsOneWidget,
        );
        expect(find.text('Share .ics'), findsNothing);
        await tester.tap(find.text('Retry'));
        await tester.pumpAndSettle();
        expect(find.textContaining('No reviewed dates'), findsOneWidget);
        expect(find.text('Share .ics'), findsNothing);
      },
    );

    testWidgets('late revalidation cannot share after sign-out', (
      tester,
    ) async {
      final calls = <MethodCall>[];
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(channel, (call) async {
        calls.add(call);
        return null;
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      final pending = Completer<http.Response>();
      var reads = 0;
      final session = await _openDetail(
        tester,
        user: user,
        fileChannel: channel,
        respond: (request) async {
          if (request.url.path == '/api/logout') return http.Response('', 204);
          if (request.url.path != '/api/intelligence/') return null;
          if (++reads == 1) return dates([reviewed]);
          return pending.future;
        },
      );
      await open(tester);
      await tester.tap(find.text('Share .ics'));
      await tester.pump();
      expect(reads, 2);
      await session.signOut();
      pending.complete(dates([reviewed]));
      await tester.pumpAndSettle();
      expect(calls, isEmpty);
      expect(find.text('Add to calendar'), findsNothing);
    });
  });

  testWidgets(
    'sensitive detail fetches bytes only after Reveal and supports Hide',
    (tester) async {
      final requests = <http.Request>[];
      final firstThumbnail = Completer<http.Response>();
      var thumbnailRequests = 0;
      final detail =
          jsonDecode(_fixture('document-detail.json')) as Map<String, dynamic>;
      detail['sensitivity'] = 'restricted';
      final transport = MockClient((request) async {
        requests.add(request);
        switch (request.url.path) {
          case '/api/handshake':
            return _json(_fixture('handshake.json'));
          case '/api/whoami':
            return _json(_fixture('whoami.json'));
          case '/api/jd/categories/':
            return _json(_fixture('jd-categories.json'));
          case '/api/documents/91':
            if (request.method == 'PATCH') {
              detail.addAll(jsonDecode(request.body) as Map<String, dynamic>);
              return _json('{"id":91}');
            }
            return _json(jsonEncode(detail));
          case '/api/documents/91/thumb':
            thumbnailRequests++;
            if (thumbnailRequests == 1) return firstThumbnail.future;
            return http.Response.bytes(
              _png,
              200,
              headers: {'content-type': 'image/png'},
            );
          default:
            return http.Response('', 404);
        }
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
      final categories = JdCategoryStore(
        client: session.client!,
        onUnauthorized: session.expire,
      );
      final filesDirectory = Directory.systemTemp.createTempSync(
        'suchi-detail-test-',
      );
      addTearDown(() => filesDirectory.deleteSync(recursive: true));
      await tester.pumpWidget(
        MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          theme: SuchiTheme.light,
          home: DocumentDetailScreen(
            files: DocumentFiles(
              root: filesDirectory,
              storageCapacity: _UnlimitedStorage(),
            ),
            documentId: 91,
            client: session.client!,
            session: session,
            cache: ThumbnailMemoryCache(),
            categories: categories,
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Restricted preview hidden'), findsOneWidget);
      expect(
        requests
            .where((request) => request.url.path == '/api/documents/91')
            .every(
              (request) =>
                  request.url.queryParameters['include_content'] == '0',
            ),
        isTrue,
      );
      await tester.ensureVisible(find.text('Read text'));
      await tester.tap(find.text('Read text'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      expect(find.text('Read sensitive text?'), findsOneWidget);
      expect(
        requests.where(
          (request) => request.url.queryParameters['include_content'] == '1',
        ),
        isEmpty,
      );
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      await tester.pageBack();
      await tester.pumpAndSettle();
      await tester.fling(find.byType(ListView), const Offset(0, 1200), 2000);
      await tester.pumpAndSettle();
      expect(
        requests.where((request) => request.url.path.endsWith('/thumb')),
        isEmpty,
      );

      await tester.tap(find.byKey(const ValueKey('document-preview')));
      await tester.pump();

      final observedThumbnails = requests
          .where((request) => request.url.path.endsWith('/thumb'))
          .toList();
      expect(observedThumbnails, hasLength(1));
      expect(observedThumbnails.single.url.queryParameters, {
        'width': '512',
        'reveal': '1',
      });
      expect(find.text('Hide'), findsOneWidget);

      await tester.tap(find.text('Hide'));
      await tester.pump();
      expect(find.byType(Image, skipOffstage: false), findsNothing);
      expect(find.text('Restricted preview hidden'), findsOneWidget);
      firstThumbnail.complete(
        http.Response.bytes(_png, 200, headers: {'content-type': 'image/png'}),
      );
      await tester.pumpAndSettle();

      expect(find.text('Restricted preview hidden'), findsOneWidget);
      expect(find.byType(Image, skipOffstage: false), findsNothing);

      await tester.tap(find.text('Reveal preview'));
      await tester.pumpAndSettle();

      expect(
        requests.where((request) => request.url.path.endsWith('/thumb')),
        hasLength(2),
      );
      expect(find.text('Hide'), findsOneWidget);

      expect(find.byType(Image), findsOneWidget);
      await tester.tap(find.text('Hide'));
      await tester.pump();
      expect(find.byType(Image, skipOffstage: false), findsNothing);
      await tester.tap(find.text('Reveal preview'));
      await tester.pumpAndSettle();
      expect(find.byType(Image), findsOneWidget);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      await tester.pump();
      expect(find.text('Restricted preview hidden'), findsOneWidget);
      expect(find.text('Hide'), findsNothing);
      expect(find.byType(Image, skipOffstage: false), findsNothing);

      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pump();
      expect(find.text('Restricted preview hidden'), findsOneWidget);
      expect(
        requests.where((request) => request.url.path.endsWith('/thumb')),
        hasLength(3),
      );

      await tester.tap(find.text('Reveal preview'));
      await tester.pumpAndSettle();
      expect(
        requests.where((request) => request.url.path.endsWith('/thumb')),
        hasLength(4),
      );

      await tester.tap(find.byTooltip('Share document'));
      await tester.pumpAndSettle();
      expect(find.text('Share this document?'), findsOneWidget);
      expect(
        requests.where((request) => request.url.path.endsWith('/download')),
        isEmpty,
      );
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(
        requests.where((request) => request.url.path.endsWith('/download')),
        isEmpty,
      );
      await tester.tap(find.byTooltip('Edit document'));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.widgetWithText(TextFormField, 'Title'),
        'Updated electricity bill',
      );
      await tester.pump();
      await tester.ensureVisible(find.text('Save changes'));
      await tester.tap(find.text('Save changes'));
      await tester.pumpAndSettle();
      await tester.scrollUntilVisible(
        find.text('Updated electricity bill'),
        -250,
      );
      await tester.pumpAndSettle();
      expect(find.text('Updated electricity bill'), findsOneWidget);
      final patches = requests.where((request) => request.method == 'PATCH');
      expect(patches, hasLength(1));
      expect(jsonDecode(patches.single.body), {
        'title': 'Updated electricity bill',
      });
      await tester.fling(find.byType(ListView), const Offset(0, 1200), 2000);
      await tester.pumpAndSettle();
      expect(find.text('Restricted preview hidden'), findsOneWidget);
      categories.dispose();
    },
  );

  testWidgets(
    'preview-first detail keeps metadata and provenance always visible',
    (tester) async {
      final semantics = tester.ensureSemantics();
      final requests = <http.Request>[];
      final detail =
          jsonDecode(_fixture('document-detail.json')) as Map<String, dynamic>;
      detail['sensitivity'] = 'confidential';
      await _openDetail(tester, detail: detail, requests: requests);
      await tester.pumpAndSettle();

      final preview = find.byKey(const ValueKey('document-preview'));
      expect(preview, findsOneWidget);
      expect(
        tester.getTopLeft(preview).dy,
        lessThan(tester.getTopLeft(find.text('March electricity bill')).dy),
      );
      expect(find.widgetWithText(AppBar, 'Document'), findsNothing);
      expect(find.byTooltip('Share document'), findsOneWidget);
      expect(find.text('PDF'), findsOneWidget);
      expect(find.text('16.4 KB'), findsOneWidget);

      await tester.scrollUntilVisible(
        find.text('DETAILS', skipOffstage: false),
        250,
        scrollable: find.byType(Scrollable).first,
      );
      expect(find.text('Read text'), findsOneWidget);
      expect(find.text('File under…'), findsOneWidget);
      expect(
        find.bySemanticsLabel('Filed: 31 · Home / Utilities'),
        findsOneWidget,
      );
      expect(find.bySemanticsLabel('From: BESCOM'), findsOneWidget);
      expect(
        find.bySemanticsLabel('Tags: utilities · electricity'),
        findsOneWidget,
      );
      expect(
        find.bySemanticsLabel('Sensitivity: Confidential'),
        findsOneWidget,
      );
      expect(find.bySemanticsLabel('Languages: de,en'), findsOneWidget);

      await tester.scrollUntilVisible(
        find.text('Source', skipOffstage: false),
        250,
        scrollable: find.byType(Scrollable).first,
      );
      final metadata = find.byKey(const ValueKey('document-metadata'));
      expect(
        find.descendant(of: metadata, matching: find.text('Added')),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: metadata,
          matching: find.text('Personal Outlook / mailbox'),
        ),
        findsOneWidget,
      );
      expect(
        find.descendant(of: metadata, matching: find.text('Blob')),
        findsNothing,
      );
      expect(find.textContaining('reader@example.com'), findsNothing);
      expect(
        requests.where(
          (request) =>
              request.url.path.endsWith('/thumb') ||
              request.url.queryParameters['include_content'] == '1',
        ),
        isEmpty,
      );
      semantics.dispose();
    },
  );

  testWidgets('preview and AppBar hand off the full document', (tester) async {
    const channel = MethodChannel('page.suchi.companion/documents');
    final calls = <MethodCall>[];
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
          calls.add(call);
          return null;
        });
    addTearDown(
      () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, null),
    );
    final requests = <http.Request>[];
    await _openDetail(
      tester,
      requests: requests,
      respond: (request) async {
        if (request.url.path.endsWith('/preview') ||
            request.url.path.endsWith('/download')) {
          return http.Response.bytes(
            const [37, 80, 68, 70],
            200,
            headers: {'content-type': 'application/pdf'},
          );
        }
        return null;
      },
    );
    await tester.pumpAndSettle();

    Future<void> invokeAndWait(VoidCallback callback, int count) async {
      await tester.runAsync(() async {
        callback();
        for (var attempt = 0; attempt < 40 && calls.length < count; attempt++) {
          await Future<void>.delayed(const Duration(milliseconds: 10));
        }
      });
      await tester.pump(const Duration(milliseconds: 300));
    }

    final preview = find.byKey(const ValueKey('document-preview'));
    final open = tester.widget<FilledButton>(
      find.widgetWithText(FilledButton, 'Open'),
    );
    final previewBounds = tester.getRect(preview);
    final openBounds = tester.getRect(
      find.widgetWithText(FilledButton, 'Open'),
    );
    final type = find.descendant(of: preview, matching: find.text('PDF'));
    final size = find.descendant(of: preview, matching: find.text('16.4 KB'));
    expect(type, findsOneWidget);
    expect(size, findsOneWidget);
    expect(tester.getRect(type).bottom, lessThan(openBounds.top));
    expect(tester.getRect(size).bottom, lessThan(openBounds.top));
    expect(openBounds.bottom, lessThan(previewBounds.bottom));
    expect(openBounds.right, closeTo(previewBounds.right - 12, 2));
    expect(openBounds.left, closeTo(previewBounds.left + 12, 2));
    expect(open.onPressed, isNotNull);
    await invokeAndWait(open.onPressed!, 1);
    expect(
      requests.where((request) => request.url.path.endsWith('/preview')),
      hasLength(1),
    );
    expect(calls, hasLength(1));
    expect(calls.single.method, 'open');
    final openedPath = (calls.single.arguments as Map)['path'] as String;
    expect(
      File(openedPath).uri.pathSegments.last,
      'March electricity bill.pdf',
    );
    expect(await tester.runAsync(() => File(openedPath).readAsBytes()), [
      37,
      80,
      68,
      70,
    ]);

    final share = tester.widget<IconButton>(
      find.widgetWithIcon(IconButton, Icons.ios_share_outlined),
    );
    expect(share.onPressed, isNotNull);
    await invokeAndWait(share.onPressed!, 2);
    expect(calls.last.method, 'share');
    expect(
      File((calls.last.arguments as Map)['path'] as String)
          .uri
          .pathSegments
          .last,
      'March electricity bill.pdf',
    );
    expect(
      requests.where((request) => request.url.path.endsWith('/preview')),
      hasLength(1),
    );
    expect(
      requests.where((request) => request.url.path.endsWith('/download')),
      hasLength(1),
    );
  });

  testWidgets('Details sensitivity retries refusal, gates and clears preview', (
    tester,
  ) async {
    final semantics = tester.ensureSemantics();
    final detail =
        jsonDecode(_fixture('document-detail.json')) as Map<String, dynamic>;
    detail['sensitivity'] = 'public';
    final requests = <http.Request>[];
    var rejectOnce = true;
    var changes = 0;
    await _openDetail(
      tester,
      detail: detail,
      requests: requests,
      onChanged: () => changes++,
      respond: (request) async {
        if (request.url.path.endsWith('/thumb')) {
          return http.Response.bytes(
            _png,
            200,
            headers: {'content-type': 'image/png'},
          );
        }
        if (request.method == 'PATCH' && rejectOnce) {
          rejectOnce = false;
          return http.Response(
            '{"error":{"message":"Cannot classify this document."}}',
            422,
            headers: {'content-type': 'application/json'},
          );
        }
        return null;
      },
    );
    await tester.pumpAndSettle();
    expect(find.byType(Image), findsOneWidget);

    Future<void> chooseRestricted(String current) async {
      final row = find.bySemanticsLabel('Sensitivity: $current');
      await tester.scrollUntilVisible(row, 200);
      await tester.pumpAndSettle();
      await tester.tap(row);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Restricted'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
    }

    await chooseRestricted('Public');
    expect(find.text('The sensitivity could not be changed.'), findsOneWidget);
    expect(find.bySemanticsLabel('Sensitivity: Public'), findsOneWidget);
    expect(changes, 0);
    await tester.pumpAndSettle();

    await chooseRestricted('Public');
    final patches = requests
        .where((request) => request.method == 'PATCH')
        .toList();
    expect(patches, hasLength(2));
    for (final patch in patches) {
      expect(jsonDecode(patch.body), {'sensitivity': 'restricted'});
    }
    expect(find.bySemanticsLabel('Sensitivity: Restricted'), findsOneWidget);
    await tester.drag(find.byType(Scrollable).first, const Offset(0, 1200));
    await tester.pumpAndSettle();
    expect(find.text('Restricted preview hidden'), findsOneWidget);
    expect(find.byType(Image, skipOffstage: false), findsNothing);
    expect(changes, 1);

    final restricted = find.bySemanticsLabel('Sensitivity: Restricted');
    await tester.scrollUntilVisible(restricted, 200);
    await tester.pumpAndSettle();
    await tester.tap(restricted);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Not set'));
    await tester.pumpAndSettle();
    expect(
      jsonDecode(
        requests.lastWhere((request) => request.method == 'PATCH').body,
      ),
      {'sensitivity': ''},
    );
    expect(find.bySemanticsLabel('Sensitivity: Not set'), findsOneWidget);
    await tester.drag(find.byType(Scrollable).first, const Offset(0, 1200));
    await tester.pumpAndSettle();
    expect(find.byType(Image), findsOneWidget);
    expect(changes, 2);
    semantics.dispose();
  });

  testWidgets('account transition dismisses the sensitivity choice', (
    tester,
  ) async {
    final requests = <http.Request>[];
    final session = await _openDetail(tester, requests: requests);
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(find.text('Sensitivity'), 200);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Sensitivity'));
    await tester.pumpAndSettle();
    expect(find.text('Restricted'), findsOneWidget);

    await session.signOut();
    await tester.pumpAndSettle();
    expect(find.text('Restricted'), findsNothing);
    expect(requests.where((request) => request.method == 'PATCH'), isEmpty);
  });

  testWidgets('public and internal sensitivity remains explicit', (
    tester,
  ) async {
    final semantics = tester.ensureSemantics();
    for (final sensitivity in ['', 'public', 'internal']) {
      final detail =
          jsonDecode(_fixture('document-detail.json')) as Map<String, dynamic>;
      detail['sensitivity'] = sensitivity;
      await _openDetail(tester, detail: detail);
      await tester.pumpAndSettle();
      await tester.scrollUntilVisible(find.text('Sensitivity'), 200);
      expect(
        find.bySemanticsLabel(
          'Sensitivity: ${switch (sensitivity) {
            'public' => 'Public',
            'internal' => 'Internal',
            _ => 'Not set',
          }}',
        ),
        findsOneWidget,
      );
      expect(find.textContaining('preview hidden'), findsNothing);
      await tester.pumpWidget(const SizedBox.shrink());
    }
    semantics.dispose();
  });

  testWidgets('failed reload retains identity and exposes error and retry', (
    tester,
  ) async {
    final reload = Completer<http.Response>();
    var reads = 0;
    final detail =
        jsonDecode(_fixture('document-detail.json')) as Map<String, dynamic>;
    detail['sensitivity'] = 'restricted';
    await _openDetail(
      tester,
      detail: detail,
      respond: (request) async {
        if (request.url.path == '/api/documents/91' &&
            request.method == 'GET') {
          reads++;
          if (reads == 2) return reload.future;
        }
        return null;
      },
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Edit document'));
    await tester.pumpAndSettle();
    await tester.enterText(
      find.widgetWithText(TextFormField, 'Title'),
      'Corrected electricity bill',
    );
    await tester.pump();
    await tester.ensureVisible(find.text('Save changes'));
    await tester.tap(find.text('Save changes'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    await tester.scrollUntilVisible(find.text('March electricity bill'), -250);
    await tester.pump();
    expect(find.text('March electricity bill'), findsOneWidget);
    expect(find.text('Refreshing document information…'), findsOneWidget);

    reload.complete(_unavailable('reload-91'));
    await tester.pumpAndSettle();
    expect(find.text('March electricity bill'), findsOneWidget);
    expect(find.text('Showing last loaded information.'), findsOneWidget);
    expect(find.textContaining('reload-91'), findsOneWidget);
    expect(find.text('Refreshing document information…'), findsNothing);
    await tester.ensureVisible(find.text('Retry'));
    await tester.tap(find.text('Retry'));
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(
      find.text('Corrected electricity bill'),
      -250,
    );
    expect(find.text('Corrected electricity bill'), findsOneWidget);
    expect(find.text('Showing last loaded information.'), findsNothing);
    expect(find.textContaining('reload-91'), findsNothing);
    await tester.drag(find.byType(Scrollable).first, const Offset(0, 1000));
    await tester.pumpAndSettle();
    expect(find.text('Restricted preview hidden'), findsOneWidget);
  });

  testWidgets('initial error recovers through metadata and preview retry', (
    tester,
  ) async {
    final semantics = tester.ensureSemantics();
    final initial = Completer<http.Response>();
    final preview = Completer<http.Response>();
    var reads = 0;
    var previews = 0;
    await _openDetail(
      tester,
      disableAnimations: true,
      respond: (request) async {
        if (request.url.path == '/api/documents/91') {
          reads++;
          if (reads == 1) return initial.future;
        }
        if (request.url.path.endsWith('/thumb')) {
          previews++;
          if (previews == 1) return preview.future;
          return http.Response.bytes(
            _png,
            200,
            headers: {'content-type': 'image/png'},
          );
        }
        return null;
      },
    );
    expect(find.bySemanticsLabel('Loading document'), findsOneWidget);
    initial.complete(_unavailable('initial-91'));
    await tester.pumpAndSettle();
    expect(find.textContaining('initial-91'), findsOneWidget);
    await tester.tap(find.text('Retry'));
    await tester.pump();
    await tester.pump();
    expect(find.text('March electricity bill'), findsOneWidget);
    await tester.ensureVisible(find.byType(CircularProgressIndicator));
    await tester.pump();
    expect(
      find.bySemanticsLabel(RegExp(r'\bLoading preview\b')),
      findsOneWidget,
    );
    preview.complete(http.Response('', 404));
    await tester.pumpAndSettle();
    expect(find.text('Preview is still being prepared.'), findsOneWidget);
    await tester.ensureVisible(find.text('Retry'));
    await tester.tap(find.text('Retry'));
    await tester.pumpAndSettle();
    expect(find.byType(Image), findsOneWidget);
    expect(find.text('No preview available'), findsNothing);
    semantics.dispose();
  });

  testWidgets(
    'email preview stays in memory and clears on lifecycle concealment',
    (tester) async {
      final platform = FakeWebViewPlatform();
      WebViewPlatform.instance = platform;
      final requests = <http.Request>[];
      final detail =
          jsonDecode(_fixture('document-detail.json')) as Map<String, dynamic>
            ..['mime_type'] = 'message/rfc822'
            ..['sensitivity'] = 'public';
      await _openDetail(
        tester,
        detail: detail,
        requests: requests,
        respond: (request) async {
          if (request.url.path.endsWith('/preview')) {
            return http.Response(
              '<!doctype html><html><head></head><body>Email body</body></html>',
              200,
              headers: {'content-type': 'text/html; charset=utf-8'},
            );
          }
          return null;
        },
      );
      await tester.pumpAndSettle();

      final previews = requests
          .where((request) => request.url.path.endsWith('/preview'))
          .toList();
      expect(previews, hasLength(1));
      expect(previews.single.url.queryParameters, isEmpty);
      expect(previews.single.headers['Accept'], 'text/html');
      expect(
        requests.where((request) => request.url.path.endsWith('/thumb')),
        isEmpty,
      );
      expect(find.byType(SandboxedEmailPreview), findsOneWidget);
      expect(
        platform.controller.loadedHtml.last,
        contains("default-src 'none'"),
      );

      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      await tester.pump();
      expect(find.byType(SandboxedEmailPreview), findsNothing);
      expect(platform.controller.loadedHtml.last, emptyWebViewPage);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pump();
      expect(
        requests.where((request) => request.url.path.endsWith('/preview')),
        hasLength(1),
      );
    },
  );

  testWidgets(
    'sensitive email fetches HTML only after Reveal and Hide purges it',
    (tester) async {
      final platform = FakeWebViewPlatform();
      WebViewPlatform.instance = platform;
      final requests = <http.Request>[];
      final detail =
          jsonDecode(_fixture('document-detail.json')) as Map<String, dynamic>
            ..['mime_type'] = 'message/rfc822'
            ..['sensitivity'] = 'restricted';
      await _openDetail(
        tester,
        detail: detail,
        requests: requests,
        respond: (request) async {
          if (request.url.path.endsWith('/preview')) {
            return http.Response(
              '<html><head></head><body>Restricted email</body></html>',
              200,
              headers: {'content-type': 'text/html; charset=utf-8'},
            );
          }
          return null;
        },
      );
      await tester.pumpAndSettle();

      expect(
        requests.where((request) => request.url.path.endsWith('/preview')),
        isEmpty,
      );
      await tester.tap(find.text('Reveal preview'));
      await tester.pumpAndSettle();
      final previews = requests
          .where((request) => request.url.path.endsWith('/preview'))
          .toList();
      expect(previews, hasLength(1));
      expect(previews.single.url.queryParameters, {'reveal': '1'});
      expect(find.byType(SandboxedEmailPreview), findsOneWidget);

      await tester.tap(find.text('Hide'));
      await tester.pump();
      expect(find.byType(SandboxedEmailPreview), findsNothing);
      expect(find.text('Restricted preview hidden'), findsOneWidget);
      expect(platform.controller.loadedHtml.last, emptyWebViewPage);
    },
  );

  testWidgets('capable users share a Suchi link from the primary action', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(320, 700));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    const channel = MethodChannel('test.suchi/detail-share');
    final channelCalls = <MethodCall>[];
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
          channelCalls.add(call);
          return null;
        });
    addTearDown(
      () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, null),
    );
    final user = jsonDecode(_fixture('whoami.json')) as Map<String, dynamic>
      ..['capabilities'] = ['share_links'];
    final requests = <http.Request>[];
    const shareToken =
        'bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb';
    await _openDetail(
      tester,
      requests: requests,
      user: user,
      fileChannel: channel,
      textScale: 2,
      respond: (request) async {
        if (request.url.path == '/api/share_links/') {
          return http.Response(
            jsonEncode({
              'id': 7,
              'token': shareToken,
              'visibility': 'network',
              'expires_at': 1900000000,
              'public_url': '/s/$shareToken',
            }),
            201,
            headers: {'content-type': 'application/json'},
          );
        }
        return null;
      },
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byTooltip('Share document'));
    await tester.pumpAndSettle();
    expect(find.text('Create and share link'), findsOneWidget);
    expect(find.text('Share original file'), findsOneWidget);
    expect(find.text('Never expires · No password'), findsOneWidget);
    expect(find.byType(SegmentedButton<ShareVisibility>), findsNothing);
    expect(find.text('Password (optional)'), findsNothing);
    expect(tester.takeException(), isNull);

    await tester.ensureVisible(find.text('Link options'));
    await tester.tap(find.text('Link options'));
    await tester.pumpAndSettle();
    final expiry = find.byType(DropdownButtonFormField<int>);
    await tester.ensureVisible(expiry);
    expect(tester.getSize(expiry).width, 240);
    final expiryControl = tester.widget<DropdownButtonFormField<int>>(expiry);
    expect(expiryControl.decoration.labelText, isNull);
    expect(tester.takeException(), isNull);
    await tester.tap(expiry);
    await tester.pumpAndSettle();
    await tester.tap(find.text('7 days').last);
    await tester.pumpAndSettle();
    final password = find.widgetWithText(TextField, 'Password (optional)');
    await tester.enterText(password, 'family');
    tester.view.viewInsets = const FakeViewPadding(bottom: 300);
    addTearDown(tester.view.resetViewInsets);
    await tester.pumpAndSettle();
    final adaptivePadding = tester.widget<Padding>(
      find
          .descendant(
            of: find.byType(AdaptiveSheetContent),
            matching: find.byType(Padding),
          )
          .first,
    );
    expect(adaptivePadding.padding.resolve(TextDirection.ltr).bottom, 0);
    final sheetScroll = tester.widget<SingleChildScrollView>(
      find.descendant(
        of: find.byType(AdaptiveSheetContent),
        matching: find.byType(SingleChildScrollView),
      ),
    );
    expect(
      sheetScroll.padding?.resolve(TextDirection.ltr).bottom,
      20 + 300 / tester.view.devicePixelRatio,
    );
    tester.view.resetViewInsets();
    await tester.pumpAndSettle();
    expect(tester.widget<TextField>(password).obscureText, isTrue);
    await tester.tap(find.byTooltip('Show password'));
    await tester.pump();
    expect(tester.widget<TextField>(password).obscureText, isFalse);
    expect(find.byTooltip('Hide password'), findsOneWidget);
    await tester.ensureVisible(find.text('Create and share link'));
    await tester.tap(find.text('Create and share link'));
    await tester.pumpAndSettle();

    final create = requests.singleWhere(
      (request) => request.url.path == '/api/share_links/',
    );
    expect(jsonDecode(create.body), {
      'doc_ids': [91],
      'label': 'March electricity bill',
      'visibility': 'network',
      'expires_in_sec': 604800,
      'password': 'family',
    });
    expect(channelCalls.single.method, 'share_link');
    expect(channelCalls.single.arguments, {
      'text':
          'March electricity bill — shared with Suchi\n'
          'https://suchi.example.com/s/$shareToken',
    });
  });

  for (final unavailable in [false, true]) {
    testWidgets(
      'Public links require expiry and never downgrade (unavailable: $unavailable)',
      (tester) async {
        await tester.binding.setSurfaceSize(const Size(320, 700));
        addTearDown(() => tester.binding.setSurfaceSize(null));
        const channel = MethodChannel('test.suchi/public-link');
        final calls = <MethodCall>[];
        final messenger =
            TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
        messenger.setMockMethodCallHandler(channel, (call) async {
          calls.add(call);
          return null;
        });
        addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
        final user = jsonDecode(_fixture('whoami.json')) as Map<String, dynamic>
          ..['role'] = 'admin'
          ..['public_share_available'] = true;
        final writes = <Map<String, dynamic>>[];
        final token = 'c' * 64;
        await _openDetail(
          tester,
          user: user,
          textScale: 2,
          fileChannel: channel,
          respond: (request) async {
            if (request.url.path != '/api/share_links/') return null;
            writes.add(jsonDecode(request.body) as Map<String, dynamic>);
            return http.Response(
              jsonEncode(
                unavailable
                    ? {'code': 'public_sharing_unavailable'}
                    : {
                        'id': 7,
                        'visibility': 'public',
                        'expires_at': 1900000000,
                        'token': token,
                        'public_url': 'https://links.example/s/$token',
                      },
              ),
              unavailable ? 409 : 201,
              headers: {'content-type': 'application/json'},
            );
          },
        );
        await tester.pumpAndSettle();
        Future<void> tap(String label) async {
          final target = find.text(label).hitTestable();
          if (target.evaluate().isEmpty) {
            await tester.ensureVisible(find.text(label).last);
          }
          await tester.tap(target.last);
          await tester.pumpAndSettle();
        }

        await tester.tap(find.byTooltip('Share document'));
        await tester.pumpAndSettle();
        expect(find.textContaining('reach your Suchi server'), findsOneWidget);
        await tap('Link options');
        await tap('Public');
        expect(find.text('7 days · No password'), findsOneWidget);
        final expiry = find.byType(DropdownButtonFormField<int>);
        await tester.ensureVisible(expiry);
        await tester.tap(expiry);
        await tester.pumpAndSettle();
        expect(find.text('Never expires'), findsNothing);
        await tap('1 day');
        await tap('Network');
        await tap('Public');
        expect(find.text('1 day · No password'), findsOneWidget);
        await tap('Create and share link');
        expect(writes.single['visibility'], 'public');
        expect(writes.single['expires_in_sec'], 86400);
        if (unavailable) {
          expect(calls, isEmpty);
          expect(find.textContaining('Public sharing is off'), findsOneWidget);
        } else {
          expect(calls.single.method, 'share_link');
          expect(
            (calls.single.arguments as Map)['text'],
            endsWith('https://links.example/s/$token'),
          );
        }
      },
    );
  }

  testWidgets('late share creation cannot cross an account transition', (
    tester,
  ) async {
    const channel = MethodChannel('test.suchi/detail-share-stale');
    final channelCalls = <MethodCall>[];
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
          channelCalls.add(call);
          return null;
        });
    addTearDown(
      () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, null),
    );
    final user = jsonDecode(_fixture('whoami.json')) as Map<String, dynamic>
      ..['capabilities'] = ['share_links'];
    final pending = Completer<http.Response>();
    final requested = Completer<void>();
    final session = await _openDetail(
      tester,
      user: user,
      fileChannel: channel,
      respond: (request) {
        if (request.url.path == '/api/share_links/') {
          requested.complete();
          return pending.future;
        }
        if (request.url.path == '/api/logout') {
          return Future.value(http.Response('', 204));
        }
        return Future.value(null);
      },
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Share document'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Create and share link'));
    await requested.future;

    await session.signOut();
    pending.complete(
      http.Response(
        jsonEncode({
          'id': 7,
          'token': 'bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb',
          'visibility': 'network',
          'expires_at': 0,
          'public_url': '/s/bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb',
        }),
        201,
        headers: {'content-type': 'application/json'},
      ),
    );
    await tester.pumpAndSettle();

    expect(channelCalls, isEmpty);
  });
  testWidgets('narrow 200% detail keeps the full hierarchy usable', (
    tester,
  ) async {
    final semantics = tester.ensureSemantics();
    await tester.binding.setSurfaceSize(const Size(320, 700));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await _openDetail(tester, textScale: 2);
    await tester.pumpAndSettle();

    expect(find.text('Open'), findsOneWidget);
    expect(find.text('PDF'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.scrollUntilVisible(find.text('File under…'), 200);
    expect(find.text('Read text'), findsOneWidget);
    expect(find.text('File under…'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.scrollUntilVisible(find.text('Sensitivity'), 200);
    expect(find.text('Not set'), findsOneWidget);
    await tester.scrollUntilVisible(
      find.text('Personal Outlook / mailbox'),
      200,
    );
    expect(find.text('Personal Outlook / mailbox'), findsOneWidget);
    expect(tester.takeException(), isNull);
    semantics.dispose();
  });
  testWidgets('account transition conceals preview and rejects late reveal', (
    tester,
  ) async {
    for (final delayed in [false, true]) {
      final pending = Completer<http.Response>();
      final detail =
          jsonDecode(_fixture('document-detail.json')) as Map<String, dynamic>;
      detail['sensitivity'] = 'restricted';
      final session = await _openDetail(
        tester,
        detail: detail,
        respond: (request) async {
          if (request.url.path.endsWith('/thumb')) {
            if (delayed) return pending.future;
            return http.Response.bytes(
              _png,
              200,
              headers: {'content-type': 'image/png'},
            );
          }
          return null;
        },
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Reveal preview'));
      if (delayed) {
        await tester.pump();
      } else {
        await tester.pumpAndSettle();
        expect(find.byType(Image), findsOneWidget);
      }
      await session.signOut();
      await tester.pump();
      expect(find.byType(Image, skipOffstage: false), findsNothing);
      expect(find.text('March electricity bill'), findsNothing);
      if (delayed) {
        pending.complete(
          http.Response.bytes(
            _png,
            200,
            headers: {'content-type': 'image/png'},
          ),
        );
        await tester.pumpAndSettle();
        expect(find.byType(Image, skipOffstage: false), findsNothing);
        expect(find.text('March electricity bill'), findsNothing);
      }
      await tester.pumpWidget(const SizedBox.shrink());
    }
  });
}

http.Response _json(String body) =>
    http.Response(body, 200, headers: {'content-type': 'application/json'});

http.Response _unavailable(String requestId) => http.Response(
  '{"error":{"message":"Temporarily unavailable"}}',
  503,
  headers: {'content-type': 'application/json', 'x-request-id': requestId},
);

Future<SessionController> _openDetail(
  WidgetTester tester, {
  Map<String, dynamic>? detail,
  List<http.Request>? requests,
  Future<http.Response?> Function(http.Request)? respond,
  VoidCallback? onChanged,
  bool disableAnimations = false,
  double textScale = 1,
  Map<String, dynamic>? user,
  MethodChannel? fileChannel,
}) async {
  final document =
      detail ??
      jsonDecode(_fixture('document-detail.json')) as Map<String, dynamic>;
  final transport = MockClient((request) async {
    requests?.add(request);
    final response = await respond?.call(request);
    if (response != null) return response;
    switch (request.url.path) {
      case '/api/handshake':
        return _json(_fixture('handshake.json'));
      case '/api/whoami':
        return _json(jsonEncode(user ?? jsonDecode(_fixture('whoami.json'))));
      case '/api/jd/categories/':
        return _json(_fixture('jd-categories.json'));
      case '/api/documents/91':
        if (request.method == 'PATCH') {
          document.addAll(jsonDecode(request.body) as Map<String, dynamic>);
          return _json('{"id":91}');
        }
        return _json(jsonEncode(document));
      case '/api/documents/91/thumb':
        return http.Response('', 202);
      default:
        return http.Response('', 404);
    }
  });
  final session = SessionController(
    vault: _MemoryVault(),
    clientFactory: (origin, token) =>
        SuchiClient(origin: origin, token: token, httpClient: transport),
  );
  await session.pairWithToken(serverAddress: _origin.toString(), token: _token);
  final categories = JdCategoryStore(
    client: session.client!,
    onUnauthorized: session.expire,
  );
  final directory = Directory.systemTemp.createTempSync('suchi-detail-test-');
  addTearDown(() {
    categories.dispose();
    session.dispose();
    directory.deleteSync(recursive: true);
  });
  await tester.pumpWidget(
    MaterialApp(
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      theme: SuchiTheme.light,
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context).copyWith(
          disableAnimations: disableAnimations,
          textScaler: TextScaler.linear(textScale),
        ),
        child: child!,
      ),
      home: DocumentDetailScreen(
        files: DocumentFiles(
          root: directory,
          channel: fileChannel,
          storageCapacity: _UnlimitedStorage(),
        ),
        documentId: 91,
        client: session.client!,
        session: session,
        cache: ThumbnailMemoryCache(),
        categories: categories,
        onChanged: onChanged,
      ),
    ),
  );
  return session;
}

final class _MemoryVault implements CredentialVault {
  @override
  Future<void> clear() async {}

  @override
  Future<StoredCredentials?> read() async => null;

  @override
  Future<void> save(StoredCredentials credentials) async {}
}

final class _UnlimitedStorage implements StorageCapacity {
  @override
  Future<int> availableBytes(String absolutePath) async => 1 << 60;
}
