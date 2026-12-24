import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:suchi_companion/api/suchi_client.dart';
import 'package:suchi_companion/auth/account_identity.dart';
import 'package:suchi_companion/folders/folder_bridge.dart';
import 'package:suchi_companion/folders/folder_import_controller.dart';
import 'package:suchi_companion/folders/folders_screen.dart';
import 'package:suchi_companion/l10n/l10n.dart';
import 'package:suchi_companion/theme/suchi_theme.dart';
import 'package:suchi_companion/scan/scan_database.dart';
import 'package:suchi_companion/scan/scan_queue_store.dart';

import '../support/mobile_app_harness.dart';

const _token =
    'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa';
final _origin = Uri.parse('https://suchi.example.com');
final _identity = AccountIdentity(origin: _origin, userId: 1, systemId: 1);

String _digest(List<int> bytes) => sha256.convert(bytes).toString();

Future<String?> _english(LocalizedMessage? message) async =>
    message?.call(await AppLocalizations.delegate.load(const Locale('en')));

final class _FakeFolder implements FolderSource {
  _FakeFolder(this.root);

  final Directory root;
  final files = <String, List<int>>{};
  final forgotten = <String>[];
  final hashed = <String>[];
  final changing = <String>{};
  int picks = 0;
  String displayName = 'Docs';
  int copies = 0;
  int listings = 0;
  FolderFailure? listFailure;
  bool truncated = false;
  final cloud = <String>[];
  Future<void> Function()? onCopy;

  @override
  Future<PickedFolder?> pick() async {
    picks++;
    return PickedFolder(platformRef: 'tree://docs', displayName: displayName);
  }

  @override
  Future<FolderListing> list(String platformRef, Set<String> extensions) async {
    listings++;
    if (listFailure case final failure?) throw failure;
    return FolderListing(
      entries: [
        for (final entry in files.entries)
          FolderEntry(
            entryRef: entry.key,
            relativePath: entry.key,
            size: entry.value.length,
            mtimeMs: 1770000000000,
          ),
      ],
      skipped: const FolderSkipped(hidden: 1, unsupported: 2),
      truncated: truncated,
      unavailablePaths: cloud,
    );
  }

  @override
  Future<({String sha256, int size})> hash(
    String platformRef,
    String entryRef,
  ) async {
    hashed.add(entryRef);
    if (changing.contains(entryRef)) {
      throw const FolderFailure(
        code: 'entry_changed',
        message: 'The file changed while it was read.',
        retryable: true,
      );
    }
    final bytes = files[entryRef]!;
    return (sha256: _digest(bytes), size: bytes.length);
  }

  @override
  Future<FolderFileCopy> copy(String platformRef, String entryRef) async {
    await onCopy?.call();
    final bytes = files[entryRef]!;
    final file = File('${root.path}/copy-${copies++}');
    await file.writeAsBytes(bytes, flush: true);
    return FolderFileCopy(
      path: file.path,
      sha256: _digest(bytes),
      size: bytes.length,
    );
  }

  @override
  Future<void> discard(String path) async {
    final file = File(path);
    if (await file.exists()) await file.delete();
  }

  @override
  Future<void> forget(String platformRef) async => forgotten.add(platformRef);
}

