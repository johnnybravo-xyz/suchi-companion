import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart' as crypto;
import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as path;
import 'package:path_provider/path_provider.dart';
import 'package:uuid/uuid.dart';

import '../api/api_error.dart';
import '../api/api_models.dart';
import '../api/suchi_client.dart';
import '../auth/account_identity.dart';
import '../auth/server_origin.dart';
import '../detail/document_files.dart';
import '../l10n/l10n.dart';
import '../scan/payload_mime.dart';
import '../scan/storage_protection.dart';

const offlineDocumentByteLimit = 64 * 1024 * 1024;

extension OfflineMessages on AppLocalizations {
  String offlineMessage(OfflineDocumentException error) => switch (error.code) {
    'offline_busy' => offlineBusy,
    'offline_size' => offlineSize,
    'offline_id' => offlineId,
    'offline_time' => offlineTime,
    'offline_metadata' => offlineMetadata,
    'offline_commit' => offlineCommit,
    'offline_account' => offlineAccount,
    'offline_mime' => offlineMime,
    'offline_identity' => offlineIdentity,
    _ => saveCopyFailed,
  };
}

final class OfflineDocumentException implements Exception {
  const OfflineDocumentException(this.code, this.message);

  final String code;
  final String message;

  @override
  String toString() => message;
}

final class OfflineDocument {
  const OfflineDocument({
    required this.identity,
    required this.document,
    required this.payload,
    required this.directory,
    required this.payloadMimeType,
    required this.byteSize,
    required this.payloadSha256,
    required this.savedAt,
  });

  final AccountIdentity identity;
  final DocumentDetail document;
  final File payload;
  final Directory directory;
  final String payloadMimeType;
  final int byteSize;
  final String payloadSha256;
  final DateTime savedAt;

  DocumentSummary get summary => DocumentSummary(
    id: document.id,
    title: document.title,
    mimeType: payloadMimeType,
    originalSize: byteSize,
    jdCategoryId: document.jdCategoryId,
    jdCategoryCode: document.jdCategoryCode,
    jdCategoryName: document.jdCategoryName,
    jdAreaName: document.jdAreaName,
    sensitivity: document.sensitivity,
    thumbnailSha: null,
    splitOriginId: null,
    splitIndex: null,
    createdAt: document.createdAt,
    updatedAt: document.updatedAt,
    trashedAt: document.trashedAt,
    tags: document.tags,
    tagNames: document.tagNames,
    correspondents: document.correspondents
        .map((correspondent) => correspondent.name)
        .toList(growable: false),
  );
}

final class OfflineDocumentStore extends ChangeNotifier {
  OfflineDocumentStore._({
    required this.root,
    required this._files,
    required this._storageCapacity,
    required this._now,
    required this._newUuid,
  });

  static const _manifestVersion = 1;
  static const _maximumManifestBytes = 256 * 1024;
  static final _committedName = RegExp(
    r'^offline-[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$',
  );
  static const _quarantinePrefix = 'quarantine-';
  static final _quarantinedName = RegExp(
    r'^quarantine-offline-[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$',
  );

  final Directory root;
  final DocumentFiles _files;
  final StorageCapacity _storageCapacity;
  final DateTime Function() _now;
  final String Function() _newUuid;
  List<OfflineDocument> _entries = const [];
  List<OfflineDocument> _quarantined = const [];
  Completer<void>? _abort;
  Completer<void>? _idle;
  int _generation = 0;
  int? _activeDocumentId;
  String? _errorMessage;
  AccountIdentity? _savingIdentity;
  int _savingByteSize = 0;
  int _savingBytes = 0;
  bool _closed = false;

  static Future<OfflineDocumentStore> open({
    required DocumentFiles files,
    Directory? root,
    StorageProtection storageProtection = const NativeStorageProtection(),
    StorageCapacity storageCapacity = const NativeStorageCapacity(),
    DateTime Function()? now,
    String Function()? newUuid,
  }) async {
    final support =
        root ??
        Directory(
          path.join(
            (await getApplicationSupportDirectory()).path,
            'suchi-offline-documents',
          ),
        );
    await support.create(recursive: true);
    if (await FileSystemEntity.type(support.path, followLinks: false) !=
        FileSystemEntityType.directory) {
      throw FileSystemException(
        'Offline document storage must be a private directory.',
        support.path,
      );
    }
    await storageProtection.protectDirectory(support.absolute.path);
    final store = OfflineDocumentStore._(
      root: support.absolute,
      files: files,
      storageCapacity: storageCapacity,
      now: now ?? (() => DateTime.now().toUtc()),
      newUuid: newUuid ?? const Uuid().v4,
    );
    await store._reconcile();
    return store;
  }

