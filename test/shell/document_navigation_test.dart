import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:drift/drift.dart' as drift;
import 'package:drift/native.dart';
import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:suchi_companion/folders/folder_bridge.dart';
import 'package:suchi_companion/folders/folder_import_controller.dart';
import 'package:suchi_companion/api/suchi_client.dart';
import 'package:suchi_companion/app/app_services.dart';
import 'package:suchi_companion/app/display_environment.dart';
import 'package:suchi_companion/auth/account_identity.dart';
import 'package:suchi_companion/auth/credential_vault.dart';
import 'package:suchi_companion/auth/session_controller.dart';
import 'package:suchi_companion/detail/document_detail_screen.dart';
import 'package:suchi_companion/detail/document_files.dart';
import 'package:suchi_companion/documents/document_list_mode.dart';
import 'package:suchi_companion/documents/documents_screen.dart';
import 'package:suchi_companion/documents/thumbnail_cache.dart';
import 'package:suchi_companion/inbox/inbox_screen.dart';
import 'package:suchi_companion/l10n/l10n.dart';
import 'package:suchi_companion/more/app_settings_controller.dart';
import 'package:suchi_companion/more/more_screen.dart';
import 'package:suchi_companion/offline/offline_document_store.dart';
import 'package:suchi_companion/scan/background_upload.dart';
import 'package:suchi_companion/scan/network_monitor.dart';
import 'package:suchi_companion/scan/scan_capture_controller.dart';
import 'package:suchi_companion/scan/scan_database.dart';
import 'package:suchi_companion/scan/scan_queue_screen.dart';
import 'package:suchi_companion/scan/scan_queue_store.dart';
import 'package:suchi_companion/scan/scanner_bridge.dart';
import 'package:suchi_companion/scan/storage_protection.dart';
import 'package:suchi_companion/scan/upload_coordinator.dart';
import 'package:suchi_companion/share/share_bridge.dart';
import 'package:suchi_companion/share/share_import_controller.dart';
import 'package:suchi_companion/shell/shell.dart';
import 'package:suchi_companion/theme/suchi_theme.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory temporary;
  late ScanDatabase database;
  late AppServices services;
  late _Archive archive;
  late _MutableNetwork network;
  late _MemoryVault vault;
  late _ShareExtension shareBridge;
  bool servicesReady = false;
  bool returnCapture = false;
  late int scannerCalls;

  setUp(() async {
    FlutterSecureStorage.setMockInitialValues({});
    archive = _Archive();
    network = _MutableNetwork();
    vault = _MemoryVault();
    returnCapture = false;
    scannerCalls = 0;
    servicesReady = false;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(const MethodChannel(scannerChannelName), (
          call,
        ) async {
          if (call.method == 'discardCapture') return null;
          scannerCalls++;
          if (returnCapture) {
            return {
              'cancelled': false,
              'page_count': 1,
              'pages': <Object>[],
              'pdf_path': '${temporary.path}/camera.pdf',
            };
          }
          return {'cancelled': true, 'page_count': 0, 'pages': <Object>[]};
        });
    temporary = await Directory.systemTemp.createTemp('suchi-navigation-');
    database = ScanDatabase(NativeDatabase.memory());
    final queue = await ScanQueueStore.open(
      database: database,
      root: Directory('${temporary.path}/queue'),
      storageProtection: const _NoopProtection(),
      storageCapacity: const _NoopProtection(),
    );
    final session = SessionController(
      vault: vault,
      onPauseUploads: () async {
        if (servicesReady) await services.uploads.pause();
      },
      onResumeUploads: () async {
        if (servicesReady) await services.uploads.resume();
      },
      clientFactory: (origin, token) => SuchiClient(
        origin: origin,
        token: token,
        httpClient: MockClient(archive.handle),
      ),
    );
    await session.pairWithToken(
      serverAddress: 'https://suchi.example.com',
      token: 'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa',
    );
    shareBridge = _ShareExtension();
    final files = Directory('${temporary.path}/exports');
    await files.create();
    final documentFiles = DocumentFiles(
      root: files,
      storageCapacity: const _NoopProtection(),
    );
    final offlineDocuments = await OfflineDocumentStore.open(
      files: documentFiles,
      root: Directory('${temporary.path}/offline'),
      storageProtection: const _NoopProtection(),
      storageCapacity: const _NoopProtection(),
    );
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('page.suchi.companion/documents'),
          (_) async => null,
        );
    services = AppServices(
      queue: queue,
      session: session,
      settings: AppSettingsController(database),
      uploads: UploadCoordinator(
        store: queue,
        network: network,
        currentClient: () => session.client,
        currentIdentity: () => session.identity,
        deviceOcrEnabled: () => false,
        onUnauthorized: session.expire,
      ),
      backgroundUploads: const NoopBackgroundUploadScheduler(),
      network: _OnlineNetwork(),
      offlineDocuments: offlineDocuments,
      capture: ScanCaptureController(
        scanner: ScannerBridge(),
        queue: queue,
        currentIdentity: () => session.identity,
      ),
      shareBridge: shareBridge,
      shareImport: ShareImportController(
        intake: shareBridge,
        queue: queue,
        currentIdentity: () => session.identity,
      ),
      folderImport: FolderImportController(
        source: FolderBridge(),
        queue: queue,
        currentClient: () => session.client,
        currentIdentity: () => session.identity,
        onUnauthorized: session.expire,
      ),
      thumbnails: ThumbnailMemoryCache(),
      documentFiles: documentFiles,
    );
    await services.settings.initialize();
    servicesReady = true;
  });

  tearDown(() async {
    await services.close();
    await database.close();
    await temporary.delete(recursive: true);
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel(scannerChannelName),
          null,
        );
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('page.suchi.companion/documents'),
          null,
        );
  });

  void testNavigation(
    String description,
    Future<void> Function(WidgetTester) body,
  ) {
    testWidgets(description, (tester) async {
      try {
        await body(tester);
      } finally {
        // Drift schedules stream cleanup when the shell unmounts.
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pumpAndSettle();
      }
    });
  }

  Future<void> showShell(
    WidgetTester tester, {
    TargetPlatform platform = TargetPlatform.android,
    double textScale = 1,
    Size size = const Size(390, 844),
  }) async {
    await tester.binding.setSurfaceSize(size);
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        theme: SuchiTheme.light.copyWith(platform: platform),
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context)
              .copyWith(textScaler: TextScaler.linear(textScale)),
          child: child!,
        ),
        home: ListenableBuilder(
          listenable: services.session,
          builder: (context, _) =>
              services.session.state == SessionState.signedIn ||
                  services.session.state == SessionState.offline
              ? SuchiShell(services: services)
              : const Scaffold(body: Text('Signed out')),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  Future<void> retainUpload(
    WidgetTester tester, {
    String id = 'accepted-upload',
    String state = 'filed',
    int? documentId = 35,
    bool restored = false,
    bool split = false,
    String? splitIds,
    bool foreign = false,
  }) async {
    await tester.runAsync(() async {
      await database
          .into(database.scanUploads)
          .insert(
            ScanUploadsCompanion.insert(
              id: id,
              payloadPath: '$id.pdf',
              sha256: 'a' * 64,
              byteSize: 9,
              mimeType: 'application/pdf',
              filename: '$id.pdf',
              source: 'share',
              pageCount: 1,
              state: state,
              identityUserId: drift.Value(
                state == 'unassigned' ? null : services.session.user!.userId,
              ),
              identityOrigin: drift.Value(
                state == 'unassigned'
                    ? null
                    : foreign
                    ? 'https://another.example.com'
                    : services.session.origin.toString(),
              ),
              identitySystemId: drift.Value(
                state == 'unassigned' ? null : services.session.user!.systemId,
              ),
              serverDocumentId: drift.Value(documentId),
              restored: drift.Value(restored),
              split: drift.Value(split),
              splitOriginId: drift.Value(split ? 35 : null),
              splitDocumentIds: drift.Value(splitIds),
              createdAtMs: 1,
              updatedAtMs: 1,
            ),
          );
    });
  }

  Future<void> showQueue(WidgetTester tester) async {
    // A retained unassigned item exposes View even with historical successes.
    await retainUpload(
      tester,
      id: 'local-upload',
      state: 'unassigned',
      documentId: null,
    );
    await showShell(tester);
    await tester.tap(find.text('View'));
    await tester.pumpAndSettle();
    expect(find.byType(ScanQueueScreen), findsOneWidget);
    expect(scannerCalls, 0);
  }

  Future<void> openRetained(
    WidgetTester tester, {
    String id = 'accepted-upload',
  }) async {
    await _scrollTo(tester, ScanQueueScreen, '$id.pdf');
    await tester.tap(find.text('$id.pdf'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
  }

  testNavigation(
    'full-width iPhone status bar leaves the signed-in shell usable',
    (tester) async {
      const channel = MethodChannel(layoutChannelName);
      final messenger = tester.binding.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(
        channel,
        (_) async => {
          'verticalBarEdge': 'unspecified',
          'regions': [
            {'kind': 'occlusion', 'x': 0, 'y': 0, 'width': 430, 'height': 54},
          ],
        },
      );
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      await tester.binding.setSurfaceSize(const Size(430, 932));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await tester.pumpWidget(
        DisplayEnvironmentScope(
          child: MaterialApp(
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            theme: SuchiTheme.dark.copyWith(platform: TargetPlatform.iOS),
            home: SuchiShell(services: services),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(tester.getSize(find.byType(InboxScreen)).width, 430);
      await tester.tap(find.text('Documents').last);
      await tester.pumpAndSettle();
      expect(find.text('All documents').hitTestable(), findsOneWidget);
    },
  );

  testNavigation('empty Inbox cold start opens Documents only once', (
    tester,
  ) async {
    archive.documents.removeWhere((item) => item['jd_category_id'] == 49);
    await showShell(tester);
    expect(find.byType(DocumentsScreen), findsOneWidget);
    expect(find.text('All documents'), findsOneWidget);

    await tester.tap(find.text('Inbox').last);
    await tester.pumpAndSettle();
    expect(find.byType(InboxScreen), findsOneWidget);
    expect(find.text('Inbox clear'), findsOneWidget);
  });

  testNavigation('failed initial Inbox load does not redirect after Retry', (
    tester,
  ) async {
    archive.documents.removeWhere((item) => item['jd_category_id'] == 49);
    archive.inboxFailures = 1;
    await showShell(tester);
    expect(find.byType(InboxScreen), findsOneWidget);
    await tester.tap(find.text('Retry'));
    await tester.pumpAndSettle();
    expect(find.byType(InboxScreen), findsOneWidget);
    expect(find.text('Inbox clear'), findsOneWidget);
  });

  testNavigation('late empty Inbox cannot override the chosen tab', (
    tester,
  ) async {
    archive.documents.removeWhere((item) => item['jd_category_id'] == 49);
    final pending = Completer<http.Response>();
    archive.pendingInbox = pending;
    await showShell(tester);
    await tester.tap(find.text('More').last);
    await tester.pumpAndSettle();
    pending.complete(_json({'count': 0, 'next': null, 'results': []}));
    await tester.pumpAndSettle();
    expect(find.text('Suchi Companion'), findsOneWidget);
    await tester.tap(find.text('Inbox').last);
    await tester.pumpAndSettle();
    expect(find.text('Inbox clear'), findsOneWidget);
  });

  testNavigation('late empty Inbox cannot navigate after sign-out', (
    tester,
  ) async {
    archive.documents.removeWhere((item) => item['jd_category_id'] == 49);
    final pending = Completer<http.Response>();
    archive.pendingInbox = pending;
    await showShell(tester);
    await services.session.signOut();
    await tester.pumpAndSettle();
    pending.complete(_json({'count': 0, 'next': null, 'results': []}));
    await tester.pumpAndSettle();
    expect(find.text('Signed out'), findsOneWidget);
  });

  for (final acceptance in [
    (state: 'filed', restored: false),
    (state: 'filed', restored: true),
    (state: 'duplicate', restored: false),
    (state: 'processingServer', restored: false),
    (state: 'processingFailed', restored: false),
  ]) {
    testNavigation(
      'accepted ${acceptance.state} restored=${acceptance.restored} opens detail and Back stays in Scan',
      (tester) async {
        await retainUpload(
          tester,
          state: acceptance.state,
          restored: acceptance.restored,
        );
        await showQueue(tester);
        await openRetained(tester);
        await tester.pumpAndSettle();
        expect(find.byType(DocumentDetailScreen), findsOneWidget);
        expect(find.text('Receipt 035'), findsOneWidget);
        await tester.pageBack();
        await tester.pumpAndSettle();
        expect(find.text('accepted-upload.pdf').hitTestable(), findsOneWidget);
        expect(scannerCalls, 0);
      },
    );
  }

  test('offline restore binds a new share until verified reconnect', () async {
    archive.networkUnavailable = true;
    await services.session.initialize();
    expect(services.session.state, SessionState.offline);
    final owner = services.session.identity!;
    final bytes = utf8.encode('%PDF-1.4\n');
    final file = await File('${temporary.path}/bill.pdf').writeAsBytes(bytes);
    final digest = sha256.convert(bytes).toString();
    shareBridge.batch = SharedBatch(
      id: '33333333-3333-4333-8333-333333333333',
      createdAt: DateTime.utc(2026),
      account: shareBridge.account,
      complete: true,
      rejectedCount: 0,
      items: [
        SharedItem(
          index: 0,
          path: file.path,
          name: 'bill.pdf',
          mime: 'application/pdf',
          size: bytes.length,
          sha256: digest,
        ),
      ],
    );
    await services.uploads.start();
    await services.shareImport.processPending();
    final queued = (await services.queue.allUploads()).single;
    expect(queued.state, 'queued');
    expect(queueUploadBelongsToIdentity(queued, owner), isTrue);
    expect(archive.requests.where((r) => r.method == 'POST'), isEmpty);

    archive.uploadDigest = digest;
    archive.uploadSize = bytes.length;
    archive.networkUnavailable = false;
    network.online = true;
    await services.session.retryStoredCredentials();
    expect((await database.uploadById(queued.id))?.state, 'duplicate');
    expect(archive.requests.where((r) => r.method == 'POST'), hasLength(1));
    expect(shareBridge.account, shareAccountKey(owner));
    expect(await services.session.signOut(), isTrue);
    expect(shareBridge.account, isEmpty);
  });

  test(
    'a revoked pairing clears share ownership even during restore',
    () async {
      await services.session.initialize();
      expect(shareBridge.account, isNotEmpty);
      archive.revoked = true;
      await services.session.retryStoredCredentials();
      expect(services.session.state, SessionState.expired);
      expect(shareBridge.account, isEmpty);
    },
  );

  testNavigation(
    'offline capture stays protected and account-bound until verified reconnect',
    (tester) async {
      archive.networkUnavailable = true;
      await services.session.retryStoredCredentials();
      expect(services.session.state, SessionState.offline);
      final identity = services.session.identity!;
      final requestCount = archive.requests.length;
      await tester.runAsync(() async {
        await File('${temporary.path}/camera.pdf').writeAsBytes([
          0x25,
          0x50,
          0x44,
          0x46,
          0x2d,
          0x31,
          0x2e,
          0x34,
          0x0a,
        ], flush: true);
      });
      returnCapture = true;
      await showShell(tester);
      expect(find.byType(DocumentsScreen), findsOneWidget);
      expect(find.byType(InboxScreen), findsNothing);
      expect(find.text('Search'), findsNothing);
      await tester.tap(find.text('More'));
      await tester.pumpAndSettle();
      expect(
        tester.widget<ListTile>(find.widgetWithText(ListTile, 'Trash')).onTap,
        isNull,
      );
      expect(archive.requests, hasLength(requestCount));
      await tester.tap(find.byType(ScanDockButton));
      await _pumpQueueWork(tester);
      for (
        var attempt = 0;
        attempt < 100 && services.capture.isBusy;
        attempt++
      ) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)),
        );
        await tester.pump(const Duration(milliseconds: 20));
      }
      expect(scannerCalls, 1);
      expect(
        services.capture.state,
        ScanCaptureState.complete,
        reason:
            '${services.capture.errorCode}: ${services.capture.errorMessage}',
      );
      expect(find.byType(ScanQueueScreen), findsOneWidget);
      final queued = (await tester.runAsync(services.queue.allUploads))!.single;
      expect(queued.state, 'queued');
      expect(queueUploadBelongsToIdentity(queued, identity), isTrue);
      expect(
        await tester.runAsync(() => services.queue.verifyPayload(queued)),
        isTrue,
      );
      expect(find.text(queued.filename), findsOneWidget);
      expect(archive.requests, hasLength(requestCount));

      await retainUpload(
        tester,
        id: 'foreign-capture',
        state: 'queued',
        documentId: null,
        foreign: true,
      );
      await _pumpQueueWork(tester);
      expect(find.text('foreign-capture.pdf'), findsNothing);
      archive.uploadDigest = queued.sha256;
      archive.uploadSize = queued.byteSize;
      network.online = true;
      await tester.runAsync(() async {
        await services.uploads.start();
        await services.uploads.resume();
      });
      expect(archive.requests, hasLength(requestCount));
      archive.networkUnavailable = false;
      final reconnect = services.session.retryStoredCredentials();
      await _pumpQueueWork(tester);
      await tester.runAsync(() => reconnect);
      expect(services.session.state, SessionState.signedIn);
      final localAfterReconnect = await tester.runAsync(
        () => services.queue.database.uploadById(queued.id),
      );
      final foreignAfterReconnect = await tester.runAsync(
        () => services.queue.database.uploadById('foreign-capture'),
      );
      expect(localAfterReconnect?.state, 'duplicate');
      expect(foreignAfterReconnect?.state, 'queued');
      expect(
        archive.requests.where(
          (request) =>
              request.method == 'POST' && request.url.path == '/api/documents/',
        ),
        hasLength(1),
      );
      expect(find.byType(InboxScreen, skipOffstage: false), findsOneWidget);
      expect(find.text('Search'), findsOneWidget);
    },
  );

  testNavigation('local-only and foreign queue documents cannot navigate', (
    tester,
  ) async {
    for (final state in ['queued', 'uploading', 'uploadFailed']) {
      await retainUpload(tester, id: state, state: state, documentId: null);
    }
    await retainUpload(tester, id: 'foreign', foreign: true);
    await showQueue(tester);
    for (final id in ['local-upload', 'queued', 'uploading', 'uploadFailed']) {
      await openRetained(tester, id: id);
      expect(find.byType(DocumentDetailScreen), findsNothing);
    }
    expect(find.text('foreign.pdf'), findsNothing);
    expect(
      archive.requests.where(
        (request) => RegExp(r'^/api/documents/\d+$').hasMatch(request.url.path),
      ),
      isEmpty,
    );
    expect(scannerCalls, 0);
  });

  testNavigation(
    'split upload shows actual ordered titles and opens only chosen child',
    (tester) async {
      await retainUpload(tester, split: true, splitIds: '[101,102,101]');
      archive.splitResults = [
        {...archive.documents[101], 'split_origin_id': 35, 'split_index': 1},
        {...archive.documents[100], 'split_origin_id': 35, 'split_index': 0},
        {...archive.documents[102], 'split_origin_id': 35, 'split_index': 2},
      ];
      await showQueue(tester);
      await openRetained(tester);
      await tester.pumpAndSettle();
      expect(find.text('Documents from this upload'), findsOneWidget);
      expect(find.text('Receipt 103'), findsNothing);
      expect(
        tester.getTopLeft(find.text('Receipt 101')).dy,
        lessThan(tester.getTopLeft(find.text('Receipt 102')).dy),
      );
      expect(find.text('Part 1'), findsOneWidget);
      await tester.tap(find.text('Receipt 102'));
      await tester.pumpAndSettle();
      expect(find.byType(DocumentDetailScreen), findsOneWidget);
      expect(find.text('Receipt 102'), findsOneWidget);
      expect(
        archive.requests.any(
          (request) => request.url.path == '/api/documents/35',
        ),
        isFalse,
      );
      await tester.pageBack();
      await tester.pumpAndSettle();
      expect(find.text('accepted-upload.pdf'), findsOneWidget);
      expect(scannerCalls, 0);
    },
  );

  testNavigation(
    'one distinct split child opens directly without loading a picker',
    (tester) async {
      await retainUpload(tester, split: true, splitIds: '[102,102]');
      await showQueue(tester);
      await openRetained(tester);
      await tester.pumpAndSettle();
      expect(find.text('Receipt 102'), findsOneWidget);
      expect(find.text('Documents from this upload'), findsNothing);
      expect(
        archive.listRequests.where(
          (request) =>
              request.url.queryParameters.containsKey('split_origin_id'),
        ),
        isEmpty,
      );
      expect(
        archive.requests.any(
          (request) => request.url.path == '/api/documents/35',
        ),
        isFalse,
      );
    },
  );

  testNavigation(
    'split load failure retries and later refresh failure retains usable children',
    (tester) async {
      await retainUpload(tester, split: true, splitIds: '[101,102]');
      archive.failSplit = true;
      archive.splitResults = [
        {...archive.documents[101], 'split_origin_id': 35, 'split_index': 1},
      ];
      await showQueue(tester);
      await openRetained(tester);
      await tester.pumpAndSettle();
      expect(find.text('Split lookup unavailable.'), findsOneWidget);
      expect(find.text('Request split-request'), findsOneWidget);
      archive.failSplit = false;
      await tester.tap(find.text('Retry'));
      await tester.pumpAndSettle();
      expect(find.text('Receipt 102'), findsOneWidget);
      expect(
        find.text('Some documents from this upload are no longer available.'),
        findsOneWidget,
      );
      archive.failSplit = true;
      await tester.tap(find.text('Refresh'));
      await tester.pumpAndSettle();
      expect(find.text('Split lookup unavailable.'), findsOneWidget);
      await tester.tap(find.text('Receipt 102'));
      await tester.pumpAndSettle();
      expect(find.byType(DocumentDetailScreen), findsOneWidget);
      expect(find.text('Receipt 102'), findsOneWidget);
    },
  );

  testNavigation(
    'missing split children show unavailable without opening the parent',
    (tester) async {
      await retainUpload(tester, split: true, splitIds: '[101,102]');
      await showQueue(tester);
      await openRetained(tester);
      await tester.pumpAndSettle();
      expect(
        find.text('These split documents are no longer available.'),
        findsOneWidget,
      );
      await tester.tap(find.text('Close'));
      await tester.pumpAndSettle();
      expect(find.byType(DocumentDetailScreen), findsNothing);
      expect(find.text('accepted-upload.pdf'), findsOneWidget);
    },
  );

  for (final ids in ['invalid', '[]', '[0,102]', '["101",102]', '[35,102]']) {
    testNavigation('malformed split IDs $ids never fall back to parent', (
      tester,
    ) async {
      await retainUpload(tester, split: true, splitIds: ids);
      await showQueue(tester);
      await openRetained(tester);
      await tester.pumpAndSettle();
      expect(
        find.text('Documents from this upload could not be identified.'),
        findsOneWidget,
      );
      expect(find.byType(DocumentDetailScreen), findsNothing);
      expect(
        archive.listRequests.where(
          (request) =>
              request.url.queryParameters.containsKey('split_origin_id'),
        ),
        isEmpty,
      );
    });
  }

  for (final changeOrigin in [false, true]) {
    testNavigation(
      'account transition changeOrigin=$changeOrigin removes only owned picker and rejects late children',
      (tester) async {
        await retainUpload(tester, split: true, splitIds: '[101,102]');
        final pending = Completer<http.Response>();
        archive.pendingSplit = pending;
        await showQueue(tester);
        await openRetained(tester);
        expect(find.text('Documents from this upload'), findsOneWidget);
        unawaited(
          showDialog<void>(
            context: tester.element(find.text('Documents from this upload')),
            builder: (context) => AlertDialog(
              title: const Text('Unrelated dialog'),
              actions: [
                TextButton(
                  onPressed: () => Navigator.pop(context),
                  child: const Text('Dismiss dialog'),
                ),
              ],
            ),
          ),
        );
        await tester.pumpAndSettle();
        if (changeOrigin) {
          await services.session.pairWithToken(
            serverAddress: 'https://another.example.com',
            token: 'bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb',
          );
        } else {
          await services.session.signOut();
        }
        await tester.pump();
        expect(
          find.text('Documents from this upload', skipOffstage: false),
          findsNothing,
        );
        expect(find.text('Unrelated dialog'), findsOneWidget);
        pending.complete(
          _json({
            'count': 1,
            'results': [
              {
                ...archive.documents[101],
                'split_origin_id': 35,
                'split_index': 1,
              },
            ],
          }),
        );
        await tester.pumpAndSettle();
        expect(find.text('Receipt 102', skipOffstage: false), findsNothing);
        await tester.tap(find.text('Dismiss dialog'));
        await tester.pumpAndSettle();
        if (changeOrigin) {
          expect(
            services.session.origin,
            Uri.parse('https://another.example.com'),
          );
          expect(find.byType(SuchiShell), findsOneWidget);
        } else {
          expect(find.text('Signed out'), findsOneWidget);
        }
        expect(find.byType(DocumentDetailScreen), findsNothing);
        expect(tester.takeException(), isNull);
      },
    );
  }

  testNavigation(
    'queue recovery actions do not navigate and discard cancellation retains row',
    (tester) async {
      await retainUpload(tester, state: 'processingFailed');
      await retainUpload(
        tester,
        id: 'failed-upload',
        state: 'uploadFailed',
        documentId: null,
      );
      await showQueue(tester);
      await _scrollTo(tester, ScanQueueScreen, 'accepted-upload.pdf');
      await tester.tap(find.text('Check again'));
      await _pumpQueueWork(tester);
      expect(find.byType(DocumentDetailScreen), findsNothing);
      expect(find.text('Check again'), findsNothing);
      await _scrollTo(tester, ScanQueueScreen, 'failed-upload.pdf');
      final failedRow = find.byKey(const ValueKey('failed-upload'));
      await tester.tap(
        find.descendant(of: failedRow, matching: find.text('Discard')),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(find.text('failed-upload.pdf'), findsOneWidget);
      expect(find.byType(DocumentDetailScreen), findsNothing);
      await tester.tap(
        find.descendant(of: failedRow, matching: find.text('Retry')),
      );
      await _pumpQueueWork(tester);
      expect(find.byType(DocumentDetailScreen), findsNothing);
      expect(
        find.descendant(of: failedRow, matching: find.text('Retry')),
        findsNothing,
      );
      expect(
        archive.requests.any((request) => request.method == 'POST'),
        isFalse,
      );
      expect(scannerCalls, 0);
    },
  );

  testNavigation('Documents search opens a focused, retained Search field', (
    tester,
  ) async {
    await showShell(tester);
    final field = find.byKey(
      const ValueKey('archive-search'),
      skipOffstage: false,
    );
    bool focused() => tester.widget<TextField>(field).focusNode!.hasFocus;

    expect(focused(), isFalse);
    await tester.tap(find.text('Search').last);
    await tester.pumpAndSettle();
    expect(focused(), isFalse);

    await tester.tap(find.text('Documents').last);
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Search documents'));
    await tester.pumpAndSettle();
    expect(focused(), isTrue);
    expect(tester.testTextInput.isVisible, isTrue);

    await tester.enterText(field, 'receipt');
    await tester.pumpAndSettle();
    await tester.tap(find.text('Documents').last);
    await tester.pumpAndSettle();
    expect(focused(), isFalse);
    await tester.tap(find.byTooltip('Search documents'));
    await tester.pumpAndSettle();
    expect(focused(), isTrue);
    expect(tester.widget<TextField>(field).controller!.text, 'receipt');
  });

  Future<void> openSavedView(
    WidgetTester tester,
    TargetPlatform platform,
  ) async {
    archive.savedViews.add({
      'id': 7,
      'name': 'Quarterly tax',
      'filter_json': '{"q":"quarterly tax","tags__id__in":[2,4],"document_ids":[17,42],"ordering":"title"}',
      'display': 'list',
      'position': 0,
      'created_at': 1770000000,
      'updated_at': 1770000000,
    });
    await showShell(tester, platform: platform);
    await tester.tap(find.text('Search').last);
    await tester.pumpAndSettle();
    expect(find.text('Quarterly tax').hitTestable(), findsOneWidget);

    final requestsBefore = archive.listRequests.length;
    await tester.tap(find.byKey(const ValueKey('saved-view-7')));
    await tester.pumpAndSettle();

    final title = find.text('Quarterly tax').hitTestable();
    expect(title, findsOneWidget);
    final count = find.textContaining(RegExp(r'^\d+ documents?$'));
    expect(tester.getTopLeft(title).dx, tester.getTopLeft(count).dx);
    expect(archive.listRequests, hasLength(requestsBefore + 1));
    expect(archive.listRequests.last.url.queryParameters, {
      'page': '1',
      'page_size': '30',
      'ordering': 'title',
      'q': 'quarterly tax',
      'tags__id__in': '2,4',
      'document_ids': '17,42',
    });
  }

  testNavigation('Saved View close and system back return to Search', (
    tester,
  ) async {
    await openSavedView(tester, TargetPlatform.android);
    await tester.tap(find.byTooltip('Back to Search'));
    await tester.pumpAndSettle();
    final row = find.byKey(const ValueKey('saved-view-7')).hitTestable();
    expect(row, findsOneWidget);
    await tester.tap(row);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Receipt 001'));
    await tester.pumpAndSettle();
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.byType(DocumentDetailScreen), findsNothing);
    expect(find.text('Receipt 001').hitTestable(), findsOneWidget);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(row, findsOneWidget);
    await tester.tap(find.text('Documents').last);
    await tester.pumpAndSettle();
    expect(find.text('All documents'), findsOneWidget);
  });

  testNavigation('iOS Saved View returns to Search only on a left-edge swipe', (
    tester,
  ) async {
    await openSavedView(tester, TargetPlatform.iOS);
    final row = find.byKey(const ValueKey('saved-view-7')).hitTestable();
    // A swipe starting on a row must still offer to keep it offline.
    await tester.dragFrom(const Offset(120, 420), const Offset(260, 0));
    await tester.pumpAndSettle();
    expect(find.text('Keep sensitive document offline?'), findsOneWidget);
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(find.text('Receipt 001').hitTestable(), findsOneWidget);
    await tester.tap(find.byTooltip('Back to Search'));
    await tester.pumpAndSettle();
    expect(row, findsOneWidget);
    await tester.tap(row);
    await tester.pumpAndSettle();
    expect(find.text('Receipt 001').hitTestable(), findsOneWidget);
    await tester.dragFrom(const Offset(5, 420), const Offset(370, 0));
    await tester.pumpAndSettle();
    expect(row, findsOneWidget);
    expect(find.byType(DocumentsScreen), findsNothing);
  });

  testNavigation('780px workspace keeps document list and detail together', (
    tester,
  ) async {
    await showShell(tester, size: const Size(780, 844));
    expect(find.byKey(const ValueKey('suchi-rail')), findsOneWidget);
    expect(find.text('Select a document'), findsOneWidget);

    await tester.tap(find.text('Documents').last);
    await tester.pumpAndSettle();
    await _scrollTo(tester, DocumentsScreen, 'Receipt 035');
    await tester.tap(find.text('Receipt 035'));
    await tester.pumpAndSettle();

    expect(find.byType(DocumentsScreen), findsOneWidget);
    expect(find.byType(DocumentDetailScreen), findsOneWidget);
    expect(find.text('Receipt 035').hitTestable(), findsWidgets);
    await tester.pageBack();
    await tester.pumpAndSettle();
    expect(find.byType(DocumentDetailScreen), findsNothing);
    expect(find.text('Select a document'), findsOneWidget);
    expect(find.byType(DocumentsScreen), findsOneWidget);
  });

  testNavigation('compact and iPad resize preserve list and detail state', (
    tester,
  ) async {
    await showShell(tester);
    await tester.tap(find.text('Documents').last);
    await tester.pumpAndSettle();
    await _scrollTo(tester, DocumentsScreen, 'Receipt 035');
    final offset = _listOffset(tester, DocumentsScreen);
    final requestsBefore = archive.listRequests.length;

    await tester.tap(find.text('Receipt 035'));
    await tester.pumpAndSettle();
    expect(find.byType(DocumentDetailScreen), findsOneWidget);
    expect(find.byType(ScanDockButton), findsNothing);

    await tester.binding.setSurfaceSize(const Size(1024, 1366));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('suchi-rail')), findsOneWidget);
    expect(find.byType(DocumentsScreen), findsOneWidget);
    expect(find.byType(DocumentDetailScreen), findsOneWidget);
    expect(_listOffset(tester, DocumentsScreen), closeTo(offset, 0.1));
    expect(archive.listRequests, hasLength(requestsBefore));

    await tester.binding.setSurfaceSize(const Size(390, 844));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('suchi-rail')), findsNothing);
    expect(find.byType(DocumentDetailScreen), findsOneWidget);
    expect(find.byType(ScanDockButton), findsNothing);

    await tester.pageBack();
    await tester.pumpAndSettle();
    expect(find.byType(DocumentDetailScreen), findsNothing);
    expect(find.text('Receipt 035').hitTestable(), findsOneWidget);
    expect(find.byType(ScanDockButton), findsOneWidget);
    expect(_listOffset(tester, DocumentsScreen), closeTo(offset, 0.1));
    expect(archive.listRequests, hasLength(requestsBefore));
  });

  testNavigation(
    'Watched folders opens from More, not Scan, without using the camera',
    (tester) async {
      await showQueue(tester);
      expect(find.text('Files'), findsOneWidget);
      expect(find.text('Photos'), findsOneWidget);
      expect(find.byTooltip('Import a folder'), findsNothing);
      expect(find.text('Folder'), findsNothing);
      expect(find.text('Watched folders'), findsNothing);

      await tester.tap(find.text('More').last);
      await tester.pumpAndSettle();
      await _scrollTo(tester, MoreScreen, 'Watched folders');
      await tester.tap(find.text('Watched folders'));
      await tester.pumpAndSettle();
      expect(find.text('Add folder').hitTestable(), findsOneWidget);
      expect(scannerCalls, 0);

      await services.session.signOut();
      await tester.pumpAndSettle();
      expect(find.text('Signed out'), findsOneWidget);
      expect(find.text('Add folder'), findsNothing);
    },
  );

  testNavigation(
    'Search uses the empty preview pane for iPad tracker columns',
    (tester) async {
      for (var id = 1; id <= 7; id++) {
        archive.savedViews.add({
          'id': id,
          'name': 'Statements $id',
          'filter_json':
              '{"coverage":{"from":"2025-01","to":"2025-12","basis":"issued"}}',
          'display': 'list',
          'position': id,
          'created_at': 1770000000,
          'updated_at': 1770000000,
        });
      }
      await showShell(tester, size: const Size(834, 1194));
      await tester.tap(find.text('Search').last);
      await tester.pumpAndSettle();
      Offset tracker(int id) => tester.getTopLeft(find.text('Statements $id'));
      expect(tracker(1).dy, tracker(2).dy);
      expect(tracker(3).dy, greaterThan(tracker(1).dy));
      expect(find.text('Statements 5'), findsNothing);
      await tester.binding.setSurfaceSize(const Size(1194, 834));
      await tester.pumpAndSettle();
      expect(tracker(1).dy, tracker(3).dy);
      expect(tracker(6).dy, greaterThan(tracker(3).dy));
      await tester.tap(find.text('Show all 7 views'));
      await tester.pumpAndSettle();
      expect(find.text('Statements 7'), findsOneWidget);
      await tester.tap(find.byTooltip('Actions for Statements 1'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Open documents'));
      await tester.pumpAndSettle();
      expect(find.text('Select a document'), findsOneWidget);
      expect(find.text('Receipt 001').hitTestable(), findsOneWidget);
    },
  );

  testNavigation('More uses the full iPad workspace and two-column cards', (
    tester,
  ) async {
    await showShell(tester, size: const Size(1024, 1366));
    await tester.tap(find.text('More').last);
    await tester.pumpAndSettle();

    expect(find.byType(MoreScreen), findsOneWidget);
    expect(find.text('Select a document'), findsNothing);
    expect(tester.getSize(find.byType(MoreScreen)).width, closeTo(936, 0.1));
    expect(
      tester.getTopLeft(find.text('Appearance')).dx,
      greaterThan(tester.getTopLeft(find.text('Trash')).dx),
    );
    expect(
      tester.getTopLeft(find.text('Appearance')).dy,
      lessThan(tester.getTopLeft(find.text('Trash')).dy),
    );
  });

  testNavigation('More remains usable on a narrow screen at large text', (
    tester,
  ) async {
    await showShell(tester, textScale: 2.0);
    await tester.tap(find.text('More').last);
    await tester.pumpAndSettle();
    final scrollable = find.descendant(
      of: find.byType(MoreScreen),
      matching: find.byType(Scrollable),
    );
    await tester.scrollUntilVisible(
      find.text('Sign out'),
      200,
      scrollable: scrollable,
    );

    expect(find.text('Sign out').hitTestable(), findsOneWidget);
  });

  testNavigation('iOS left-edge back preserves the filtered document archive', (
    tester,
  ) async {
    await showShell(tester, platform: TargetPlatform.iOS);
    await tester.tap(find.text('Documents').last);
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Open JD Index'));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('Utilities'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Utilities'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Sort documents'));
    await tester.pumpAndSettle();
    await tester.tap(
      find.widgetWithText(CheckedPopupMenuItem<String>, 'Title A–Z'),
    );
    await tester.pumpAndSettle();
    await _scrollTo(tester, DocumentsScreen, 'Receipt 035');
    final offset = _listOffset(tester, DocumentsScreen);
    final rowPosition = tester.getTopLeft(find.text('Receipt 035'));
    final requestsBefore = archive.listRequests.length;

    await tester.tap(find.text('Receipt 035'));
    await tester.pumpAndSettle();
    expect(find.byType(DocumentDetailScreen), findsOneWidget);

    await tester.dragFrom(const Offset(195, 420), const Offset(180, 0));
    await tester.pumpAndSettle();
    expect(find.byType(DocumentDetailScreen), findsOneWidget);

    await tester.dragFrom(const Offset(5, 420), const Offset(370, 0));
    await tester.pumpAndSettle();
    expect(find.byType(DocumentDetailScreen), findsNothing);
    expect(find.text('Receipt 035').hitTestable(), findsOneWidget);
    expect(_listOffset(tester, DocumentsScreen), closeTo(offset, 0.1));
    expect(tester.getTopLeft(find.text('Receipt 035')), rowPosition);
    expect(find.text('31 Utilities'), findsOneWidget);
    expect(archive.listRequests, hasLength(requestsBefore));
    expect(
      tester
          .widget<PopupMenuButton<String>>(find.byType(PopupMenuButton<String>))
          .initialValue,
      'title',
    );
  });

  for (final platform in [TargetPlatform.android, TargetPlatform.iOS]) {
    for (final textScale in [1.0, 2.0]) {
      testNavigation(
        'back preserves paged documents, category and sort on $platform at $textScale text',
        (tester) async {
          await showShell(tester, platform: platform, textScale: textScale);
          await tester.tap(find.text('Documents').last);
          await tester.pumpAndSettle();
          await tester.tap(find.byTooltip('Open JD Index'));
          await tester.pumpAndSettle();
          await tester.ensureVisible(find.text('Utilities'));
          await tester.pumpAndSettle();
          await tester.tap(find.text('Utilities'));
          await tester.pumpAndSettle();
          await tester.tap(find.byTooltip('Sort documents'));
          await tester.pumpAndSettle();
          await tester.tap(
            find.widgetWithText(CheckedPopupMenuItem<String>, 'Title A–Z'),
          );
          await tester.pumpAndSettle();
          await _scrollTo(tester, DocumentsScreen, 'Receipt 035');
          expect(archive.listRequests.last.url.queryParameters, {
            'page': '2',
            'page_size': '30',
            'ordering': 'title',
            'jd_category_id': '31',
          });
          final offset = _listOffset(tester, DocumentsScreen);
          final rowPosition = tester.getTopLeft(find.text('Receipt 035'));
          final requestsBefore = archive.listRequests.length;
          expect(offset, greaterThan(0));

          for (final systemBack in [false, true]) {
            await tester.tap(find.text('Receipt 035'));
            await tester.pumpAndSettle();
            expect(find.byType(DocumentDetailScreen), findsOneWidget);
            if (systemBack) {
              await tester.binding.handlePopRoute();
            } else {
              await tester.pageBack();
            }
            await tester.pumpAndSettle();

            expect(find.text('Receipt 035').hitTestable(), findsOneWidget);
            expect(_listOffset(tester, DocumentsScreen), closeTo(offset, 0.1));
            expect(tester.getTopLeft(find.text('Receipt 035')), rowPosition);
            expect(find.text('31 Utilities'), findsOneWidget);
            expect(archive.listRequests, hasLength(requestsBefore));
            expect(
              tester
                  .widget<PopupMenuButton<String>>(
                    find.byType(PopupMenuButton<String>),
                  )
                  .initialValue,
              'title',
            );
          }
          await _scrollTo(tester, DocumentsScreen, 'Receipt 063');
          expect(archive.listRequests.last.url.queryParameters['page'], '3');
          expect(tester.takeException(), isNull);
        },
      );
    }
  }

  testNavigation('back preserves the paged Inbox', (tester) async {
    await showShell(tester);
    await _scrollTo(tester, InboxScreen, 'Receipt 100');
    final offset = _listOffset(tester, InboxScreen);
    final requestsBefore = archive.listRequests.length;
    await tester.tap(find.text('Receipt 100'));
    await tester.pumpAndSettle();
    await tester.pageBack();
    await tester.pumpAndSettle();

    expect(find.text('Receipt 100').hitTestable(), findsOneWidget);
    expect(_listOffset(tester, InboxScreen), closeTo(offset, 0.1));
    expect(archive.listRequests, hasLength(requestsBefore));
  });

  testNavigation(
    'More changes both document views without refetching or losing browsing state',
    (tester) async {
      await showShell(tester);
      await _scrollTo(tester, InboxScreen, 'Receipt 100');
      final inboxOffset = _listOffset(tester, InboxScreen);
      await tester.tap(find.text('Documents').last);
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Open JD Index'));
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.text('Utilities'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Utilities'));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Sort documents'));
      await tester.pumpAndSettle();
      await tester.tap(
        find.widgetWithText(CheckedPopupMenuItem<String>, 'Title A–Z'),
      );
      await tester.pumpAndSettle();
      await _scrollTo(tester, DocumentsScreen, 'Receipt 035');
      final documentsOffset = _listOffset(tester, DocumentsScreen);
      final requestsBefore = archive.listRequests.length;
      for (final entry in {
        'Compact': DocumentListMode.compact,
        'Detailed': DocumentListMode.detailed,
        'Standard': DocumentListMode.standard,
      }.entries) {
        await tester.tap(find.text('More').last);
        await tester.pumpAndSettle();
        await tester.tap(find.text('Document view'));
        await tester.pumpAndSettle();
        await tester.tap(find.text(entry.key).last);
        await tester.pumpAndSettle();
        expect(services.settings.documentListMode, entry.value);
        await tester.tap(find.text('Documents').last);
        await tester.pumpAndSettle();
        expect(
          _listOffset(tester, DocumentsScreen),
          closeTo(documentsOffset, 0.1),
        );
        expect(find.text('31 Utilities'), findsOneWidget);
        await tester.tap(find.text('Inbox').last);
        await tester.pumpAndSettle();
        expect(_listOffset(tester, InboxScreen), closeTo(inboxOffset, 0.1));
        expect(archive.listRequests, hasLength(requestsBefore));
      }
      await tester.tap(find.text('Receipt 100'));
      await tester.pumpAndSettle();
      await tester.pageBack();
      await tester.pumpAndSettle();
      expect(_listOffset(tester, InboxScreen), closeTo(inboxOffset, 0.1));
    },
  );

  testNavigation(
    'detail retry and a refused edit preserve the list on return',
    (tester) async {
      await showShell(tester);
      await tester.tap(find.text('Documents').last);
      await tester.pumpAndSettle();
      await _scrollTo(tester, DocumentsScreen, 'Receipt 035');
      final offset = _listOffset(tester, DocumentsScreen);
      final requestsBefore = archive.listRequests.length;
      archive.failDetail = true;
      await tester.tap(find.text('Receipt 035'));
      await tester.pumpAndSettle();
      expect(find.text('Retry'), findsOneWidget);
      archive.failDetail = false;
      await tester.tap(find.text('Retry'));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Edit document'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextFormField).first, 'Refused title');
      archive.refuseEdit = true;
      await tester.pump();
      await tester.tap(find.text('Save changes'));
      await tester.pumpAndSettle();
      expect(find.text('This edit is not allowed.'), findsOneWidget);
      await tester.pageBack();
      await tester.pumpAndSettle();
      await tester.pageBack();
      await tester.pumpAndSettle();

      expect(find.text('Receipt 035').hitTestable(), findsOneWidget);
      expect(_listOffset(tester, DocumentsScreen), closeTo(offset, 0.1));
      expect(archive.listRequests, hasLength(requestsBefore));
    },
  );

  testNavigation('a successful edit refreshes the archive on return', (
    tester,
  ) async {
    await showShell(tester);
    await tester.tap(find.text('Documents').last);
    await tester.pumpAndSettle();
    final requestsBefore = archive.listRequests.length;
    await tester.tap(find.text('Receipt 001'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Edit document'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextFormField).first, 'Renamed receipt');
    await tester.pump();
    await tester.tap(find.text('Save changes'));
    await tester.pumpAndSettle();
    await tester.pageBack();
    await tester.pumpAndSettle();

    expect(find.text('Renamed receipt'), findsOneWidget);
    expect(find.text('Receipt 001'), findsNothing);
    expect(archive.listRequests.length, greaterThan(requestsBefore));
  });

  testNavigation(
    'next and previous use loaded Inbox order and Back returns once',
    (tester) async {
      await showShell(tester);
      await tester.tap(find.text('Receipt 066'));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Next document'));
      await tester.pumpAndSettle();
      expect(
        tester
            .widget<DocumentDetailScreen>(find.byType(DocumentDetailScreen))
            .documentId,
        67,
      );
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
      await tester.pumpAndSettle();
      expect(
        tester
            .widget<DocumentDetailScreen>(find.byType(DocumentDetailScreen))
            .documentId,
        66,
      );
      await tester.pageBack();
      await tester.pumpAndSettle();
      expect(find.byType(DocumentDetailScreen), findsNothing);
      expect(find.text('Receipt 066'), findsOneWidget);
    },
  );

  testNavigation('iOS document preview opens and preserves filing', (
    tester,
  ) async {
    await showShell(tester, platform: TargetPlatform.iOS);

    Future<void> openPreview(String title) async {
      final gesture = await tester.startGesture(
        tester.getCenter(find.text(title)),
      );
      await tester.pumpAndSettle();
      await gesture.up();
      await tester.pumpAndSettle();
    }

    await openPreview('Receipt 066');
    await tester.tap(
      find.widgetWithText(CupertinoContextMenuAction, 'File under…'),
    );
    await tester.pumpAndSettle();
    expect(find.byType(CupertinoContextMenuAction), findsNothing);
    expect(find.text('Utilities'), findsOneWidget);
    await tester.tap(find.text('Utilities'));
    await tester.pumpAndSettle();
    expect(find.text('Receipt 066'), findsNothing);

    await openPreview('Receipt 067');
    await tester.tap(find.widgetWithText(CupertinoContextMenuAction, 'Open'));
    await tester.pumpAndSettle();
    expect(find.byType(CupertinoContextMenuAction), findsNothing);
    expect(find.byType(DocumentDetailScreen), findsOneWidget);
    expect(
      tester
          .widget<DocumentDetailScreen>(find.byType(DocumentDetailScreen))
          .documentId,
      67,
    );
  });

  testNavigation('filing Undo sits immediately above the phone dock', (
    tester,
  ) async {
    await showShell(tester);
    await tester.drag(find.text('Receipt 066'), const Offset(500, 0));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Utilities'));
    await tester.pumpAndSettle();
    final undo = tester.getCenter(find.text('Undo'));
    final dock = tester.getTopLeft(find.byType(ScanDockButton));
    expect(undo.dy, inInclusiveRange(dock.dy - 115, dock.dy));
    await tester.tap(find.text('Undo'));
    await tester.pumpAndSettle();
    expect(find.text('Receipt 066'), findsOneWidget);
  });

  testNavigation('filing from detail refreshes the Inbox', (tester) async {
    await showShell(tester);
    await tester.tap(find.text('Receipt 066'));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('File under…'));
    await tester.tap(find.text('File under…'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Utilities'));
    await tester.pumpAndSettle();
    await tester.pageBack();
    await tester.pumpAndSettle();

    expect(find.text('Receipt 066'), findsNothing);
    expect(find.text('Receipt 067'), findsOneWidget);
  });

  testNavigation('Trash Undo expires without restoring the document', (
    tester,
  ) async {
    await showShell(tester, platform: TargetPlatform.iOS);
    await tester.tap(find.text('Receipt 066'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Move to Trash'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(FilledButton, 'Move to Trash'));
    await tester.pumpAndSettle();
    await tester.pump(const Duration(seconds: 4));
    expect(find.text('Undo').hitTestable(), findsOneWidget);
    expect(
      tester.getBottomLeft(find.byType(SnackBarAction)).dy,
      lessThan(tester.getTopLeft(find.byType(ScanDockButton)).dy),
    );
    await tester.pump(const Duration(seconds: 1));
    await tester.pumpAndSettle();
    expect(find.byType(SnackBar), findsNothing);
    expect(archive.trashed, {66});
  });

  testNavigation('a second swipe replaces Undo and resets its timeout', (
    tester,
  ) async {
    await showShell(tester, platform: TargetPlatform.iOS);
    for (final title in ['Receipt 066', 'Receipt 067']) {
      await tester.drag(find.text(title), const Offset(-500, 0));
      await tester.pumpAndSettle();
      await tester.pump(const Duration(seconds: 3));
    }
    await tester.tap(find.text('Undo'));
    await tester.pumpAndSettle();
    expect(archive.trashed, {66});
    expect(find.text('Receipt 067'), findsOneWidget);
    expect(find.byType(SnackBar), findsNothing);
  });

  testNavigation('accessible Undo allows more time at large text sizes', (
    tester,
  ) async {
    tester.binding.platformDispatcher.accessibilityFeaturesTestValue =
        const FakeAccessibilityFeatures(accessibleNavigation: true);
    addTearDown(
      tester.binding.platformDispatcher.clearAccessibilityFeaturesTestValue,
    );
    await showShell(tester, platform: TargetPlatform.iOS, textScale: 2);
    await tester.drag(find.text('Receipt 066'), const Offset(-500, 0));
    await tester.pumpAndSettle();
    await tester.pump(const Duration(seconds: 6));
    await tester.tap(find.text('Undo'));
    await tester.pumpAndSettle();
    expect(archive.trashed, isEmpty);
    expect(find.text('Receipt 066'), findsOneWidget);
  });

  testNavigation('Trash and Undo refresh the archive', (tester) async {
    await showShell(tester);
    await tester.tap(find.text('Documents').last);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Receipt 001'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Move to Trash'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(FilledButton, 'Move to Trash'));
    await tester.pumpAndSettle();

    expect(find.byType(DocumentDetailScreen), findsNothing);
    expect(find.text('Receipt 001'), findsNothing);

    await tester.tap(find.text('Undo'));
    await tester.pumpAndSettle();
    expect(find.text('Receipt 001'), findsOneWidget);
  });

  testNavigation('a late Undo cannot refresh a signed-out archive', (
    tester,
  ) async {
    await showShell(tester);
    await tester.tap(find.text('Documents').last);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Receipt 001'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Move to Trash'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(FilledButton, 'Move to Trash'));
    await tester.pumpAndSettle();

    final pending = Completer<http.Response>();
    archive.pendingRestore = pending;
    await tester.tap(find.text('Undo'));
    await tester.pump();
    final requestsBefore = archive.listRequests.length;
    await services.session.signOut();
    await tester.pumpAndSettle();
    pending.complete(_json({'id': 1, 'affected': 1}));
    await tester.pumpAndSettle();

    expect(find.text('Signed out'), findsOneWidget);
    expect(find.byType(DocumentsScreen), findsNothing);
    expect(archive.listRequests, hasLength(requestsBefore));
    expect(tester.takeException(), isNull);
  });

  testNavigation('a late detail response cannot restore a signed-out list', (
    tester,
  ) async {
    await showShell(tester);
    await tester.tap(find.text('Documents').last);
    await tester.pumpAndSettle();
    await _scrollTo(tester, DocumentsScreen, 'Receipt 035');
    final requestsBefore = archive.listRequests.length;
    final pending = Completer<http.Response>();
    archive.pendingDetail = pending;
    await tester.tap(find.text('Receipt 035'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));

    await services.session.signOut();
    await tester.pumpAndSettle();
    pending.complete(_json(archive.document(35)));
    await tester.pumpAndSettle();

    expect(find.text('Signed out'), findsOneWidget);
    expect(find.text('Receipt 035'), findsNothing);
    expect(find.byType(DocumentsScreen), findsNothing);
    expect(archive.listRequests, hasLength(requestsBefore));
    expect(tester.takeException(), isNull);
  });
}

Future<void> _pumpQueueWork(WidgetTester tester) async {
  for (var i = 0; i < 20; i++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 10)),
    );
    await tester.pump(const Duration(milliseconds: 20));
  }
}

