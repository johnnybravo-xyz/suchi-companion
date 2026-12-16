import 'package:flutter/services.dart';

const folderChannelName = 'page.suchi.companion/folders';

final RegExp _sha256Pattern = RegExp(r'^[0-9a-f]{64}$');

class PickedFolder {
  const PickedFolder({required this.platformRef, required this.displayName});

  /// Android tree URI or base64 iOS bookmark. Opaque to Dart.
  final String platformRef;
  final String displayName;
}

class FolderEntry {
  const FolderEntry({
    required this.entryRef,
    required this.relativePath,
    required this.size,
    required this.mtimeMs,
  });

  final String entryRef;
  final String relativePath;
  final int size;
  final int mtimeMs;
}

class FolderSkipped {
  const FolderSkipped({
    this.hidden = 0,
    this.unsupported = 0,
    this.tooLarge = 0,
    this.notDownloaded = 0,
  });

  final int hidden;
  final int unsupported;
  final int tooLarge;
  final int notDownloaded;

  int get total => hidden + unsupported + tooLarge + notDownloaded;
}

class FolderListing {
  const FolderListing({
    required this.entries,
    required this.skipped,
    required this.truncated,
    this.unavailablePaths = const [],
  });

  final List<FolderEntry> entries;
  final FolderSkipped skipped;
  final bool truncated;
  final List<String> unavailablePaths;
}

class FolderFileCopy {
  const FolderFileCopy({
    required this.path,
    required this.sha256,
    required this.size,
  });

  final String path;
  final String sha256;
  final int size;
}

class FolderFailure implements Exception {
  const FolderFailure({
    required this.code,
    required this.message,
    required this.retryable,
  });

  final String code;
  final String message;
  final bool retryable;

  bool get accessLost => code == 'folder_access_lost';

  @override
  String toString() => message;
}

/// Native access to user-picked folders. Tests substitute a fake.
abstract interface class FolderSource {
  Future<PickedFolder?> pick();
  Future<FolderListing> list(String platformRef, Set<String> extensions);
  Future<({String sha256, int size})> hash(String platformRef, String entryRef);
  Future<FolderFileCopy> copy(String platformRef, String entryRef);
  Future<void> discard(String path);
  Future<void> forget(String platformRef);
}

class FolderBridge implements FolderSource {
  FolderBridge({MethodChannel? channel})
    : _channel = channel ?? const MethodChannel(folderChannelName);

  final MethodChannel _channel;

  @override
  Future<PickedFolder?> pick() async {
    final value = await _invoke('pick');
    if (value == null) return null;
    final map = _map(value);
    return PickedFolder(
      platformRef: _string(map, 'platform_ref'),
      displayName: _string(map, 'display_name'),
    );
  }

  @override
  Future<FolderListing> list(String platformRef, Set<String> extensions) async {
    final map = _map(
      await _invoke('list', {
        'platform_ref': platformRef,
        'extensions': extensions.toList(),
      }),
    );
    final entries = map['entries'];
    final skipped = map['skipped'];
    if (entries is! List || skipped is! Map || map['truncated'] is! bool) {
      throw const FormatException('Folder listing is invalid.');
    }
    return FolderListing(
      entries: List.unmodifiable(
        entries.map((value) {
          final entry = _map(value);
          return FolderEntry(
            entryRef: _string(entry, 'entry_ref'),
            relativePath: _string(entry, 'relative_path'),
            size: _int(entry, 'size'),
            mtimeMs: _int(entry, 'mtime_ms'),
          );
        }),
      ),
      skipped: FolderSkipped(
        hidden: _int(skipped, 'hidden'),
        unsupported: _int(skipped, 'unsupported'),
        tooLarge: _int(skipped, 'too_large'),
        notDownloaded: _int(skipped, 'not_downloaded'),
      ),
      truncated: map['truncated'] as bool,
      unavailablePaths: (map['unavailable_paths'] as List? ?? const [])
          .cast<String>(),
    );
  }

  @override
  Future<({String sha256, int size})> hash(
    String platformRef,
    String entryRef,
  ) async {
    final map = _map(
      await _invoke('hash', {
        'platform_ref': platformRef,
        'entry_ref': entryRef,
      }),
    );
    return (sha256: _sha256(map), size: _int(map, 'size'));
  }

  @override
  Future<FolderFileCopy> copy(String platformRef, String entryRef) async {
    final map = _map(
      await _invoke('copy', {
        'platform_ref': platformRef,
        'entry_ref': entryRef,
      }),
    );
    return FolderFileCopy(
      path: _string(map, 'path'),
      sha256: _sha256(map),
      size: _int(map, 'size'),
    );
  }

  @override
  Future<void> discard(String path) => _invoke('discard', {'path': path});

  @override
  Future<void> forget(String platformRef) =>
      _invoke('forget', {'platform_ref': platformRef});

  Future<Object?> _invoke(
    String method, [
    Map<String, Object?>? arguments,
  ]) async {
    try {
      return await _channel.invokeMethod<Object?>(method, arguments);
    } on PlatformException catch (error) {
      final details = error.details;
      throw FolderFailure(
        code: error.code,
        message: error.message ?? 'The folder could not be read.',
        retryable: details is Map && details['retryable'] == true,
      );
    } on MissingPluginException {
      throw const FolderFailure(
        code: 'folder_unavailable',
        message: 'Folder import is not available on this device.',
        retryable: false,
      );
    }
  }

  static Map<Object?, Object?> _map(Object? value) {
    if (value is! Map) {
      throw const FormatException('Folder response is invalid.');
    }
    return value;
  }

  static String _string(Map<Object?, Object?> map, String key) {
    final value = map[key];
    if (value is! String || value.isEmpty) {
      throw FormatException('Folder response $key is invalid.');
    }
    return value;
  }

  static int _int(Map<Object?, Object?> map, String key) {
    final value = map[key];
    if (value is! int || value < 0) {
      throw FormatException('Folder response $key is invalid.');
    }
    return value;
  }

  static String _sha256(Map<Object?, Object?> map) {
    final value = _string(map, 'sha256');
    if (!_sha256Pattern.hasMatch(value)) {
      throw const FormatException('Folder response sha256 is invalid.');
    }
    return value;
  }
}