  List<OfflineDocument> entriesFor(AccountIdentity? identity) {
    if (identity == null) return const [];
    return List.unmodifiable(
      _entries.where((entry) => entry.identity == identity),
    );
  }

  OfflineDocument? find(AccountIdentity? identity, int documentId) {
    if (identity == null) return null;
    for (final entry in _entries) {
      if (entry.identity == identity && entry.document.id == documentId) {
        return entry;
      }
    }
    return null;
  }

  int get totalCount => _entries.length + _quarantined.length;

  int get totalBytes {
    var total = 0;
    for (final entry in [..._entries, ..._quarantined]) {
      total += entry.byteSize;
    }
    return total;
  }

  Future<int> availableBytes() => _storageCapacity.availableBytes(root.path);

  int totalBytesFor(AccountIdentity? identity) {
    if (identity == null) return 0;
    var total = 0;
    for (final entry in _entries) {
      if (entry.identity == identity) total += entry.byteSize;
    }
    return total;
  }

  int orphanedCountFor(AccountIdentity identity) =>
      _quarantined.length +
      _entries.where((entry) => entry.identity != identity).length;

  int orphanedBytesFor(AccountIdentity identity) {
    var total = 0;
    for (final entry in _entries) {
      if (entry.identity != identity) total += entry.byteSize;
    }
    for (final entry in _quarantined) {
      total += entry.byteSize;
    }
    return total;
  }

  int? get activeDocumentId => _activeDocumentId;
  bool get busy => _idle != null;
  String? get errorMessage => _errorMessage;
  AccountIdentity? get savingIdentity => _savingIdentity;
  double? get savingProgress =>
      _savingIdentity == null || _savingBytes >= _savingByteSize
      ? null
      : _savingBytes / _savingByteSize;
  bool get savingFinishing =>
      _savingIdentity != null && _savingBytes >= _savingByteSize;

  void clearError() {
    if (_errorMessage == null) return;
    _errorMessage = null;
    notifyListeners();
  }

  Future<OfflineDocument> save({
    required AccountIdentity identity,
    required DocumentDetail document,
    required SuchiClient client,
    bool reveal = false,
  }) async {
    _ensureOpen();
    _validateIdentity(identity);
    if (_idle != null) {
      throw const OfflineDocumentException(
        'offline_busy',
        'Another offline document operation is still running.',
      );
    }
    if (document.originalSize <= 0 ||
        document.originalSize > offlineDocumentByteLimit) {
      throw const OfflineDocumentException(
        'offline_size',
        'Documents larger than 64 MiB cannot be kept offline.',
      );
    }
    final generation = _generation;
    final abort = Completer<void>();
    final idle = Completer<void>();
    _abort = abort;
    _idle = idle;
    _activeDocumentId = document.id;
    _errorMessage = null;
    _savingIdentity = identity;
    _savingByteSize = document.originalSize;
    _savingBytes = 0;
    notifyListeners();
    try {
      return await _save(
        identity: identity,
        document: document,
        client: client,
        reveal: reveal,
        generation: generation,
        abort: abort.future,
      );
    } on ApiException catch (error) {
      _errorMessage = error.message;
      rethrow;
    } on OfflineDocumentException catch (error) {
      _errorMessage = error.message;
      rethrow;
    } on StorageCapacityException catch (error) {
      _errorMessage = error.toString();
      rethrow;
    } on FileSystemException {
      _errorMessage = 'The offline copy could not be saved. Check available device storage and try again.';
      rethrow;
    } finally {
      _abort = null;
      _idle = null;
      _activeDocumentId = null;
      _savingIdentity = null;
      _savingByteSize = 0;
      _savingBytes = 0;
      if (!idle.isCompleted) idle.complete();
      notifyListeners();
    }
  }