void main() {
  late Directory temporary;
  late ScanDatabase database;
  late ScanQueueStore queue;
  late _FakeFolder folder;
  late Set<String> serverKnown;
  late List<List<Map<String, dynamic>>> reports;
  late bool rejectReport;
  late List<String> contracts;
  late FolderImportController controller;
  AccountIdentity? identity;
  late List<bool> scheduled;
  late SuchiClient client;
  bool permitted = true;

  FolderImportController newController() => FolderImportController(
    source: folder,
    queue: queue,
    currentClient: () => client,
    currentIdentity: () => identity,
    onUnauthorized: (_) async {},
    scheduleWatch: (enabled) async => scheduled.add(enabled),
    hasPermit: (_) async => permitted,
  );

  setUp(() async {
    temporary = await Directory.systemTemp.createTemp('suchi-folder-test-');
    database = ScanDatabase(NativeDatabase.memory());
    queue = await ScanQueueStore.open(
      database: database,
      root: Directory('${temporary.path}/queue')..createSync(),
      storageProtection: const TestStorageProtection(),
      storageCapacity: const TestStorageProtection(),
    );
    folder = _FakeFolder(temporary);
    serverKnown = {};
    reports = [];
    rejectReport = false;
    contracts = ['suchi-companion-v1', 'suchi-companion-folder-import-v1'];
    identity = _identity;
    permitted = true;
    scheduled = [];
    client = SuchiClient(
      origin: _origin,
      token: _token,
      httpClient: MockClient((request) async {
        switch (request.url.path) {
          case '/api/handshake':
            return http.Response(
              jsonEncode({
                'product': 'suchi',
                'mobile_contracts': contracts,
                'upload_formats': {
                  '.pdf': 'application/pdf',
                  '.txt': 'text/plain',
                },
              }),
              200,
              headers: {'content-type': 'application/json'},
            );
          case '/api/documents/hash-lookup':
            final asked = (jsonDecode(request.body)['sha256'] as List)
                .cast<String>();
            return http.Response(
              jsonEncode({'known': asked.where(serverKnown.contains).toList()}),
              200,
              headers: {'content-type': 'application/json'},
            );
          case '/api/device-folders':
            final body = jsonDecode(utf8.decode(request.bodyBytes)) as Map;
            reports.add((body['folders'] as List).cast<Map<String, dynamic>>());
            if (rejectReport) {
              return http.Response(
                '{"code":"bad_folders"}',
                400,
                headers: {'content-type': 'application/json'},
              );
            }
            return http.Response('', 204);
        }
        return http.Response('not found', 404);
      }),
    );
    controller = newController();
  });

  tearDown(() async {
    controller.dispose();
    await queue.close();
    await database.close();
    if (await temporary.exists()) await temporary.delete(recursive: true);
  });

  Future<void> seedFolders(
    int count, {
    List<String> names = const [],
    List<int?> scanTimes = const [],
  }) => database.transaction(() async {
    for (var i = 0; i < count; i++) {
      final saved = ImportFolder(
        id: '00000000-0000-4000-8000-${i.toString().padLeft(12, '0')}',
        displayName: i < names.length ? names[i] : 'Folder $i',
        platformRef: 'tree://private/$i',
        identity: _identity,
        createdAtMs: i,
        lastScanAtMs: i < scanTimes.length ? scanTimes[i] : null,
      );
      await database.setSetting(
        '${FolderImportController.settingPrefix}${saved.id}',
        jsonEncode(saved.toJson()),
      );
    }
  });

  Future<void> watch() async {
    await controller.addFolder();
    await controller.setAutoImport(controller.folders.single, true);
  }

  Future<void> review() async {
    await watch();
    await controller.rescan(controller.folders.single);
  }

  test('reports safe labels without changing new or stored folders', () async {
    final exact = '${'界' * 83}é\u{1D11E}';
    final prefix = '界' * 84;
    final names = [
      'Taxes  2026',
      '\u00a0 Receipts\u007f\u009fJuly\u3000',
      '\u0000 \n\t',
      exact,
      '$prefix\u{1D11E}tail',
      '$prefix  界',
      'a' * 256,
    ];
    await seedFolders(
      names.length,
      names: names,
      scanTimes: [1770000000123, 999],
    );
    folder.displayName = ' \tBooks\n2026 ';
    await controller.addFolder();

    final report = reports.single;
    expect(report.map((row) => row['name']), [
      'Taxes  2026',
      'Receipts July',
      'Folder',
      exact,
      prefix,
      prefix,
      'a' * 255,
      'Books 2026',
    ]);
    expect(report.first, {
      'id': controller.folders.first.id,
      'name': 'Taxes  2026',
      'last_scan_at': 1770000000,
    });
    expect(report[1]['last_scan_at'], isNull);
    expect(report.last, {
      'id': controller.folders.last.id,
      'name': 'Books 2026',
      'last_scan_at': null,
    });
    await controller.load();
    expect(controller.folders.map((f) => f.displayName), [
      ...names,
      folder.displayName,
    ]);
    expect(folder.forgotten, isEmpty);
  });

  test(
    'the 50th folder fits but a second tap cannot open another picker',
    () async {
      await seedFolders(49);
      await Future.wait([controller.addFolder(), controller.addFolder()]);
      expect(folder.picks, 1);
      expect(reports.single, hasLength(50));
      expect(controller.reportError, isNull);

      controller.dispose();
      controller = newController();
      await controller.addFolder();
      expect(folder.picks, 1);
      expect(controller.atFolderLimit, isTrue);
      expect(controller.folders, hasLength(50));
      expect(reports, hasLength(1));

      await controller.removeFolder(controller.folders.first);
      expect(controller.atFolderLimit, isFalse);
      expect(reports.last, hasLength(49));
      await controller.addFolder();
      expect(folder.picks, 2);
      expect(reports.last, hasLength(50));
    },
  );

  test(
    'an over-limit list stays local until the full list fits again',
    () async {
      await seedFolders(52);
      await controller.addFolder();
      expect(folder.picks, 0);
      expect(await _english(controller.reportError), contains('50'));
      expect(controller.folders, hasLength(52));

      final original = controller.folders;
      await controller.removeFolder(original.first);
      expect(controller.folders, hasLength(51));
      expect(await _english(controller.reportError), contains('50'));
      expect(reports, isEmpty);

      await controller.removeFolder(original.last);
      expect(controller.reportError, isNull);
      expect(folder.forgotten, ['tree://private/0', 'tree://private/51']);
      await controller.load();
      final remaining = original.skip(1).take(50).map((f) => f.id);
      expect(controller.folders.map((f) => f.id), remaining);
      expect(reports.single.map((row) => row['id']), remaining);
    },
  );

  test('the folder cap and replacement report are account-specific', () async {
    await seedFolders(51);
    await controller.load();
    expect(controller.reportError, isNotNull);
    controller.concealForIdentityTransition();
    identity = AccountIdentity(origin: _origin, userId: 2, systemId: 1);
    await controller.addFolder();
    expect(controller.reportError, isNull);
    expect(reports.single.single['id'], controller.folders.single.id);

    identity = _identity;
    await controller.load();
    expect(controller.folders, hasLength(51));
  });

  test(
    'a rejected report warns without cancelling review or removal',
    () async {
      rejectReport = true;
      await review();
      expect(controller.preview, isNotNull);
      expect(await _english(controller.reportError), contains('rejected'));
      expect(controller.folders.single.autoImport, isTrue);

      rejectReport = false;
      await controller.removeFolder(controller.folders.single);
      expect(reports.last, isEmpty);
      expect(controller.reportError, isNull);
      expect(controller.preview, isNull);
      expect(controller.folders, isEmpty);
    },
  );

  test(
    'adding and restoring a disabled folder never reads its contents',
    () async {
      folder.files['private.txt'] = [1];
      await controller.addFolder();
      controller.dispose();
      controller = newController();
      await controller.checkWatchedFolders(restore: true);
      final saved = controller.folders.single;
      await controller.rescan(saved);
      expect(saved.autoImport, isFalse);
      expect(saved.lastScanAtMs, isNull);
      expect(controller.preview, isNull);
      expect(folder.listings, 0);
      expect(folder.hashed, isEmpty);
      expect(scheduled, isEmpty);
      expect(await queue.allUploads(), isEmpty);
    },
  );

  test(
    'previews only files the archive does not have, then stages them',
    () async {
      folder.files['bill.pdf'] = utf8.encode('%PDF-1.4 bill');
      folder.files['notes.txt'] = utf8.encode('notes');
      folder.files['copy/bill.pdf'] = utf8.encode('%PDF-1.4 bill');
      folder.files['old.txt'] = utf8.encode('already filed');
      serverKnown.add(_digest(utf8.encode('already filed')));

      await review();

      final preview = controller.preview!;
      expect(controller.phase, FolderImportPhase.preview);
      expect(preview.newFiles.map((file) => file.entry.relativePath), [
        'bill.pdf',
        'notes.txt',
      ]);
      expect(preview.alreadyInArchive, 2);
      expect(preview.skipped.total, 3);
      expect(controller.folders.single.displayName, 'Docs');
      expect(reports.last, hasLength(1));

      await controller.importPreview();

      final uploads = await queue.allUploads();
      expect(uploads.map((upload) => upload.filename), [
        'bill.pdf',
        'notes.txt',
      ]);
      expect(uploads.every((upload) => upload.source == 'folder'), isTrue);
      expect(uploads.last.mimeType, 'text/plain');
      expect(controller.folders.single.lastImported, 2);
      expect(temporary.listSync().whereType<File>(), isEmpty);
    },
  );

  test(
    'only new arrivals after consent are queued, even after restart',
    () async {
      folder.files['declined.txt'] = [1];
      await controller.addFolder();
      expect(controller.folders.single.autoImport, isFalse);
      folder.files['before.txt'] = [2];
      folder.cloud.add('old-cloud.txt');
      await controller.checkWatchedFolders();
      expect(await queue.allUploads(), isEmpty);
      await controller.setAutoImport(controller.folders.single, true);
      expect(scheduled, [true]);
      folder.hashed.clear();
      folder.cloud.clear();
      folder.files.addAll({
        'old-cloud.txt': [3],
        'new.txt': [4],
        'another/new.txt': [4],
        'archived.txt': [5],
      });
      serverKnown.add(_digest([5]));
      controller.dispose();
      controller = newController();
      await controller.checkWatchedFolders(restore: true);
      expect(controller.folders.single.autoImport, isTrue);
      expect(scheduled, [true, true]);
      expect(folder.hashed, ['new.txt', 'another/new.txt', 'archived.txt']);
      await controller.checkWatchedFolders();
      expect((await queue.allUploads()).single.filename, 'new.txt');
      expect(controller.preview, isNull);
      await controller.setAutoImport(controller.folders.single, false);
      expect(scheduled.last, isFalse);
      folder.files['later.txt'] = [6];
      await controller.checkWatchedFolders();
      expect(await queue.allUploads(), hasLength(1));
      await controller.setAutoImport(controller.folders.single, true);
      await controller.rescan(controller.folders.single);
      expect(controller.preview!.newFiles.map((f) => f.entry.relativePath), [
        'declined.txt',
        'before.txt',
        'old-cloud.txt',
        'later.txt',
      ]);
    },
  );

  test('turning off a folder cancels its pending preview', () async {
    folder.files['old.txt'] = [1];
    await review();
    expect(controller.preview!.newFiles.single.entry.relativePath, 'old.txt');
    await controller.setAutoImport(controller.folders.single, false);
    expect(controller.preview, isNull);
    await controller.importPreview();
    expect(controller.folders.single.autoImport, isFalse);
    expect(await queue.allUploads(), isEmpty);
    expect(scheduled, [true, false]);
  });

  test(
    'removing the last watched folder cancels its scheduled checks',
    () async {
      await watch();
      await controller.removeFolder(controller.folders.single);
      expect(scheduled, [true, false]);
      expect(controller.folders, isEmpty);
    },
  );

  test('cannot enable a partial baseline or upload a changed copy', () async {
    await controller.addFolder();
    folder.truncated = true;
    await controller.setAutoImport(controller.folders.single, true);
    expect(controller.folders.single.autoImport, isFalse);
    expect(scheduled, isEmpty);
    folder.truncated = false;
    await controller.setAutoImport(controller.folders.single, true);
    folder.files['new.txt'] = [1];
    folder.onCopy = () async {
      folder.files['new.txt'] = [2];
    };
    await controller.checkWatchedFolders();
    expect(await queue.allUploads(), isEmpty);
    folder.onCopy = null;
    await controller.checkWatchedFolders();
    expect((await queue.allUploads()).single.sha256, _digest([2]));
  });

  test(
    'automatic imports defer overflow without blocking the worker',
    () async {
      await watch();
      for (var i = 0; i <= FolderImportController.stagingWindow; i++) {
        folder.files['$i.txt'] = [i];
      }
      await controller.checkWatchedFolders();
      expect(
        await queue.allUploads(),
        hasLength(FolderImportController.stagingWindow),
      );
      await database
          .update(database.scanUploads)
          .write(const ScanUploadsCompanion(state: Value('filed')));
      await controller.checkWatchedFolders();
      expect(
        (await queue.allUploads()).last.filename,
        '${FolderImportController.stagingWindow}.txt',
      );
    },
  );

  test(
    'concurrent check and opt-out during copy do not stage or re-enable',
    () async {
      await watch();
      final other = newController();
      addTearDown(other.dispose);
      final copying = Completer<void>();
      final proceed = Completer<void>();
      folder.files['new.txt'] = [1];
      folder.onCopy = () {
        copying.complete();
        return proceed.future;
      };
      final checking = controller.checkWatchedFolders();
      await copying.future;
      await other.checkWatchedFolders();
      await other.setAutoImport(other.folders.single, false);
      proceed.complete();
      await checking;
      await controller.load();
      expect(controller.folders.single.autoImport, isFalse);
      expect(await queue.allUploads(), isEmpty);
      expect(temporary.listSync().whereType<File>(), isEmpty);
    },
  );

  test(
    'a revoked permit or switched account stops a copy before staging',
    () async {
      await watch();
      folder.files['new.txt'] = [1];
      folder.onCopy = () async {
        permitted = false;
      };
      await controller.checkWatchedFolders();
      expect(await queue.allUploads(), isEmpty);
      permitted = true;
      folder.onCopy = () async {
        identity = AccountIdentity(origin: _origin, userId: 2, systemId: 1);
        controller.concealForIdentityTransition();
      };
      await controller.checkWatchedFolders();
      expect(controller.folders, isEmpty);
      expect(await queue.allUploads(), isEmpty);
      expect(temporary.listSync().whereType<File>(), isEmpty);
    },
  );

  test('rescan reuses cached hashes and skips queued files', () async {
    folder.files['bill.pdf'] = utf8.encode('%PDF-1.4 bill');
    await review();
    await controller.importPreview();
    folder.hashed.clear();

    await controller.rescan(controller.folders.single);

    expect(folder.hashed, isEmpty);
    expect(controller.preview!.newFiles, isEmpty);
    expect(controller.preview!.alreadyInArchive, 1);
  });

  test('never stages more than the window of waiting folder files', () async {
    for (
      var index = 0;
      index < FolderImportController.stagingWindow + 3;
      index++
    ) {
      folder.files['file-$index.txt'] = utf8.encode('content $index');
    }
    await review();

    final importing = controller.importPreview();
    final deadline = DateTime.now().add(const Duration(seconds: 10));
    while ((await queue.allUploads()).length <
            FolderImportController.stagingWindow &&
        DateTime.now().isBefore(deadline)) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    // The window is full; staging must wait for queued files to finish.
    await Future<void>.delayed(const Duration(milliseconds: 200));
    expect(
      (await queue.allUploads()).length,
      FolderImportController.stagingWindow,
    );

    for (final upload in (await queue.allUploads()).take(3)) {
      await (database.update(database.scanUploads)
            ..where((row) => row.id.equals(upload.id)))
          .write(const ScanUploadsCompanion(state: Value('filed')));
    }
    await importing;
    expect(
      (await queue.allUploads()).length,
      FolderImportController.stagingWindow + 3,
    );
  });

  test('a file that changes mid-scan is skipped, not fatal', () async {
    folder.files['bill.pdf'] = utf8.encode('%PDF-1.4 bill');
    folder.files['busy.txt'] = utf8.encode('still writing');
    folder.changing.add('busy.txt');

    await review();

    expect(controller.errorMessage, isNull);
    expect(controller.preview!.newFiles.map((f) => f.entry.relativePath), [
      'bill.pdf',
    ]);
    expect(controller.preview!.unreadable, 1);
  });

  test('older servers cannot import folders', () async {
    contracts = ['suchi-companion-v1'];
    await controller.addFolder();

    expect(
      await _english(controller.errorMessage),
      'Update your Suchi server to import folders.',
    );
    expect(controller.folders, isEmpty);
  });

  test('lost access asks the user to choose the folder again', () async {
    folder.files['bill.pdf'] = utf8.encode('%PDF-1.4 bill');
    await watch();
    folder.listFailure = const FolderFailure(
      code: 'folder_access_lost',
      message: 'Suchi no longer has access to this folder.',
      retryable: false,
    );

    await controller.rescan(controller.folders.single);

    expect(controller.accessLost, isTrue);
    expect(
      await _english(controller.errorMessage),
      'Suchi no longer has access to this folder.',
    );
  });

  test('signing out forgets the account folders and their access', () async {
    folder.files['bill.pdf'] = utf8.encode('%PDF-1.4 bill');
    await controller.addFolder();

    await controller.forgetAccount(_identity);

    expect(folder.forgotten, ['tree://docs']);
    expect(controller.folders, isEmpty);
    await controller.load();
    expect(controller.folders, isEmpty);
  });

  test('folders stay with the account that added them', () async {
    await controller.addFolder();
    identity = AccountIdentity(origin: _origin, userId: 2, systemId: 1);

    await controller.load();

    expect(controller.folders, isEmpty);
  });

  testWidgets('large text keeps the opt-in and file review accessible', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(375, 812));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.runAsync(watch);
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        theme: SuchiTheme.light.copyWith(platform: TargetPlatform.iOS),
        home: MediaQuery(
          data: const MediaQueryData(textScaler: TextScaler.linear(2)),
          child: FoldersScreen(controller: controller),
        ),
      ),
    );
    await tester.ensureVisible(find.text('Review existing files'));
    await tester.pumpAndSettle();
    expect(find.text('Review existing files').hitTestable(), findsOneWidget);
    await tester.ensureVisible(find.text('Auto-import new files'));
    await tester.pumpAndSettle();
    expect(
      tester.widget<SwitchListTile>(find.byType(SwitchListTile)).value,
      isTrue,
    );
    await tester.runAsync(() async {
      await tester.tap(find.text('Auto-import new files'));
      await Future<void>.delayed(Duration.zero);
    });
    await tester.pumpAndSettle();
    expect(find.text('Review existing files'), findsNothing);
    expect(controller.folders.single.autoImport, isFalse);
  });

  testWidgets('folders screen previews, imports, and offers a rescan', (
    tester,
  ) async {
    folder.files['bill.pdf'] = utf8.encode('%PDF-1.4 bill');
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        theme: SuchiTheme.light,
        home: FoldersScreen(controller: controller),
      ),
    );
    expect(find.text('No folders yet'), findsOneWidget);

    await tester.runAsync(controller.addFolder);
    await tester.pump();
    expect(find.text('Docs'), findsOneWidget);
    expect(find.textContaining('Import 1 file'), findsNothing);
    expect(find.text('Review existing files'), findsNothing);
    final toggle = tester.widget<SwitchListTile>(find.byType(SwitchListTile));
    expect(toggle.value, isFalse);
    expect(toggle.onChanged, isNotNull);
    await tester.runAsync(() async {
      await tester.tap(find.text('Auto-import new files'));
      await Future<void>.delayed(Duration.zero);
    });
    await tester.pumpAndSettle();
    expect(find.text('Review existing files').hitTestable(), findsOneWidget);
    expect(folder.hashed, isEmpty);
    await tester.runAsync(() => controller.rescan(controller.folders.single));
    await tester.pump();
    expect(find.textContaining('Import 1 file'), findsOneWidget);
    expect(find.text('Already in your archive or Trash'), findsOneWidget);

    await tester.runAsync(controller.importPreview);
    await tester.pump();
    expect(find.textContaining('1 imported'), findsOneWidget);
    expect(find.text('Rescan folder'), findsOneWidget);
  });
}
