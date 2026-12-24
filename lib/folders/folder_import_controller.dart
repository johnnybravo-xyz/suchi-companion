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
import '../l10n/l10n.dart';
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
    this.autoImport = false,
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
    autoImport: json['auto_import'] == true,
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

  final bool autoImport;

  /// Relative path → "size:mtimeMs:sha256". An empty value marks a file
  /// present at opt-in without reading its contents or approving its upload.
  final Map<String, String> hashes;

  ImportFolder copyWith({
    int? lastScanAtMs,
    int? lastImported,
    int? lastSkipped,
    Map<String, String>? hashes,
    bool? autoImport,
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
    autoImport: autoImport ?? this.autoImport,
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
    'auto_import': autoImport,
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
    this._scheduleWatch,
    this._hasPermit,
  });

  static const settingPrefix = 'import_folder:';
  static const maxFolders = 50;
  static final _nameControls = RegExp(
    r'[\x00-\x1f\x7f-\x9f\ud800-\udfff]+',
    unicode: true,
  );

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
  final Future<void> Function(bool enabled)? _scheduleWatch;
  final Future<bool> Function(AccountIdentity identity)? _hasPermit;

  List<ImportFolder> _folders = const [];
  FolderImportPhase _phase = FolderImportPhase.idle;
  FolderScanPreview? _preview;
  String? _activeFolderId;
  int _progressDone = 0;
  int _progressTotal = 0;
  LocalizedMessage? _errorMessage;
  bool _reportRejected = false;
  bool _accessLost = false;
  bool _disposed = false;

  List<ImportFolder> get folders => _folders;
  FolderImportPhase get phase => _phase;
  FolderScanPreview? get preview => _preview;
  String? get activeFolderId => _activeFolderId;
  int get progressDone => _progressDone;
  int get progressTotal => _progressTotal;
  LocalizedMessage? get errorMessage => _errorMessage;
  bool get atFolderLimit => _folders.length >= maxFolders;

  LocalizedMessage? get reportError {
    if (_folders.length > maxFolders) {
      return (l10n) => l10n.foldersReportLimit(maxFolders);
    }
    if (_reportRejected) {
      return (l10n) => l10n.foldersReportRejected;
    }
    return null;
  }

  /// The last failure was lost folder access; the UI offers to pick again.
  bool get accessLost => _accessLost;
  bool get busy =>
      _phase != FolderImportPhase.idle && _phase != FolderImportPhase.preview;

  Future<void> load() async {
    final identity = _currentIdentity();
    final folders = identity == null
        ? const <ImportFolder>[]
        : await _storedFolders(identity);
    if (_disposed || _currentIdentity() != identity) return;
    _folders = folders;
    _notify();
  }

  bool get _watching => _folders.any((folder) => folder.autoImport);

  Future<void> setAutoImport(ImportFolder folder, bool enabled) async {
    if (busy || !_current(folder) || enabled == folder.autoImport) return;
    _clearError();
    _activeFolderId = folder.id;
    _setPhase(FolderImportPhase.listing);
    try {
      var hashes = folder.hashes;
      if (enabled) {
        // Files already present when watching starts require manual review.
        final handshake = await _handshake();
        if (!_current(folder)) return;
        final listing = await _source.list(
          folder.platformRef,
          handshake.uploadFormats.keys.toSet(),
        );
        if (!_current(folder)) return;
        if (listing.truncated) {
          throw _FolderImportError((l10n) => l10n.foldersChooseSmaller);
        }
        hashes = {
          for (final entry in listing.entries)
            entry.relativePath: folder.hashes[entry.relativePath] ?? '',
          for (final path in listing.unavailablePaths) path: '',
        };
        if (!_watching) await _scheduleWatch?.call(true);
      }
      if (!_current(folder)) return;
      await _update(folder.copyWith(autoImport: enabled, hashes: hashes));
      if (!enabled && _preview?.folder.id == folder.id) _preview = null;
      await load();
      if (!enabled && !_watching) await stopWatching();
    } on FolderFailure catch (error) {
      if (!_current(folder)) return;
      _accessLost = error.accessLost;
      _errorMessage = _folderFailure(error.code);
    } on _FolderImportError catch (error) {
      if (_current(folder)) _errorMessage = error.message;
    } catch (_) {
      if (_current(folder)) {
        _errorMessage = (l10n) => l10n.foldersChangeFailed;
      }
    } finally {
      if (_current(folder)) {
        _activeFolderId = _preview?.folder.id;
        _setPhase(
          _preview == null ? FolderImportPhase.idle : FolderImportPhase.preview,
        );
      }
    }
  }

  Future<void> stopWatching() async {
    try {
      await _scheduleWatch?.call(false);
    } catch (_) {
      // A pending wake still needs consent and an active account permit.
    }
  }

  bool _current(ImportFolder folder) =>
      !_disposed && _currentIdentity() == folder.identity;

  /// Foreground and headless checks share one scan lease, separate from
  /// uploads so that a transfer never blocks discovery (or vice versa).
  Future<void> checkWatchedFolders({
    Handshake? handshake,
    bool restore = false,
  }) async {
    final identity = _currentIdentity();
    if (identity == null || busy || _preview != null || _disposed) return;
    final database = _queue.database;
    final owner = _uuid.v4();
    const key = 'folder_watch_lease';
    var acquired = false;
    var started = false;
    try {
      await load();
      if (identity != _currentIdentity() || _disposed || !_watching) return;
      if (restore) {
        try {
          await _scheduleWatch?.call(true);
        } catch (_) {
          _errorMessage = (l10n) => l10n.foldersBackgroundUnavailable;
        }
      }
      final now = DateTime.now().millisecondsSinceEpoch;
      acquired = await database.tryAcquireUploadLease(
        key: key,
        owner: owner,
        nowMs: now,
        expiresAtMs: now + const Duration(minutes: 5).inMilliseconds,
      );
      if (!acquired ||
          busy ||
          _preview != null ||
          _disposed ||
          identity != _currentIdentity()) {
        return;
      }
      started = true;
      _setPhase(FolderImportPhase.checking);
      final profile = handshake ?? await _handshake();
      if (!profile.supportsFolderImport) return;
      for (final folder in await _storedFolders(identity)) {
        if (!folder.autoImport) continue;
        if (!_current(folder) || !await _permitted(identity)) return;
        await _scan(folder, profile, automatic: true);
      }
    } on _FolderImportError catch (error) {
      if (identity == _currentIdentity()) _fail(error.message);
    } catch (_) {
      if (identity == _currentIdentity()) {
        _fail((l10n) => l10n.foldersCheckFailed);
      }
    } finally {
      if (acquired) {
        if (started && !_disposed && identity == _currentIdentity() && busy) {
          _activeFolderId = null;
          _setPhase(FolderImportPhase.idle);
        }
        await database.releaseUploadLease(owner, key: key);
      }
    }
  }

  Future<bool> _permitted(AccountIdentity identity) async =>
      await _hasPermit?.call(identity) ?? true;

  /// Hides folder state when the signed-in account changes.
  void concealForIdentityTransition() {
    _folders = const [];
    _reportRejected = false;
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
    if (identity == null || busy || _disposed) return;
    _clearError();
    _setPhase(FolderImportPhase.checking);
    try {
      // The screen can open before its first load finishes. Count only this
      // account's saved folders, before asking for a new platform grant.
      await load();
      if (_disposed || _currentIdentity() != identity || atFolderLimit) return;
      await _handshake();
      if (_disposed || _currentIdentity() != identity) return;
      final picked = await _source.pick();
      if (picked == null || _disposed || _currentIdentity() != identity) return;
      final folder = ImportFolder(
        id: _uuid.v4(),
        displayName: picked.displayName,
        platformRef: picked.platformRef,
        identity: identity,
        createdAtMs: DateTime.now().toUtc().millisecondsSinceEpoch,
      );
      await _save(folder);
      if (!_current(folder)) return;
      await load();
      if (_current(folder)) await _reportFolders();
    } on _FolderImportError catch (error) {
      if (_currentIdentity() == identity) _errorMessage = error.message;
    } on FolderFailure catch (error) {
      if (_currentIdentity() == identity) {
        _errorMessage = _folderFailure(error.code);
      }
    } finally {
      if (!_disposed && _currentIdentity() == identity) {
        _setPhase(
          _preview == null ? FolderImportPhase.idle : FolderImportPhase.preview,
        );
      }
    }
  }

  Future<void> rescan(ImportFolder folder) async {
    if (busy || !_current(folder) || !folder.autoImport) return;
    _clearError();
    _activeFolderId = folder.id;
    _setPhase(FolderImportPhase.checking);
    try {
      await _scan(folder, await _handshake());
    } on _FolderImportError catch (error) {
      if (_current(folder)) _fail(error.message);
    }
  }

  Future<void> removeFolder(ImportFolder folder) async {
    if (busy || !_current(folder)) return;
    await _queue.database.deleteSetting('$settingPrefix${folder.id}');
    try {
      await _source.forget(folder.platformRef);
    } catch (_) {
      // Access may already be gone; the stored record is removed regardless.
    }
    if (!_current(folder)) return;
    if (_activeFolderId == folder.id) {
      _clearError();
      dismissPreview();
    }
    await load();
    if (!_current(folder)) return;
    if (folder.autoImport && !_watching) await stopWatching();
    if (_current(folder)) await _reportFolders();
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
    final folder = _folders.where((f) => f.id == preview.folder.id).firstOrNull;
    if (folder == null || !_current(folder) || !folder.autoImport) return;
    await _importFiles(
      folder,
      preview.newFiles,
      preview.skipped.total + preview.unreadable,
    );
  }

  Future<void> _importFiles(
    ImportFolder folder,
    List<FolderImportFile> files,
    int skipped, {
    Map<String, String>? automaticHashes,
  }) async {
    final identity = folder.identity;
    final expected = automaticHashes == null
        ? null
        : jsonEncode(folder.toJson());
    _setPhase(FolderImportPhase.importing, total: files.length);
    var imported = 0;
    var failed = 0;
    for (final file in files) {
      if (!_current(folder)) return;
      if (automaticHashes == null) {
        await _waitForStagingRoom(identity);
      } else if (!_hasRoom(await _queue.allUploads(), identity)) {
        break;
      }
      if (!_current(folder)) return;
      try {
        if (!await _stageFile(folder, file, expected: expected)) return;
        if (automaticHashes != null) {
          final entry = file.entry;
          automaticHashes[entry.relativePath] =
              '${entry.size}:${entry.mtimeMs}:${file.sha256}';
        }
        imported++;
      } on FolderFailure catch (error) {
        if (error.accessLost || error.code == 'storage_full') {
          _accessLost = error.accessLost;
          _fail(_folderFailure(error.code));
          return;
        }
        failed++;
      } on QueueStageException catch (error) {
        if (error.code == 'storage_full') {
          _fail((l10n) => l10n.storageFull);
          return;
        }
        failed++;
      } catch (_) {
        failed++;
      }
      _progressDone++;
      _notify();
    }
    if (!_current(folder)) return;
    final updated = folder.copyWith(
      lastImported: imported,
      lastSkipped: skipped + failed,
      hashes: automaticHashes,
      lastScanAtMs: DateTime.now().millisecondsSinceEpoch,
    );
    await _update(updated, expected: expected);
    if (!_current(folder)) return;
    _preview = null;
    _activeFolderId = null;
    if (automaticHashes == null) _phase = FolderImportPhase.idle;
    if (failed > 0) {
      _errorMessage = (l10n) => l10n.foldersImportFailed(failed);
    }
    await load();
  }

  Future<void> _scan(
    ImportFolder folder,
    Handshake handshake, {
    bool automatic = false,
  }) async {
    if (!_current(folder)) return;
    final identity = folder.identity;
    _activeFolderId = folder.id;
    _preview = null;
    _clearError();
    _setPhase(FolderImportPhase.listing);
    try {
      final listing = await _source.list(
        folder.platformRef,
        handshake.uploadFormats.keys.toSet(),
      );
      if (!_current(folder)) return;
      if (automatic && listing.truncated) {
        throw _FolderImportError((l10n) => l10n.foldersChooseSmaller);
      }
      _setPhase(FolderImportPhase.hashing, total: listing.entries.length);
      final hashes = <String, String>{
        if (listing.truncated) ...folder.hashes,
        for (final name in listing.unavailablePaths)
          if (!automatic || folder.hashes.containsKey(name))
            name: folder.hashes[name] ?? '',
      };
      final files = <FolderImportFile>[];
      var unreadable = 0;
      for (final entry in listing.entries) {
        if (_currentIdentity() != identity || _disposed) return;
        final cacheKey = '${entry.size}:${entry.mtimeMs}:';
        final cached = folder.hashes[entry.relativePath];
        if (automatic && cached != null) {
          hashes[entry.relativePath] = cached;
          continue;
        }
        // Don't hash a whole backlog when there are only a few staging slots.
        if (automatic && files.length >= stagingWindow) continue;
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
            if (!automatic) hashes[entry.relativePath] = '';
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

      if (!_current(folder)) return;
      _setPhase(FolderImportPhase.checking);
      final known = await _queuedHashes(identity);
      if (!_current(folder)) return;
      final unknown = {for (final file in files) file.sha256}.difference(known);
      final client = _requireClient();
      final batch = unknown.toList();
      for (var start = 0; start < batch.length; start += _lookupBatch) {
        final end = start + _lookupBatch > batch.length
            ? batch.length
            : start + _lookupBatch;
        known.addAll(await client.knownHashes(batch.sublist(start, end)));
        if (!_current(folder)) return;
      }
      final seen = <String>{};
      final newFiles = [
        for (final file in files)
          if (!known.contains(file.sha256) && seen.add(file.sha256)) file,
      ];
      if (automatic) {
        // Commit only known or successfully staged paths. Leave failed and
        // over-window files eligible for the next background check.
        for (final file in files) {
          if (!known.contains(file.sha256)) {
            hashes.remove(file.entry.relativePath);
          }
        }
        await _importFiles(
          folder,
          newFiles,
          listing.skipped.total + unreadable,
          automaticHashes: hashes,
        );
        if (_current(folder)) await _reportFolders();
        return;
      }
      final scanned = folder.copyWith(
        lastScanAtMs: DateTime.now().toUtc().millisecondsSinceEpoch,
        hashes: hashes,
      );
      await _update(scanned);
      if (!_current(folder)) return;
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
      if (!_current(folder)) return;
      _accessLost = error.accessLost;
      _fail(_folderFailure(error.code));
    } on ApiException catch (error) {
      if (!_current(folder)) return;
      if (error.expiresSession) await _onUnauthorized(error);
      if (_current(folder)) _fail((l10n) => l10n.apiMessage(error));
    } on _FolderImportError catch (error) {
      if (_current(folder)) _fail(error.message);
    } catch (_) {
      if (_current(folder)) _fail((l10n) => l10n.foldersReadFailed);
    }
  }

  Future<bool> _stageFile(
    ImportFolder folder,
    FolderImportFile file, {
    required String? expected,
  }) async {
    final copy = await _source.copy(folder.platformRef, file.entry.entryRef);
    try {
      if (expected != null &&
          (!await _permitted(folder.identity) ||
              await _queue.database.setting('$settingPrefix${folder.id}') !=
                  expected)) {
        return false;
      }
      if (!_current(folder)) return false;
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
          identity: folder.identity,
          expectedSize: file.entry.size,
          expectedSha256: file.sha256,
        ),
      );
      return true;
    } finally {
      try {
        await _source.discard(copy.path);
      } catch (_) {
        // Leftover temporary copies are purged when the app next starts.
      }
    }
  }

  bool _hasRoom(List<ScanUpload> uploads, AccountIdentity identity) =>
      uploads
          .where(
            (upload) =>
                upload.source == ScanSource.folder.name &&
                _waitingStates.contains(upload.state) &&
                queueUploadBelongsToIdentity(upload, identity),
          )
          .length <
      stagingWindow;

  Future<void> _waitForStagingRoom(AccountIdentity identity) async {
    if (_hasRoom(await _queue.allUploads(), identity)) return;
    await _queue.watchUploads().firstWhere(
      (uploads) => _hasRoom(uploads, identity),
    );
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
      throw _FolderImportError((l10n) => l10n.apiMessage(error));
    }
    if (!handshake.supportsFolderImport) {
      throw _FolderImportError((l10n) => l10n.foldersUpdateServer);
    }
    return handshake;
  }

  SuchiClient _requireClient() {
    final client = _currentClient();
    if (client == null) {
      throw _FolderImportError((l10n) => l10n.foldersSignIn);
    }
    return client;
  }

  /// Keep the original picker label locally. The web API limits the name to
  /// 255 UTF-8 bytes, which can end partway through a Unicode character.
  static String _reportName(String displayName) {
    final name = displayName.replaceAll(_nameControls, ' ').trim();
    if (name.isEmpty) return 'Folder';
    if (name.length * 3 <= 255) return name;
    final bytes = utf8.encode(name);
    if (bytes.length <= 255) return name;
    var end = 255;
    while ((bytes[end] & 0xc0) == 0x80) {
      end--;
    }
    return utf8.decoder.convert(bytes, 0, end).trimRight();
  }

  /// PUT replaces the whole list. Never send a partial snapshot, even for
  /// accounts that already had more folders before the limit was enforced.
  Future<void> _reportFolders() async {
    final client = _currentClient();
    final identity = _currentIdentity();
    if (client == null || identity == null || _disposed) return;
    final folders = await _storedFolders(identity);
    if (_disposed ||
        _currentIdentity() != identity ||
        folders.length > maxFolders) {
      return;
    }
    try {
      await client.reportFolders([
        for (final folder in folders)
          ReportedFolder(
            id: folder.id,
            name: _reportName(folder.displayName),
            lastScanAtMs: (folder.lastScanAtMs ?? 0) >= 1000
                ? folder.lastScanAtMs
                : null,
          ),
      ]);
      if (_reportRejected && !_disposed && _currentIdentity() == identity) {
        _reportRejected = false;
        _notify();
      }
    } on ApiException catch (error) {
      if (_disposed || _currentIdentity() != identity) return;
      if (error.expiresSession) await _onUnauthorized(error);
      if (error.statusCode == 400) {
        _reportRejected = true;
        _notify();
      }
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

  Future<void> _update(ImportFolder folder, {String? expected}) =>
      _queue.database.transaction(() async {
        final stored = await _queue.database.setting(
          '$settingPrefix${folder.id}',
        );
        if (stored == null || !_current(folder)) return;
        if (expected != null && stored != expected) return;
        await _save(folder);
      });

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

  void _fail(LocalizedMessage message) {
    _errorMessage = message;
    _phase = FolderImportPhase.idle;
    _preview = null;
    if (!_accessLost) _activeFolderId = null;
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

LocalizedMessage _folderFailure(String code) =>
    (l10n) => switch (code) {
      'folder_access_lost' => l10n.foldersAccessLost,
      'folder_pick_busy' => l10n.foldersPickBusy,
      'folder_pick_unavailable' => l10n.foldersPickUnavailable,
      'folder_pick_failed' => l10n.foldersPickFailed,
      'bad_folder_request' => l10n.foldersInvalidRequest,
      'payload_too_large' => l10n.payloadLimit,
      'folder_unavailable' => l10n.foldersUnavailable,
      'storage_full' => l10n.foldersFreeStorage,
      _ => l10n.foldersReadFailed,
    };

final class _FolderImportError implements Exception {
  const _FolderImportError(this.message);

  final LocalizedMessage message;
}