  Future<OfflineDocument> _save({
    required AccountIdentity identity,
    required DocumentDetail document,
    required SuchiClient client,
    required bool reveal,
    required int generation,
    required Future<void> abort,
  }) async {
    final uuid = _newUuid();
    if (!_isCanonicalUuidV4(uuid)) {
      throw const OfflineDocumentException(
        'offline_id',
        'The offline copy identifier is invalid.',
      );
    }
    await ensureWritableStorage(
      capacity: _storageCapacity,
      path: root.path,
      byteCount: offlineDocumentByteLimit + _maximumManifestBytes,
    );
    final staging = Directory(path.join(root.path, 'offline-$uuid.part'));
    final committed = Directory(path.join(root.path, 'offline-$uuid'));
    await staging.create();
    var published = false;
    try {
      final partialPayload = File(path.join(staging.path, 'payload.part'));
      final download = await client.downloadDocument(
        document.id,
        destination: partialPayload,
        preview: false,
        reveal: reveal,
        abortTrigger: abort,
        onProgress: (bytes) =>
            _recordSavingProgress(identity, generation, bytes),
      );
      _checkGeneration(generation);
      final payloadMimeType = _normalizedMime(download.mimeType);
      if (!RegExp(r'^[0-9a-f]{64}$').hasMatch(download.sha256)) {
        throw StateError('Document download returned an invalid digest.');
      }
      final stat = await partialPayload.stat();
      if (stat.type != FileSystemEntityType.file ||
          stat.size != download.byteSize ||
          stat.size <= 0 ||
          stat.size > offlineDocumentByteLimit) {
        throw const ApiException(
          kind: ApiFailureKind.malformedResponse,
          message: 'Suchi returned an incomplete document download.',
        );
      }
      if (!await payloadMatchesDeclaredMime(partialPayload, payloadMimeType)) {
        throw const ApiException(
          kind: ApiFailureKind.malformedResponse,
          message:
              'Suchi returned a document whose contents do not match its type.',
        );
      }
      final payloadName =
          'document-${document.id}${DocumentFiles.extensionForMimeType(payloadMimeType)}';
      await partialPayload.rename(path.join(staging.path, payloadName));
      _checkGeneration(generation);
      final savedAt = _now().toUtc();
      if (savedAt.millisecondsSinceEpoch <= 0) {
        throw const OfflineDocumentException(
          'offline_time',
          'The device time is invalid.',
        );
      }
      final manifest = _manifest(
        identity: identity,
        document: document,
        payloadName: payloadName,
        payloadMimeType: payloadMimeType,
        byteSize: download.byteSize,
        payloadSha256: download.sha256,
        savedAt: savedAt,
      );
      final encoded = utf8.encode(jsonEncode(manifest));
      if (encoded.length > _maximumManifestBytes) {
        throw const OfflineDocumentException(
          'offline_metadata',
          'The document metadata is too large to keep offline.',
        );
      }
      final manifestPartial = File(
        path.join(staging.path, 'manifest.json.part'),
      );
      final writer = await manifestPartial.open(mode: FileMode.writeOnly);
      try {
        await writer.writeFrom(encoded);
        await writer.flush();
      } finally {
        await writer.close();
      }
      await manifestPartial.rename(path.join(staging.path, 'manifest.json'));
      _checkGeneration(generation);
      await staging.rename(committed.path);
      _checkGeneration(generation);
      final entry = await _readStored(committed, _committedName);
      if (entry == null) {
        throw const OfflineDocumentException(
          'offline_commit',
          'The offline copy could not be verified after saving.',
        );
      }
      _checkGeneration(generation);
      final previous = find(identity, document.id);
      _entries = List.unmodifiable([
        entry,
        for (final item in _entries)
          if (!identical(item, previous)) item,
      ]);
      published = true;
      notifyListeners();
      if (previous != null) {
        try {
          await previous.directory.delete(recursive: true);
        } on FileSystemException {
          // Reconciliation removes the older valid duplicate before the next
          // removal, account clear, or startup completes.
        }
      }
      return entry;
    } finally {
      if (!published) {
        if (await staging.exists()) await staging.delete(recursive: true);
        if (await committed.exists()) await committed.delete(recursive: true);
      }
    }
  }