Future<void> _scrollTo(WidgetTester tester, Type screen, String title) async {
  await tester.scrollUntilVisible(
    find.text(title),
    500,
    scrollable: find.descendant(
      of: find.byType(screen),
      matching: find.byWidgetPredicate(
        (widget) =>
            widget is Scrollable &&
            (widget.axisDirection == AxisDirection.down ||
                widget.axisDirection == AxisDirection.up),
      ),
    ),
    maxScrolls: 60,
  );
  await tester.pumpAndSettle();
}

double _listOffset(WidgetTester tester, Type screen) => tester
    .widget<ListView>(
      find.descendant(of: find.byType(screen), matching: find.byType(ListView)),
    )
    .controller!
    .offset;

final class _Archive {
  final requests = <http.Request>[];
  final documents = <Map<String, Object?>>[
    for (var id = 1; id <= 130; id++)
      {
        'id': id,
        'title': 'Receipt ${id.toString().padLeft(3, '0')}',
        'mime_type': 'application/pdf',
        'original_size': 1200,
        'created_at': 1770000000,
        'updated_at': 1770000000,
        'jd_category_id': id <= 65 ? 31 : 49,
        'sensitivity': 'restricted',
        'tags': <String>[],
        'correspondents': <String>[],
      },
  ];
  final trashed = <int>{};
  bool failDetail = false;
  bool networkUnavailable = false;
  bool revoked = false;
  bool refuseEdit = false;
  String? uploadDigest;
  int? uploadSize;
  Completer<http.Response>? pendingDetail;
  Completer<http.Response>? pendingInbox;
  int inboxFailures = 0;
  Completer<http.Response>? pendingRestore;
  List<Map<String, Object?>> splitResults = [];
  bool failSplit = false;
  Completer<http.Response>? pendingSplit;

