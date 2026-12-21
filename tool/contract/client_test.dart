import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:suchi_companion/api/api_error.dart';
import 'package:suchi_companion/api/api_models.dart';
import 'package:suchi_companion/api/suchi_client.dart';

// Run by make api-check against an ephemeral Suchi instance, not a mock client.
void main() {
  final origin = Uri.parse(Platform.environment['SUCHI_TEST_ORIGIN']!);
  final pairing = Platform.environment['SUCHI_TEST_PAIRING']!;
  final anonymous = SuchiClient(origin: origin);
  late SuchiClient client;
  late Directory tmp;

  setUpAll(() async {
    addTearDown(anonymous.close);
    await anonymous.handshake();
    final token = await anonymous.exchangePairingCode(
      pairing,
      deviceName: 'Contract test',
    );
    client = SuchiClient(origin: origin, token: token);
    addTearDown(client.close);
    tmp = await Directory.systemTemp.createTemp('suchi-contract-');
    addTearDown(() => tmp.delete(recursive: true));
  });

  test(
    'paired token identifies its archive and pairing is single use',
    () async {
      final user = await client.whoAmI();
      expect(user.systemId, 1);
      expect(user.publicShareAvailable, isTrue);
      await expectLater(
        anonymous.exchangePairingCode(pairing, deviceName: 'Replay'),
        throwsA(
          isA<ApiException>().having((e) => e.code, 'code', 'pairing_invalid'),
        ),
      );
      await client.reportFolders(const [
        ReportedFolder(
          id: '11111111-1111-4111-8111-111111111111',
          name: 'Receipts',
          lastScanAtMs: 1800000000000,
        ),
      ]);
    },
  );

  test('password sign-in and token revocation', () async {
    final token = await anonymous.exchangePassword(
      email: 'u1@t.local',
      password: 'contract-test-only',
    );
    final session = SuchiClient(origin: origin, token: token);
    addTearDown(session.close);
    expect((await session.whoAmI()).userId, 1);
    await session.logout();
    await expectLater(
      session.whoAmI(),
      throwsA(isA<ApiException>().having((e) => e.statusCode, 'status', 401)),
    );
  });

  test(
    'Network and password-protected Public links use their configured origins',
    () async {
      for (final visibility in ShareVisibility.values) {
        final public = visibility == ShareVisibility.public;
        final link = await client.createShareLink(
          documentId: 103,
          label: 'Utility',
          visibility: visibility,
          expiresInSeconds: public ? 604800 : 0,
          password: public ? 'sample passphrase' : '',
        );
        expect(
          link.publicUrl.origin,
          public ? 'https://links.example' : 'https://archive.example',
        );
      }
      final active = await client.listDocuments(activeShareLinks: true);
      expect(active.results.map((d) => d.id), [103]);
    },
  );

  test(
    'archive-scoped list, search, metadata, text and original bytes',
    () async {
      final docs = await client.listDocuments();
      expect(docs.results.map((d) => d.id), unorderedEquals([101, 102, 103]));
      final hits = await client.search(query: 'utility');
      expect(hits.results.singleWhere((d) => d.id == 103).createdAt, -86400);
      final doc = await client.document(103);
      expect(doc.createdAt, -86400);
      expect(
        (await client.documentText(103)).text,
        contains('Needle local utility'),
      );
      final file = File('${tmp.path}/original');
      await client.downloadDocument(103, destination: file);
      expect(
        sha256.convert(await file.readAsBytes()).toString(),
        doc.originalBlob,
      );
    },
  );

  test('saved search and monthly coverage keep undated matches', () async {
    final id = await client.createSavedView(
      name: 'Utility',
      position: 0,
      filterJson: '{"q":"utility","coverage":{"from":"2026-01","to":"2026-12","basis":"issued"}}',
    );
    final views = (await client.listSavedViews()).results;
    final view = views.singleWhere((v) => v.id == id);
    expect(view.ownerId, isNull);
    final shared = views.singleWhere((v) => v.name == 'Shared utilities');
    expect(shared.ownerId, 5);
    expect(shared.filter!.coverage, view.filter!.coverage);
    final docs = await client.listDocuments(savedViewFilter: view.filter!);
    expect(docs.results.map((d) => d.id), contains(103));
    final coverage = await client.viewCoverage(
      viewId: shared.id,
      year: 2026,
      basis: 'issued',
    );
    final month = await client.viewMonth(
      viewId: id,
      year: 2026,
      basis: 'issued',
      month: 'unknown',
      page: 1,
    );
    expect(month.results.map((d) => d.id), contains(103));
    expect(coverage.unknown, month.results.length);
    await client.deleteSavedView(id);
    expect(
      (await client.listSavedViews()).results.map((v) => v.id),
      isNot(contains(id)),
    );
  });

  test('workflow decisions and reviewed dates persist', () async {
    final tasks = await client.listApprovals();
    expect(tasks.openApprovals, 1);
    await client.resolveApproval(tasks.approvals.single.id, 'approve');
    final remaining = await client.listApprovals();
    expect(remaining.approvals, isEmpty);
    expect(remaining.openApprovals, 0);
    final date = (await client.listPendingDates()).single;
    expect(
      (await client.resolvePendingDate(date.id, ReviewDecision.accept)).ok,
      isTrue,
    );
    expect(await client.listPendingDates(), isEmpty);
    final reviewed = await client.reviewedDates(await client.document(103));
    expect(reviewed.single.date, DateTime.utc(2026, 3, 15));
  });

  test('metadata edits, tags, preview gates and rescan', () async {
    expect(
      (await client.jdCategories()).results.map((c) => c.id),
      contains(111),
    );
    final tag = (await client.listTags()).results.single;
    await client.changeDocumentTag(102, tagId: tag.id, add: true);
    expect((await client.document(102)).tags, isNotEmpty);
    await client.changeDocumentTag(102, tagId: tag.id, add: false);
    await client.patchDocument(
      102,
      title: 'Edited',
      jdCategoryId: 111,
      sensitivity: 'restricted',
    );
    final changed = await client.document(102);
    expect(changed.title, 'Edited');
    expect(changed.tags, isEmpty);
    expect(await client.thumbnail(102), isA<ThumbnailGated>());
    final preview = File('${tmp.path}/preview');
    await expectLater(
      client.downloadDocument(102, destination: preview, preview: true),
      throwsA(isA<ApiException>().having((e) => e.statusCode, 'status', 202)),
    );
    expect(preview.existsSync(), isFalse);
    await client.downloadDocument(
      102,
      destination: preview,
      preview: true,
      reveal: true,
    );
    expect(
      sha256.convert(await preview.readAsBytes()).toString(),
      changed.originalBlob,
    );
    await client.rescanDocument(102);
    expect((await client.tasksForDocument(102)).results, isNotEmpty);
  });

  test(
    'upload, retry, duplicate lookup, trash and idempotent restore',
    () async {
      final file = await File('${tmp.path}/test.pdf')
          .writeAsString('%PDF-1.4\ncontract\n%%EOF\n');
      final hash = sha256.convert(await file.readAsBytes()).toString();
      Future<UploadResult> upload() => client.uploadDocument(
        file: file,
        byteSize: file.lengthSync(),
        sha256Hex: hash,
        mimeType: 'application/pdf',
        filename: 'test.pdf',
        idempotencyKey: '11111111-1111-4111-8111-111111111111',
      );
      final created = await upload();
      final retry = await upload();
      expect(retry.idempotentReplay, isTrue);
      expect(retry.id, created.id);
      expect(await client.knownHashes([hash]), contains(hash));
      await client.trashDocument(created.id);
      expect(
        (await client.listDocuments(trashed: true)).results.map((d) => d.id),
        contains(created.id),
      );
      await client.restoreDocument(created.id);
      await client.restoreDocument(created.id);
      expect((await client.document(created.id)).originalBlob, hash);
    },
  );
}