  Future<void> remove(AccountIdentity identity, int documentId) async {
    _ensureOpen();
    _validateIdentity(identity);
    if (_idle != null) {
      throw const OfflineDocumentException(
        'offline_busy',
        'Another offline document operation is still running.',
      );
    }
    final idle = Completer<void>();
    _idle = idle;
    _activeDocumentId = documentId;
    _errorMessage = null;
    notifyListeners();
    try {
      // An earlier successful update may have left an older valid directory
      // when best-effort duplicate deletion failed. Reconcile before removal
      // so no hidden copy can reappear after restart.
      await _reconcile();
      final entry = find(identity, documentId);
      if (entry == null) return;
      await entry.directory.delete(recursive: true);
      _entries = List.unmodifiable(
        _entries.where((item) => !identical(item, entry)),
      );
    } on FileSystemException {
      _errorMessage = 'The offline copy could not be removed. Try again.';
      rethrow;
    } finally {
      _idle = null;
      _activeDocumentId = null;
      if (!idle.isCompleted) idle.complete();
      notifyListeners();
    }
  }

  Future<void> beginSignOut(AccountIdentity identity) {
    _validateIdentity(identity);
    return _mutateStorage(() async {
      await _reconcile();
      await _renameDirectories([
        for (final entry in _entries)
          if (entry.identity == identity)
            (
              source: entry.directory,
              destination: path.join(
                root.path,
                '$_quarantinePrefix${path.basename(entry.directory.path)}',
              ),
            ),
      ]);
      await _reconcile();
    });
  }

  Future<void> rollbackSignOut(AccountIdentity identity) {
    _validateIdentity(identity);
    return _mutateStorage(() async {
      await _reconcile();
      await _renameDirectories([
        for (final entry in _quarantined)
          if (entry.identity == identity)
            (
              source: entry.directory,
              destination: path.join(
                root.path,
                path
                    .basename(entry.directory.path)
                    .substring(_quarantinePrefix.length),
              ),
            ),
      ]);
      await _reconcile();
    });
  }

  Future<void> finishSignOut(AccountIdentity identity) {
    _validateIdentity(identity);
    return _clearWhere(
      (_) => false,
      shouldClearQuarantined: (entry) => entry.identity == identity,
    );
  }

  Future<void> clearAccount(AccountIdentity identity) {
    _validateIdentity(identity);
    return _clearWhere(
      (entry) => entry.identity == identity,
      shouldClearQuarantined: (entry) => entry.identity == identity,
    );
  }

  Future<void> clearOtherAccounts(AccountIdentity identity) {
    _validateIdentity(identity);
    return _clearWhere(
      (entry) => entry.identity != identity,
      shouldClearQuarantined: (_) => true,
    );
  }

  Future<void> clearAll() =>
      _clearWhere((_) => true, shouldClearQuarantined: (_) => true);

  Future<void> _clearWhere(
    bool Function(OfflineDocument) shouldClear, {
    required bool Function(OfflineDocument) shouldClearQuarantined,
  }) => _mutateStorage(() async {
    await _reconcile();
    final selected = _entries.where(shouldClear);
    final quarantined = _quarantined.where(shouldClearQuarantined);
    for (final entry in [...selected, ...quarantined]) {
      if (await entry.directory.exists()) {
        await entry.directory.delete(recursive: true);
      }
    }
    await _reconcile();
  });

  Future<void> _mutateStorage(Future<void> Function() mutation) async {
    _ensureOpen();
    cancelPending();
    while (_idle != null) {
      await _waitForIdle();
      cancelPending();
    }
    final idle = Completer<void>();
    _idle = idle;
    _activeDocumentId = null;
    _errorMessage = null;
    notifyListeners();
    try {
      await mutation();
      _errorMessage = null;
    } on FileSystemException {
      try {
        await _reconcile();
      } on FileSystemException {
        // Preserve the first storage failure for the caller.
      }
      _errorMessage =
          'Offline documents could not be updated in protected storage.';
      rethrow;
    } finally {
      _idle = null;
      if (!idle.isCompleted) idle.complete();
      notifyListeners();
    }
  }

  Future<void> _renameDirectories(
    List<({Directory source, String destination})> moves,
  ) async {
    final completed = <({Directory original, Directory renamed})>[];
    try {
      for (final move in moves) {
        if (await FileSystemEntity.type(move.destination, followLinks: false) !=
            FileSystemEntityType.notFound) {
          throw FileSystemException(
            'Offline sign-out destination already exists.',
            move.destination,
          );
        }
        completed.add((
          original: move.source,
          renamed: await move.source.rename(move.destination),
        ));
      }
    } catch (error, stackTrace) {
      for (final move in completed.reversed) {
        try {
          if (await FileSystemEntity.type(
                    move.original.path,
                    followLinks: false,
                  ) ==
                  FileSystemEntityType.notFound &&
              await FileSystemEntity.type(
                    move.renamed.path,
                    followLinks: false,
                  ) ==
                  FileSystemEntityType.directory) {
            await move.renamed.rename(move.original.path);
          }
        } on FileSystemException {
          // Reconciliation retains either protected location for retry.
        }
      }
      Error.throwWithStackTrace(error, stackTrace);
    }
  }