  final savedViews = <Map<String, Object?>>[];
  List<http.Request> get listRequests => requests
      .where((request) => request.url.path == '/api/documents/')
      .toList();

  Map<String, Object?> document(int id) => {
    ...jsonDecode(
      File('test/fixtures/api/v1/document-detail.json').readAsStringSync(),
    ) as Map<String, dynamic>,
    ...documents.singleWhere((document) => document['id'] == id),
  };

  Future<http.Response> handle(http.Request request) async {
    requests.add(request);
    final path = request.url.path;
    if (networkUnavailable &&
        (path == '/api/handshake' || path == '/api/whoami')) {
      throw const SocketException('offline');
    }
    if (path == '/api/documents/' && request.method == 'POST') {
      return http.Response(
        jsonEncode({
          'id': 93,
          'sha256': uploadDigest,
          'size': uploadSize,
          'mime_type': 'application/pdf',
          'title': 'Camera scan',
          'deduplicated': true,
        }),
        200,
        headers: {
          'content-type': 'application/json',
          'location': '/api/documents/93',
        },
      );
    }
    if (path.startsWith('/api/saved_views/') && path.endsWith('/coverage')) {
      return _json({'months': List.filled(12, 1), 'unknown': 0});
    }
    switch (path) {
      case '/api/handshake':
        return _fixture('handshake.json');
      case '/api/whoami':
        if (revoked) return http.Response('{}', 401);
        return _fixture('whoami.json');
      case '/api/jd/categories/':
        return _fixture('jd-categories.json');
      case '/api/saved_views/':
        return _json({
          'count': savedViews.length,
          'next': null,
          'previous': null,
          'results': savedViews,
        });
      case '/api/documents/':
        final query = request.url.queryParameters;
        if (query.containsKey('split_origin_id')) {
          if (pendingSplit != null) return pendingSplit!.future;
          if (failSplit) {
            return http.Response(
              jsonEncode({'message': 'Split lookup unavailable.'}),
              503,
              headers: {
                'content-type': 'application/json',
                'x-request-id': 'split-request',
              },
            );
          }
          return _json({'count': splitResults.length, 'results': splitResults});
        }
        final category = int.tryParse(query['jd_category_id'] ?? '');
        if (category == 49) {
          final pending = pendingInbox;
          if (pending != null) return pending.future;
          if (inboxFailures > 0) {
            inboxFailures--;
            return http.Response(
              '{"code":"unavailable","message":"Inbox unavailable."}',
              503,
              headers: {'content-type': 'application/json'},
            );
          }
        }
        final page = int.parse(query['page']!);
        final pageSize = int.parse(query['page_size']!);
        final results = documents
            .where(
              (document) =>
                  !trashed.contains(document['id']) &&
                  (category == null || document['jd_category_id'] == category),
            )
            .toList();
        return _json({
          'count': results.length,
          'next': page * pageSize < results.length
              ? '/api/documents/?page=${page + 1}'
              : null,
          'results': results
              .skip((page - 1) * pageSize)
              .take(pageSize)
              .toList(),
        });
    }
    final match = RegExp(r'^/api/documents/(\d+)(/restore)?$').firstMatch(path);
    if (match == null) return http.Response('', 404);
    final id = int.parse(match.group(1)!);
    if (match.group(2) != null) {
      if (pendingRestore != null) return pendingRestore!.future;
      return _json({'id': id, 'affected': trashed.remove(id) ? 1 : 0});
    }
    if (request.method == 'DELETE') {
      trashed.add(id);
      return http.Response('', 204);
    }
    if (request.method == 'PATCH') {
      if (refuseEdit) {
        return _json({'message': 'This edit is not allowed.'}, status: 409);
      }
      documents
          .singleWhere((document) => document['id'] == id)
          .addAll(jsonDecode(request.body) as Map<String, dynamic>);
      return _json({'id': id});
    }
    if (pendingDetail != null) return pendingDetail!.future;
    if (failDetail) return _json({'message': 'Try later.'}, status: 503);
    return _json(document(id));
  }
}

