import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as path;
import 'package:uuid/uuid.dart';

import '../api/api_error.dart';
import '../api/api_models.dart';
import '../api/suchi_client.dart';
import '../auth/account_identity.dart';
import '../scan/scan_database.dart';
import '../scan/scan_queue_store.dart';
import 'folder_bridge.dart';

enum FolderImportPhase { idle, listing, hashing, checking, preview, importing }

/// A folder the user picked on this phone. Stored as JSON in AppSettings under
/// [FolderImportController.settingPrefix]; the hash cache lets a rescan skip
/// files whose size and modification time did not change.
final class ImportFolder {
  const ImportFolder({
    required this.id,
    required this.displayName,
    required this.platformRef,
    required this.identity,
    required this.createdAtMs,
    this.lastScanAtMs,
    this.lastImported = 0,
    this.lastSkipped = 0,
    this.hashes = const {},
  });

  factory ImportFolder.fromJson(Map<String, Object?> json) => ImportFolder(
    id: json['id']! as String,
    displayName: json['display_name']! as String,
    platformRef: json['platform_ref']! as String,
    identity: AccountIdentity(
      origin: Uri.parse(json['origin']! as String),
      userId: json['user_id']! as int,
      systemId: json['system_id']! as int,
    ),
    createdAtMs: json['created_at_ms']! as int,
    lastScanAtMs: json['last_scan_at_ms'] as int?,
    lastImported: json['last_imported'] as int? ?? 0,
    lastSkipped: json['last_skipped'] as int? ?? 0,
    hashes: Map.unmodifiable(
      (json['hashes'] as Map? ?? const {}).cast<String, String>(),
    ),
  );

  final String id;
  final String displayName;
  final String platformRef;
  final AccountIdentity identity;
  final int createdAtMs;
  final int? lastScanAtMs;
  final int lastImported;
  final int lastSkipped;

  /// relative path -> "size:mtimeMs:sha256".
  final Map<String, String> hashes;

  ImportFolder copyWith({
    int? lastScanAtMs,
    int? lastImported,
    int? lastSkipped,
    Map<String, String>? hashes,
  }) => ImportFolder(
    id: id,
    displayName: displayName,
    platformRef: platformRef,
    identity: identity,
    createdAtMs: createdAtMs,
    lastScanAtMs: lastScanAtMs ?? this.lastScanAtMs,
    lastImported: lastImported ?? this.lastImported,
    lastSkipped: lastSkipped ?? this.lastSkipped,
    hashes: hashes ?? this.hashes,
  );

  Map<String, Object?> toJson() => {
    'id': id,
    'display_name': displayName,
    'platform_ref': platformRef,
    'origin': identity.origin.toString(),
    'user_id': identity.userId,
    'system_id': identity.systemId,
    'created_at_ms': createdAtMs,
    'last_scan_at_ms': lastScanAtMs,
    'last_imported': lastImported,
    'last_skipped': lastSkipped,
    'hashes': hashes,
  };
}

final class FolderImportFile {
  const FolderImportFile({
    required this.entry,
    required this.sha256,
    required this.mimeType,
  });

  final FolderEntry entry;
  final String sha256;
  final String mimeType;
}

final class FolderScanPreview {
  const FolderScanPreview({
    required this.folder,
    required this.newFiles,
    required this.alreadyInArchive,
    required this.skipped,
    required this.unreadable,
    required this.truncated,
  });

  final ImportFolder folder;
  final List<FolderImportFile> newFiles;

  /// Listed files that changed or vanished while they were being read.
  final int unreadable;

  /// Files the server already has (live or in Trash) or the queue already holds.
  final int alreadyInArchive;
  final FolderSkipped skipped;
  final bool truncated;

  int get newBytes => newFiles.fold(0, (sum, file) => sum + file.entry.size);
}

final class FolderImportController extends ChangeNotifier {
  FolderImportController({
    required this._source,
    required this._queue,
    required this._currentClient,
    required this._currentIdentity,
    required this._onUnauthorized,
  });

  static const settingPrefix = 'import_folder:';

  /// Folder files staged but not yet uploaded; bounds app storage use.
  static const stagingWindow = 20;
  static const _lookupBatch = 500;
  static const _waitingStates = {'queued', 'uploading'};
  static final _uuid = Uuid();