  Future<void> handoff({
    required AccountIdentity identity,
    required OfflineDocument entry,
    required bool share,
  }) {
    _ensureOpen();
    if (entry.identity != identity ||
        !identical(find(identity, entry.document.id), entry)) {
      throw const OfflineDocumentException(
        'offline_account',
        'This offline document no longer belongs to the active account.',
      );
    }
    return _files.handoffLocal(
      file: entry.payload,
      mimeType: entry.payloadMimeType,
      share: share,
    );
  }

  void _recordSavingProgress(
    AccountIdentity identity,
    int generation,
    int bytes,
  ) {
    if (_closed || generation != _generation || _savingIdentity != identity) {
      return;
    }
    final received = bytes.clamp(0, _savingByteSize);
    if (received <= _savingBytes) return;
    final previousPercent = _savingBytes * 100 ~/ _savingByteSize;
    _savingBytes = received;
    if (received == _savingByteSize ||
        received * 100 ~/ _savingByteSize > previousPercent) {
      notifyListeners();
    }
  }

  void cancelPending() {
    _generation++;
    final abort = _abort;
    if (_savingIdentity != null) {
      _savingIdentity = null;
      _savingByteSize = 0;
      _savingBytes = 0;
      notifyListeners();
    }
    if (abort != null && !abort.isCompleted) abort.complete();
  }

  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    cancelPending();
    await _waitForIdle();
    _entries = const [];
    _quarantined = const [];
    super.dispose();
  }

  Future<void> _waitForIdle() async {
    final idle = _idle;
    if (idle != null) await idle.future;
  }

  Future<void> _reconcile() async {
    final valid = <OfflineDocument>[];
    final quarantined = <OfflineDocument>[];
    await for (final entity in root.list(followLinks: false)) {
      if (entity is Directory) {
        final name = path.basename(entity.path);
        final RegExp? expectedName;
        if (_committedName.hasMatch(name)) {
          expectedName = _committedName;
        } else if (_quarantinedName.hasMatch(name)) {
          expectedName = _quarantinedName;
        } else {
          expectedName = null;
        }
        if (expectedName != null) {
          final entry = await _readStored(entity, expectedName);
          if (entry != null) {
            if (identical(expectedName, _quarantinedName)) {
              quarantined.add(entry);
            } else {
              valid.add(entry);
            }
            continue;
          }
        }
      }
      await _deleteEntity(entity);
    }
    valid.sort(_newestFirst);
    quarantined.sort(_newestFirst);
    final seen = <String>{};
    final retained = <OfflineDocument>[];
    for (final entry in valid) {
      final key = [
        entry.identity.origin,
        entry.identity.userId,
        entry.identity.systemId,
        entry.document.id,
      ].join('|');
      if (seen.add(key)) {
        retained.add(entry);
      } else {
        await entry.directory.delete(recursive: true);
      }
    }
    _entries = List.unmodifiable(retained);
    _quarantined = List.unmodifiable(quarantined);
    notifyListeners();
  }

  static int _newestFirst(OfflineDocument left, OfflineDocument right) {
    final byDate = right.savedAt.compareTo(left.savedAt);
    return byDate != 0
        ? byDate
        : right.directory.path.compareTo(left.directory.path);
  }

  Future<OfflineDocument?> _readStored(
    Directory directory,
    RegExp expectedName,
  ) async {
    try {
      final directoryType = await FileSystemEntity.type(
        directory.path,
        followLinks: false,
      );
      if (directoryType != FileSystemEntityType.directory ||
          directory.parent.absolute.path != root.absolute.path ||
          !expectedName.hasMatch(path.basename(directory.path))) {
        return null;
      }
      final entities = await directory.list(followLinks: false).toList();
      if (entities.length != 2 ||
          entities.any(
            (entity) =>
                entity is! File ||
                path.basename(entity.path) == 'manifest.json.part',
          )) {
        return null;
      }
      final manifestFile = File(path.join(directory.path, 'manifest.json'));
      if (await FileSystemEntity.type(manifestFile.path, followLinks: false) !=
          FileSystemEntityType.file) {
        return null;
      }
      final manifestStat = await manifestFile.stat();
      if (manifestStat.size <= 0 || manifestStat.size > _maximumManifestBytes) {
        return null;
      }
      final manifest = jsonDecode(
        utf8.decode(await manifestFile.readAsBytes(), allowMalformed: false),
      );
      if (manifest is! Map<String, dynamic> ||
          !_hasExactKeys(manifest, const {
            'version',
            'identity_origin',
            'identity_user_id',
            'identity_system_id',
            'document',
            'payload_filename',
            'payload_mime_type',
            'payload_byte_size',
            'payload_sha256',
            'saved_at',
          }) ||
          manifest['version'] != _manifestVersion) {
        return null;
      }
      final originValue = manifest['identity_origin'];
      final userId = manifest['identity_user_id'];
      final systemId = manifest['identity_system_id'];
      final payloadName = manifest['payload_filename'];
      final payloadMimeValue = manifest['payload_mime_type'];
      final byteSize = manifest['payload_byte_size'];
      final payloadSha256 = manifest['payload_sha256'];
      final savedAtSeconds = manifest['saved_at'];
      if (originValue is! String ||
          userId is! int ||
          userId <= 0 ||
          systemId is! int ||
          systemId <= 0 ||
          payloadName is! String ||
          payloadMimeValue is! String ||
          byteSize is! int ||
          byteSize <= 0 ||
          byteSize > offlineDocumentByteLimit ||
          payloadSha256 is! String ||
          !RegExp(r'^[0-9a-f]{64}$').hasMatch(payloadSha256) ||
          savedAtSeconds is! int ||
          savedAtSeconds <= 0) {
        return null;
      }
      final origin = ServerOrigin.canonicalizeStoredIdentity(originValue);
      if (origin.toString() != originValue) return null;
      final documentValue = manifest['document'];
      if (documentValue is! Map<String, dynamic> ||
          !_validDocumentShape(documentValue)) {
        return null;
      }
      final document = DocumentDetail.fromJson(documentValue);
      final payloadMimeType = _normalizedMime(payloadMimeValue);
      final expectedPayload =
          'document-${document.id}${DocumentFiles.extensionForMimeType(payloadMimeType)}';
      if (payloadName != expectedPayload) return null;
      final payload = File(path.join(directory.path, payloadName));
      if (path.basename(payload.path) != payloadName ||
          await FileSystemEntity.type(payload.path, followLinks: false) !=
              FileSystemEntityType.file) {
        return null;
      }
      final payloadStat = await payload.stat();
      if (payloadStat.size != byteSize ||
          (await crypto.sha256.bind(payload.openRead()).first).toString() !=
              payloadSha256 ||
          !await payloadMatchesDeclaredMime(payload, payloadMimeType)) {
        return null;
      }
      return OfflineDocument(
        identity: AccountIdentity(
          origin: origin,
          userId: userId,
          systemId: systemId,
        ),
        document: document,
        payload: payload,
        directory: directory,
        payloadMimeType: payloadMimeType,
        byteSize: byteSize,
        payloadSha256: payloadSha256,
        savedAt: DateTime.fromMillisecondsSinceEpoch(
          savedAtSeconds * 1000,
          isUtc: true,
        ),
      );
    } on ApiFormatException {
      return null;
    } on FormatException {
      return null;
    } on FileSystemException {
      return null;
    } on ServerOriginException {
      return null;
    }
  }

  Map<String, Object?> _manifest({
    required AccountIdentity identity,
    required DocumentDetail document,
    required String payloadName,
    required String payloadMimeType,
    required int byteSize,
    required String payloadSha256,
    required DateTime savedAt,
  }) => {
    'version': _manifestVersion,
    'identity_origin': identity.origin.toString(),
    'identity_user_id': identity.userId,
    'identity_system_id': identity.systemId,
    'document': {
      'id': document.id,
      'title': document.title,
      'mime_type': document.mimeType,
      'original_size': document.originalSize,
      'original_blob': document.originalBlob,
      'jd_category_id': document.jdCategoryId,
      'jd_category_code': document.jdCategoryCode,
      'jd_category_name': document.jdCategoryName,
      'jd_area_name': document.jdAreaName,
      'sensitivity': document.sensitivity,
      'created_at': document.createdAt,
      'added_at': document.addedAt,
      'updated_at': document.updatedAt,
      'source_mtime': document.sourceMtime,
      'trashed_at': document.trashedAt,
      'sources': [
        for (final source in document.sources)
          {
            'kind': source.kind,
            'label': source.label,
            'detail': source.detail,
            'observed_at': source.observedAt,
            'client': source.client,
          },
      ],
      'tags': document.tags,
      if (document.tagNames.isNotEmpty) 'tag_names': document.tagNames,
      'correspondents': [
        for (final correspondent in document.correspondents)
          {
            'id': correspondent.id,
            'name': correspondent.name,
            'role': correspondent.role,
          },
      ],
      'languages': document.languages,
      'languages_locked': document.languagesLocked,
      'content': '',
    },
    'payload_filename': payloadName,
    'payload_mime_type': payloadMimeType,
    'payload_byte_size': byteSize,
    'payload_sha256': payloadSha256,
    'saved_at': savedAt.millisecondsSinceEpoch ~/ 1000,
  };

  static bool _validDocumentShape(Map<String, dynamic> value) {
    if (!_hasExactKeys(value, {
      if (value.containsKey('tag_names')) 'tag_names',
      'id',
      'title',
      'mime_type',
      'original_size',
      'original_blob',
      'jd_category_id',
      'jd_category_code',
      'jd_category_name',
      'jd_area_name',
      'sensitivity',
      'created_at',
      'added_at',
      'updated_at',
      'source_mtime',
      'trashed_at',
      'sources',
      'tags',
      'correspondents',
      'languages',
      'languages_locked',
      'content',
    })) {
      return false;
    }
    final sources = value['sources'];
    final correspondents = value['correspondents'];
    if (sources is! List ||
        sources.length > 1000 ||
        sources.any(
          (source) =>
              source is! Map<String, dynamic> ||
              // Entries saved before `client` existed lack the key.
              !(_hasExactKeys(source, const {
                    'kind',
                    'label',
                    'detail',
                    'observed_at',
                  }) ||
                  _hasExactKeys(source, const {
                    'kind',
                    'label',
                    'detail',
                    'observed_at',
                    'client',
                  })) ||
              (source['client'] != null && source['client'] is! String),
        ) ||
        correspondents is! List ||
        correspondents.length > 1000 ||
        correspondents.any(
          (correspondent) =>
              correspondent is! Map<String, dynamic> ||
              !_hasExactKeys(correspondent, const {'id', 'name', 'role'}),
        )) {
      return false;
    }
    final tags = value['tags'];
    return tags is List && tags.length <= 1000;
  }

  static bool _hasExactKeys(Map<String, dynamic> value, Set<String> expected) =>
      value.length == expected.length &&
      value.keys.toSet().containsAll(expected);

  static String _normalizedMime(String value) {
    final normalized = value.split(';').first.trim().toLowerCase();
    if (normalized != value ||
        !RegExp(r'^[a-z0-9!#$&^_.+-]+/[a-z0-9!#$&^_.+-]+$')
            .hasMatch(normalized)) {
      throw const OfflineDocumentException(
        'offline_mime',
        'The document type cannot be kept offline.',
      );
    }
    return normalized;
  }

  static bool _isCanonicalUuidV4(String value) => RegExp(
    r'^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$',
  ).hasMatch(value);

  static void _validateIdentity(AccountIdentity identity) {
    if (identity.userId <= 0 ||
        identity.systemId <= 0 ||
        ServerOrigin.canonicalizeStoredIdentity(identity.origin.toString())
                .toString() !=
            identity.origin.toString()) {
      throw const OfflineDocumentException(
        'offline_identity',
        'The offline document account is invalid.',
      );
    }
  }

  void _checkGeneration(int generation) {
    if (_closed || generation != _generation) {
      throw const ApiException(
        kind: ApiFailureKind.cancelled,
        message: 'The offline document download was cancelled.',
      );
    }
  }

  Future<void> _deleteEntity(FileSystemEntity entity) async {
    final type = await FileSystemEntity.type(entity.path, followLinks: false);
    if (type != FileSystemEntityType.notFound) {
      await entity.delete(recursive: type == FileSystemEntityType.directory);
    }
  }

  void _ensureOpen() {
    if (_closed) {
      throw StateError('OfflineDocumentStore is closed.');
    }
  }
}