http.Response _fixture(String name) => http.Response(
  File('test/fixtures/api/v1/$name').readAsStringSync(),
  200,
  headers: {'content-type': 'application/json'},
);

http.Response _json(Object body, {int status = 200}) => http.Response(
  jsonEncode(body),
  status,
  headers: {'content-type': 'application/json'},
);

final class _ShareExtension extends ShareBridge {
  String account = '';
  SharedBatch? batch;

  @override
  Future<void> setAccount(AccountIdentity? identity) async {
    account = identity == null ? '' : shareAccountKey(identity);
  }

  @override
  Future<List<SharedBatch>> pending() async => [?batch];

  @override
  Future<void> discard(String batchId) async {
    if (batch?.id == batchId) batch = null;
  }
}

final class _MemoryVault implements CredentialVault {
  StoredCredentials? credentials;
  @override
  Future<void> clear() async => credentials = null;
  @override
  Future<StoredCredentials?> read() async => credentials;
  @override
  Future<void> save(StoredCredentials value) async => credentials = value;
}

final class _NoopProtection implements StorageProtection, StorageCapacity {
  const _NoopProtection();

  @override
  Future<int> availableBytes(String path) async => 1 << 60;

  @override
  Future<void> protectDirectory(String path) async {}
}

final class _MutableNetwork implements NetworkMonitor {
  bool online = false;
  @override
  Stream<bool> get changes => const Stream.empty();

  @override
  Future<bool> isOnline() async => online;
}

final class _OnlineNetwork implements NetworkMonitor {
  @override
  Stream<bool> get changes => const Stream.empty();

  @override
  Future<bool> isOnline() async => true;
}