  final FolderSource _source;
  final ScanQueueStore _queue;
  final SuchiClient? Function() _currentClient;
  final AccountIdentity? Function() _currentIdentity;
  final Future<void> Function(ApiException error) _onUnauthorized;

  List<ImportFolder> _folders = const [];
  FolderImportPhase _phase = FolderImportPhase.idle;
  FolderScanPreview? _preview;
  String? _activeFolderId;
  int _progressDone = 0;
  int _progressTotal = 0;
  String? _errorMessage;
  bool _accessLost = false;
  bool _disposed = false;

  List<ImportFolder> get folders => _folders;
  FolderImportPhase get phase => _phase;
  FolderScanPreview? get preview => _preview;
  String? get activeFolderId => _activeFolderId;
  int get progressDone => _progressDone;
  int get progressTotal => _progressTotal;
  String? get errorMessage => _errorMessage;

  /// The last failure was lost folder access; the UI offers to pick again.
  bool get accessLost => _accessLost;
  bool get busy =>
      _phase != FolderImportPhase.idle && _phase != FolderImportPhase.preview;

  Future<void> load() async {
    final identity = _currentIdentity();
    _folders = identity == null ? const [] : await _storedFolders(identity);
    _notify();
  }

  /// Hides folder state when the signed-in account changes.
  void concealForIdentityTransition() {
    _folders = const [];
    _preview = null;
    _activeFolderId = null;
    _phase = FolderImportPhase.idle;
    _errorMessage = null;
    _accessLost = false;
    _notify();
  }

  /// Forgets every folder of [identity] and releases its platform access.
  /// Called when that account signs out or its pairing is revoked.
  Future<void> forgetAccount(AccountIdentity identity) async {
    for (final folder in await _storedFolders(identity)) {
      try {
        await _source.forget(folder.platformRef);
      } catch (_) {
        // Access may already be gone; the stored record is removed regardless.
      }
      await _queue.database.deleteSetting('$settingPrefix${folder.id}');
    }
    concealForIdentityTransition();
  }

  Future<void> addFolder() async {
    final identity = _currentIdentity();
    if (identity == null || busy) return;
    _clearError();
    final Handshake handshake;
    try {
      handshake = await _handshake();
    } on _FolderImportError catch (error) {
      _fail(error.message);
      return;
    }
    final PickedFolder? picked;
    try {
      picked = await _source.pick();
    } on FolderFailure catch (error) {
      _fail(error.message);
      return;
    }
    if (picked == null || _currentIdentity() != identity) return;
    final folder = ImportFolder(
      id: _uuid.v4(),
      displayName: picked.displayName,
      platformRef: picked.platformRef,
      identity: identity,
      createdAtMs: DateTime.now().toUtc().millisecondsSinceEpoch,
    );
    await _save(folder);
    await load();
    await _reportFolders();
    await _scan(folder, handshake);
  }

  Future<void> rescan(ImportFolder folder) async {
    if (busy) return;
    _clearError();
    try {
      await _scan(folder, await _handshake());
    } on _FolderImportError catch (error) {
      _fail(error.message);
    }
  }

  Future<void> removeFolder(ImportFolder folder) async {
    if (busy) return;
    try {
      await _source.forget(folder.platformRef);
    } catch (_) {
      // Access may already be gone; the stored record is removed regardless.
    }
    await _queue.database.deleteSetting('$settingPrefix${folder.id}');
    if (_preview?.folder.id == folder.id) dismissPreview();
    await load();
    await _reportFolders();
  }

  void dismissPreview() {
    _preview = null;
    _activeFolderId = null;
    _phase = FolderImportPhase.idle;
    _notify();
  }

