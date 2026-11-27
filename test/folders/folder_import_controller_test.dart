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
import 'package:suchi_companion/theme/suchi_theme.dart';
import 'package:suchi_companion/scan/scan_database.dart';
import 'package:suchi_companion/scan/scan_queue_store.dart';

import '../support/mobile_app_harness.dart';

const _token =
    'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa';
final _origin = Uri.parse('https://suchi.example.com');
final _identity = AccountIdentity(origin: _origin, userId: 1, systemId: 1);

String _digest(List<int> bytes) => sha256.convert(bytes).toString();

final class _FakeFolder implements FolderSource {
  _FakeFolder(this.root);

  final Directory root;
  final files = <String, List<int>>{};
  final forgotten = <String>[];
  final hashed = <String>[];
  final changing = <String>{};
  int copies = 0;
  FolderFailure? listFailure;

  @override
  Future<PickedFolder?> pick() async =>
      const PickedFolder(platformRef: 'tree://docs', displayName: 'Docs');

  @override
  Future<FolderListing> list(String platformRef, Set<String> extensions) async {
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
      truncated: false,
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
  late List<Object?> reports;
  late List<String> contracts;
  late FolderImportController controller;
  AccountIdentity? identity;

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
    contracts = ['suchi-companion-v1', 'suchi-companion-folder-import-v1'];
    identity = _identity;
    final client = SuchiClient(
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
            reports.add(jsonDecode(request.body));
            return http.Response('', 204);
        }
        return http.Response('not found', 404);
      }),
    );
    controller = FolderImportController(
      source: folder,
      queue: queue,
      currentClient: () => client,
      currentIdentity: () => identity,
      onUnauthorized: (_) async {},
    );
  });

  tearDown(() async {
    controller.dispose();
    await queue.close();
    await database.close();
    if (await temporary.exists()) await temporary.delete(recursive: true);
  });

  test(
    'previews only files the archive does not have, then stages them',
    () async {
      folder.files['bill.pdf'] = utf8.encode('%PDF-1.4 bill');
      folder.files['notes.txt'] = utf8.encode('notes');
      folder.files['copy/bill.pdf'] = utf8.encode('%PDF-1.4 bill');
      folder.files['old.txt'] = utf8.encode('already filed');
      serverKnown.add(_digest(utf8.encode('already filed')));

      await controller.addFolder();

      final preview = controller.preview!;
      expect(controller.phase, FolderImportPhase.preview);
      expect(preview.newFiles.map((file) => file.entry.relativePath), [
        'bill.pdf',
        'notes.txt',
      ]);
      expect(preview.alreadyInArchive, 2);
      expect(preview.skipped.total, 3);
      expect(controller.folders.single.displayName, 'Docs');
      expect((reports.last! as Map)['folders'], hasLength(1));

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

  test('rescan reuses cached hashes and skips queued files', () async {
    folder.files['bill.pdf'] = utf8.encode('%PDF-1.4 bill');
    await controller.addFolder();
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
    await controller.addFolder();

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

    await controller.addFolder();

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
      controller.errorMessage,
      'Update your Suchi server to import folders.',
    );
    expect(controller.folders, isEmpty);
  });

  test('lost access asks the user to choose the folder again', () async {
    folder.files['bill.pdf'] = utf8.encode('%PDF-1.4 bill');
    await controller.addFolder();
    controller.dismissPreview();
    folder.listFailure = const FolderFailure(
      code: 'folder_access_lost',
      message: 'Suchi no longer has access to this folder.',
      retryable: false,
    );

    await controller.rescan(controller.folders.single);

    expect(controller.accessLost, isTrue);
    expect(
      controller.errorMessage,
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

  testWidgets('folders screen previews, imports, and offers a rescan', (
    tester,
  ) async {
    folder.files['bill.pdf'] = utf8.encode('%PDF-1.4 bill');
    await tester.pumpWidget(
      MaterialApp(
        theme: SuchiTheme.light,
        home: FoldersScreen(controller: controller),
      ),
    );
    expect(find.text('No folders yet'), findsOneWidget);

    await tester.runAsync(controller.addFolder);
    await tester.pump();
    expect(find.text('Docs'), findsWidgets);
    expect(find.textContaining('Import 1 file'), findsOneWidget);
    expect(find.text('Already in your archive or Trash'), findsOneWidget);

    await tester.runAsync(controller.importPreview);
    await tester.pump();
    expect(find.textContaining('1 imported'), findsOneWidget);
    expect(find.text('Rescan folder'), findsOneWidget);
  });
}