  /// Stages the previewed files a window at a time. Files staged before the
  /// app closes keep uploading; the rest are picked up by the next rescan.
  Future<void> importPreview() async {
    final preview = _preview;
    final identity = _currentIdentity();
    if (preview == null || identity == null || busy) return;
    final folder = preview.folder;
    _setPhase(FolderImportPhase.importing, total: preview.newFiles.length);
    var imported = 0;
    var failed = 0;
    for (final file in preview.newFiles) {
      if (_currentIdentity() != identity || _disposed) return;
      await _waitForStagingRoom(identity);
      try {
        await _stageFile(folder, file, identity);
        imported++;
      } on FolderFailure catch (error) {
        if (error.accessLost) {
          _accessLost = true;
          _fail(error.message);
          return;
        }
        if (error.code == 'storage_full') {
          _fail(error.message);
          return;
        }
        failed++;
      } on QueueStageException catch (error) {
        if (error.code == 'storage_full') {
          _fail(error.message);
          return;
        }
        failed++;
      } catch (error) {
        debugPrint('folder_import.stage_failed error=$error');
        failed++;
      }
      _progressDone++;
      _notify();
    }
    final updated = folder.copyWith(
      lastImported: imported,
      lastSkipped: preview.skipped.total + preview.unreadable + failed,
    );
    await _save(updated);
    _preview = null;
    _activeFolderId = null;
    _phase = FolderImportPhase.idle;
    if (failed > 0) {
      _errorMessage = failed == 1
          ? '1 file could not be imported.'
          : '$failed files could not be imported.';
    }
    await load();
  }

  Future<void> _scan(ImportFolder folder, Handshake handshake) async {
    final identity = folder.identity;
    _activeFolderId = folder.id;
    _preview = null;
    _setPhase(FolderImportPhase.listing);
    try {
      final listing = await _source.list(
        folder.platformRef,
        handshake.uploadFormats.keys.toSet(),
      );
      _setPhase(FolderImportPhase.hashing, total: listing.entries.length);
      final hashes = <String, String>{};
      final files = <FolderImportFile>[];
      var unreadable = 0;
      for (final entry in listing.entries) {
        if (_currentIdentity() != identity || _disposed) return;
        final cacheKey = '${entry.size}:${entry.mtimeMs}:';
        final cached = folder.hashes[entry.relativePath];
        final String sha256;
        if (cached != null && cached.startsWith(cacheKey)) {
          sha256 = cached.substring(cacheKey.length);
        } else {
          try {
            sha256 = (await _source.hash(
              folder.platformRef,
              entry.entryRef,
            )).sha256;
          } on FolderFailure catch (error) {
            // One file changing mid-scan must not abort the whole folder.
            if (error.accessLost) rethrow;
            unreadable++;
            _progressDone++;
            _notify();
            continue;
          }
        }
        hashes[entry.relativePath] = '$cacheKey$sha256';
        final extension = path.extension(entry.relativePath).toLowerCase();
        files.add(
          FolderImportFile(
            entry: entry,
            sha256: sha256,
            mimeType: handshake.uploadFormats[extension]!,
          ),
        );
        _progressDone++;
        _notify();
      }

      _setPhase(FolderImportPhase.checking);
      final known = await _queuedHashes(identity);
      final unknown = {for (final file in files) file.sha256}.difference(known);
      final client = _requireClient();
      final batch = unknown.toList();
      for (var start = 0; start < batch.length; start += _lookupBatch) {
        final end = start + _lookupBatch > batch.length
            ? batch.length
            : start + _lookupBatch;
        known.addAll(await client.knownHashes(batch.sublist(start, end)));
      }
      if (_currentIdentity() != identity || _disposed) return;

      final seen = <String>{};
      final newFiles = [
        for (final file in files)
          if (!known.contains(file.sha256) && seen.add(file.sha256)) file,
      ];
      final scanned = folder.copyWith(
        lastScanAtMs: DateTime.now().toUtc().millisecondsSinceEpoch,
        hashes: hashes,
      );
      await _save(scanned);
      _preview = FolderScanPreview(
        folder: scanned,
        newFiles: List.unmodifiable(newFiles),
        alreadyInArchive: files.length - newFiles.length,
        skipped: listing.skipped,
        unreadable: unreadable,
        truncated: listing.truncated,
      );
      _phase = FolderImportPhase.preview;
      await load();
      await _reportFolders();
    } on FolderFailure catch (error) {
      _accessLost = error.accessLost;
      _fail(error.message);
    } on ApiException catch (error) {
      if (error.expiresSession) await _onUnauthorized(error);
      _fail(error.message);
    } on _FolderImportError catch (error) {
      _fail(error.message);
    } catch (error) {
      // Unexpected native or storage errors must not leave the screen busy.
      debugPrint('folder_import.scan_failed error=$error');
      _fail('The folder could not be read.');
    }
  }

  Future<void> _stageFile(
    ImportFolder folder,
    FolderImportFile file,
    AccountIdentity identity,
  ) async {
    final copy = await _source.copy(folder.platformRef, file.entry.entryRef);
    try {
      await _queue.stage(
        StageDocumentInput(
          sourceFile: File(copy.path),
          mimeType: file.mimeType,
          filename: path.basename(file.entry.relativePath),
          source: ScanSource.folder,
          pageCount: 1,
          sourceMtime: file.entry.mtimeMs >= 1000
              ? file.entry.mtimeMs ~/ 1000
              : null,
          identity: identity,
          expectedSize: copy.size,
          expectedSha256: copy.sha256,
        ),
      );
    } finally {
      try {
        await _source.discard(copy.path);
      } catch (_) {
        // Leftover temporary copies are purged when the app next starts.
      }
    }
  }

  Future<void> _waitForStagingRoom(AccountIdentity identity) async {
    bool hasRoom(List<ScanUpload> uploads) =>
        uploads
            .where(
              (upload) =>
                  upload.source == ScanSource.folder.name &&
                  _waitingStates.contains(upload.state) &&
                  queueUploadBelongsToIdentity(upload, identity),
            )
            .length <
        stagingWindow;
    if (hasRoom(await _queue.allUploads())) return;
    await _queue.watchUploads().firstWhere(hasRoom);
  }

  Future<Set<String>> _queuedHashes(AccountIdentity identity) async => {
    for (final upload in await _queue.allUploads())
      if (queueUploadBelongsToIdentity(upload, identity)) upload.sha256,
  };

  Future<Handshake> _handshake() async {
    final Handshake handshake;
    try {
      handshake = await _requireClient().handshake();
    } on ApiException catch (error) {
      throw _FolderImportError(error.message);
    }
    if (!handshake.supportsFolderImport) {
      throw const _FolderImportError(
        'Update your Suchi server to import folders.',
      );
    }
    return handshake;
  }

  SuchiClient _requireClient() {
    final client = _currentClient();
    if (client == null) {
      throw const _FolderImportError('Sign in to import folders.');
    }
    return client;
  }

  /// Sends folder names and scan times so the web app can list them. Failures
  /// are not shown: the next folder change or scan reports again.
  Future<void> _reportFolders() async {
    final client = _currentClient();
    final identity = _currentIdentity();
    if (client == null || identity == null) return;
    try {
      await client.reportFolders([
        for (final folder in await _storedFolders(identity))
          ReportedFolder(
            id: folder.id,
            name: folder.displayName,
            lastScanAtMs: folder.lastScanAtMs,
          ),
      ]);
    } on ApiException catch (error) {
      if (error.expiresSession) await _onUnauthorized(error);
      debugPrint('folder_import.report_failed code=${error.code}');
    }
  }

  Future<List<ImportFolder>> _storedFolders(AccountIdentity identity) async {
    final folders = <ImportFolder>[];
    for (final setting in await _queue.database.settingsWithPrefix(
      settingPrefix,
    )) {
      try {
        final folder = ImportFolder.fromJson(
          (jsonDecode(setting.value) as Map).cast<String, Object?>(),
        );
        if (folder.identity == identity) folders.add(folder);
      } catch (_) {
        debugPrint('folder_import.bad_record key=${setting.key}');
      }
    }
    folders.sort((a, b) => a.createdAtMs.compareTo(b.createdAtMs));
    return List.unmodifiable(folders);
  }

  Future<void> _save(ImportFolder folder) => _queue.database.setSetting(
    '$settingPrefix${folder.id}',
    jsonEncode(folder.toJson()),
  );

  void _setPhase(FolderImportPhase phase, {int total = 0}) {
    _phase = phase;
    _progressDone = 0;
    _progressTotal = total;
    _notify();
  }

  void _clearError() {
    _errorMessage = null;
    _accessLost = false;
  }

  void _fail(String message) {
    _errorMessage = message;
    _phase = FolderImportPhase.idle;
    _preview = null;
    _activeFolderId = null;
    _notify();
  }

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }
}

final class _FolderImportError implements Exception {
  const _FolderImportError(this.message);

  final String message;
}
