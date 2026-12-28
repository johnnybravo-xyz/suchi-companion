import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' as crypto;
import 'package:http/http.dart' as http;
import 'package:http/io_client.dart';
import 'package:http_parser/http_parser.dart';

import 'api_error.dart';
import 'api_models.dart';
import '../scan/payload_mime.dart';

sealed class ThumbnailResult {
  const ThumbnailResult();
}

final class ThumbnailImage extends ThumbnailResult {
  const ThumbnailImage({required this.bytes, required this.etag});

  final Uint8List bytes;
  final String? etag;
}

final class ThumbnailGated extends ThumbnailResult {
  const ThumbnailGated({required this.sensitivity});

  final String sensitivity;
}

final class ThumbnailUnavailable extends ThumbnailResult {
  const ThumbnailUnavailable();
}

final class DocumentDownload {
  const DocumentDownload({
    required this.mimeType,
    required this.byteSize,
    required this.sha256,
  });

  final String mimeType;
  final int byteSize;
  final String sha256;
}

enum ReviewDecision { accept, dismiss }

typedef SuchiClientFactory = SuchiClient Function(Uri origin, String? token);

final class SuchiClient {
  SuchiClient({required this.origin, this.token, http.Client? httpClient})
    : assert(origin.path.isEmpty),
      _http = httpClient ?? http.Client(),
      _ownsClient = httpClient == null;

  SuchiClient._pinned(this.origin, this.token, String pin)
    : _http = _pinnedTransport(origin, pin),
      _ownsClient = true;

  static SuchiClientFactory forPairing(
    String? pin,
    SuchiClientFactory standard,
  ) => pin == null
      ? standard
      : (origin, token) => SuchiClient._pinned(origin, token, pin);

  static http.Client _pinnedTransport(Uri origin, String pin) {
    if (origin.scheme != 'https') throw const FormatException();
    // An empty trust store forces even a publicly trusted replacement to
    // pass the pairing check before the HTTP request can leave the device.
    final client = HttpClient(
      context: SecurityContext(withTrustedRoots: false),
    );
    client.badCertificateCallback = (certificate, host, port) {
      final now = DateTime.now();
      if (host != origin.host ||
          port != origin.port ||
          now.isBefore(certificate.startValidity) ||
          !now.isBefore(certificate.endValidity) ||
          crypto.sha256.convert(certificate.der).toString() != pin) {
        // Only an observed certificate mismatch warrants re-pairing. A
        // handshake interrupted before this callback is a network failure.
        throw const ApiException(
          kind: ApiFailureKind.rejected,
          code: 'pairing_certificate',
          message: 'Could not verify the paired server certificate.',
        );
      }
      return true;
    };
    return IOClient(client);
  }

  static const _tlsError = ApiException(
    kind: ApiFailureKind.network,
    message: 'Could not establish a secure connection to Suchi.',
  );

  static const _jsonBodyLimit = 8 * 1024 * 1024;
  static const _mobileContract = 'suchi-companion-v1';
  static const _imageBodyLimit = 16 * 1024 * 1024;
  static const _authTimeout = Duration(seconds: 10);
  static const _readTimeout = Duration(seconds: 20);

  final Uri origin;
  final String? token;
  final http.Client _http;
  final bool _ownsClient;

  Future<Handshake> handshake() async {
    final response = await _request(
      'GET',
      '/api/handshake',
      authenticated: false,
      timeout: _authTimeout,
    );
    final handshake = _parseSuccess(response, Handshake.fromJson);
    final contracts = handshake.mobileContracts;
    if (handshake.product != 'suchi' ||
        (contracts != null && !contracts.contains(_mobileContract))) {
      throw ApiException(
        kind: ApiFailureKind.incompatibleServer,
        message: 'This Suchi server is not compatible with this app.',
        statusCode: response.statusCode,
        requestId: response.requestId,
      );
    }
    return handshake;
  }

  Future<String> exchangePassword({
    required String email,
    required String password,
    String? twoFactorCode,
  }) async {
    final response = await _request(
      'POST',
      '/api/token/',
      authenticated: false,
      timeout: _authTimeout,
      jsonBody: {
        'email': email,
        'password': password,
        if (twoFactorCode != null && twoFactorCode.trim().isNotEmpty)
          'two_factor_code': twoFactorCode.trim(),
      },
    );
    return _loginToken(response);
  }

  Future<String> exchangePairingCode(
    String code, {
    required String deviceName,
  }) async {
    final response = await _request(
      'POST',
      '/api/mobile/pairing/exchange',
      authenticated: false,
      timeout: _authTimeout,
      jsonBody: {'code': code, 'device_name': deviceName.trim()},
    );
    return _loginToken(response);
  }

  String _loginToken(_ApiResponse response) {
    final json = _parseSuccess(
      response,
      (value) => _asObject(value, 'login response'),
    );
    final value = json['token'];
    if (value is! String || !_validToken(value)) {
      throw ApiException(
        kind: ApiFailureKind.malformedResponse,
        message: 'Suchi returned an invalid login token.',
        statusCode: response.statusCode,
        requestId: response.requestId,
      );
    }
    return value;
  }

  Future<UserSelf> whoAmI() async {
    final response = await _request(
      'GET',
      '/api/whoami',
      timeout: _authTimeout,
    );
    return _parseSuccess(response, UserSelf.fromJson);
  }

  /// Returns the subset of [hashes] the signed-in user already owns in this
  /// system, live or trashed. At most 500 hashes per call.
  Future<Set<String>> knownHashes(List<String> hashes) async {
    if (hashes.isEmpty ||
        hashes.length > 500 ||
        hashes.any((hash) => !RegExp(r'^[0-9a-f]{64}$').hasMatch(hash))) {
      throw const ApiException(
        kind: ApiFailureKind.rejected,
        message: 'The file checksums are invalid.',
      );
    }
    final response = await _request(
      'POST',
      '/api/documents/hash-lookup',
      jsonBody: {'sha256': hashes},
      timeout: _readTimeout,
    );
    return _parseSuccess(response, (value) {
      final known = value is Map ? value['known'] : null;
      if (known is! List || known.any((hash) => !hashes.contains(hash))) {
        throw const ApiFormatException('hash-lookup.known is invalid');
      }
      return known.cast<String>().toSet();
    });
  }

  /// Replaces the folders this pairing reports for the web app's Watched
  /// folders list. Only folder names and scan times leave the device.
  Future<void> reportFolders(List<ReportedFolder> folders) async {
    await _request(
      'PUT',
      '/api/device-folders',
      jsonBody: {
        'folders': [
          for (final folder in folders)
            {
              'id': folder.id,
              'name': folder.name,
              'last_scan_at': folder.lastScanAtMs == null
                  ? null
                  : folder.lastScanAtMs! ~/ 1000,
            },
        ],
      },
      timeout: _readTimeout,
      expectedStatuses: const {204},
    );
  }

  Future<void> logout() async {
    await _request(
      'POST',
      '/api/logout',
      timeout: _authTimeout,
      expectedStatuses: const {204},
    );
  }

  Future<PageEnvelope<DocumentSummary>> listDocuments({
    int page = 1,
    int pageSize = 50,
    String ordering = '-created_at',
    int? jdCategoryId,
    int? splitOriginId,
    bool trashed = false,
    SavedViewFilter? savedViewFilter,
    bool activeShareLinks = false,
  }) async {
    final query = <String, String>{
      'page': '$page',
      'page_size': '$pageSize',
      'ordering': ordering,
      if (jdCategoryId != null) 'jd_category_id': '$jdCategoryId',
      if (splitOriginId != null) 'split_origin_id': '$splitOriginId',
      if (trashed) 'trashed': '1',
      if (activeShareLinks) 'share_link': 'active',
      ...?savedViewFilter?.queryParameters,
    };
    final response = await _request(
      'GET',
      '/api/documents/',
      query: query,
      timeout: _readTimeout,
    );
    final result = _parseSuccess(
      response,
      (value) => PageEnvelope.fromJson(value, DocumentSummary.fromJson),
    );
    if (splitOriginId != null &&
        result.results.any((item) => item.splitOriginId != splitOriginId)) {
      throw _malformed(
        response,
        'Suchi returned a document from the wrong split upload.',
      );
    }
    return result;
  }

  Future<CreatedShareLink> createShareLink({
    required int documentId,
    required String label,
    required ShareVisibility visibility,
    required int expiresInSeconds,
    required String password,
  }) async {
    final boundedLabel = _truncateUtf8(label, 200);
    if (documentId <= 0 ||
        (visibility == ShareVisibility.public && expiresInSeconds == 0) ||
        !const {0, 86400, 604800, 2592000}.contains(expiresInSeconds) ||
        utf8.encode(password).length > 1024) {
      throw const ApiException(
        kind: ApiFailureKind.rejected,
        message: 'The share link options are invalid.',
      );
    }
    final response = await _request(
      'POST',
      '/api/share_links/',
      jsonBody: {
        'doc_ids': [documentId],
        'label': boundedLabel,
        'visibility': visibility.name,
        'expires_in_sec': expiresInSeconds,
        'password': password,
      },
      timeout: _readTimeout,
      expectedStatuses: const {201},
    );
    return _parseSuccess(response, (value) {
      final json = _asObject(value, 'created share link');
      final expiry = json['expires_at'];
      if (json['visibility'] != visibility.name ||
          expiry is! int ||
          (expiresInSeconds == 0 ? expiry != 0 : expiry <= 0)) {
        throw const ApiFormatException(
          'Suchi returned different link options.',
        );
      }
      return CreatedShareLink.fromJson(json, origin: origin);
    });
  }

  Future<PageEnvelope<SavedView>> listSavedViews({
    int page = 1,
    int pageSize = 100,
  }) async {
    final response = await _request(
      'GET',
      '/api/saved_views/',
      query: {'include': 'shared', 'page': '$page', 'page_size': '$pageSize'},
      timeout: _readTimeout,
    );
    return _parseSuccess(
      response,
      (value) => PageEnvelope.fromJson(value, SavedView.fromJson),
    );
  }

  Future<int> createSavedView({
    required String name,
    required String filterJson,
    required int position,
  }) async {
    final response = await _request(
      'POST',
      '/api/saved_views/',
      jsonBody: {
        'name': name,
        'filter_json': filterJson,
        'display': 'list',
        'position': position,
        'shared': false,
      },
      timeout: _readTimeout,
      expectedStatuses: const {201},
    );
    return _parseSuccess(response, (value) {
      if (value is! Map<String, dynamic>) {
        throw const ApiFormatException(
          'saved view create response must be an object',
        );
      }
      final id = value['id'];
      if (id is! int || id <= 0) {
        throw const ApiFormatException('saved view create id must be positive');
      }
      return id;
    });
  }

  Future<void> deleteSavedView(int id) async {
    await _request(
      'DELETE',
      '/api/saved_views/$id',
      timeout: _readTimeout,
      expectedStatuses: const {204},
    );
  }

  Future<List<DocumentSummary>> splitDocuments(int originId) async {
    final children = <DocumentSummary>[];
    var page = 1;
    while (true) {
      final response = await listDocuments(
        page: page,
        pageSize: 200,
        splitOriginId: originId,
      );
      children.addAll(response.results);
      if (children.length >= response.count) return children;
      if (response.results.isEmpty || page >= 50) {
        throw const ApiException(
          kind: ApiFailureKind.malformedResponse,
          message: 'Suchi returned incomplete split-document results.',
        );
      }
      page++;
    }
  }

  Future<DocumentDetail> document(int id) async {
    final response = await _request(
      'GET',
      '/api/documents/$id',
      query: const {'include_content': '0'},
      timeout: _readTimeout,
    );
    final result = _parseSuccess(response, DocumentDetail.fromJson);
    if (result.id != id) {
      throw _malformed(response, 'Suchi returned the wrong document.');
    }
    return result;
  }

  Future<({String text, String sensitivity})> documentText(int id) async {
    final response = await _request(
      'GET',
      '/api/documents/$id',
      query: const {'include_content': '1'},
      timeout: _readTimeout,
    );
    final json = _decodeSuccessJson(response);
    if (json is! Map<String, dynamic> ||
        json['id'] is! int ||
        json['id'] != id ||
        json['content'] is! String ||
        !const {
          null,
          '',
          'public',
          'internal',
          'confidential',
          'restricted',
        }.contains(json['sensitivity'])) {
      throw _malformed(response, 'Suchi returned invalid document text.');
    }
    return (
      text: json['content'] as String,
      sensitivity: json['sensitivity'] as String? ?? '',
    );
  }

  Future<PageEnvelope<SearchHit>> search({
    required String query,
    String? language,
    int page = 1,
    int pageSize = 25,
  }) async {
    final response = await _request(
      'GET',
      '/api/search/',
      query: {
        'q': query,
        'lang': ?language,
        'page': '$page',
        'page_size': '$pageSize',
      },
      timeout: _readTimeout,
    );
    return _parseSuccess(
      response,
      (value) => PageEnvelope.fromJson(value, SearchHit.fromJson),
    );
  }

  Future<Map<String, int>> languages() async {
    final response = await _request(
      'GET',
      '/api/languages/',
      timeout: _readTimeout,
    );
    return _parseSuccess(response, (value) {
      final rows = _asObject(value, 'languages')['languages'];
      if (rows is! List) {
        throw const ApiFormatException('Invalid language list.');
      }
      final counts = <String, int>{};
      for (final row in rows) {
        if (row case {'code': String code, 'count': int count}
            when count >= 0 && RegExp(r'^[a-z]{2,3}$').hasMatch(code)) {
          counts[code] = count;
        } else {
          throw const ApiFormatException('Invalid language count.');
        }
      }
      return counts;
    });
  }

  Future<({List<int> months, int unknown})> viewCoverage({
    int? viewId,
    String? query,
    required int year,
    required String basis,
  }) async {
    final response = await _request(
      'GET',
      _coveragePath(viewId, query),
      query: {'year': '$year', 'basis': basis, 'q': ?query},
      timeout: _readTimeout,
    );
    return _parseSuccess(response, (value) {
      if (value case {'months': List months, 'unknown': int unknown}
          when months.length == 12 &&
              unknown >= 0 &&
              months.every((n) => n is int && n >= 0)) {
        return (months: months.cast<int>(), unknown: unknown);
      }
      throw const ApiFormatException('Invalid monthly coverage.');
    });
  }

  String _coveragePath(int? id, String? query) {
    if (id != null && query == null) return '/api/saved_views/$id/coverage';
    if (id == null && query != null && query.trim().isNotEmpty) {
      return '/api/documents/coverage';
    }
    throw ArgumentError('Coverage requires either a saved view or a search.');
  }

  Future<({List<({int id, String title})> results, bool hasMore})> viewMonth({
    int? viewId,
    String? query,
    required int year,
    required String basis,
    required String month,
    required int page,
  }) async {
    final response = await _request(
      'GET',
      _coveragePath(viewId, query),
      query: {
        'year': '$year',
        'basis': basis,
        'month': month,
        'page': '$page',
        'q': ?query,
      },
      timeout: _readTimeout,
    );
    return _parseSuccess(response, (value) {
      if (value case {'results': List rows, 'has_more': bool more}) {
        final results = rows
            .map((row) {
              if (row case {'id': int id, 'title': String title} when id > 0) {
                return (id: id, title: title);
              }
              throw const ApiFormatException('Invalid coverage document.');
            })
            .toList(growable: false);
        return (results: results, hasMore: more);
      }
      throw const ApiFormatException('Invalid coverage results.');
    });
  }

  Future<PageEnvelope<JDCategory>> jdCategories({
    int page = 1,
    int pageSize = 100,
    String? query,
    int? area,
  }) async {
    final response = await _request(
      'GET',
      '/api/jd/categories/',
      query: {
        'page': '$page',
        'page_size': '$pageSize',
        if (query != null && query.trim().isNotEmpty) 'q': query.trim(),
        if (area != null) 'area': '$area',
      },
      timeout: _readTimeout,
    );
    return _parseSuccess(
      response,
      (value) => PageEnvelope.fromJson(value, JDCategory.fromJson),
    );
  }

  Future<PageEnvelope<TagView>> listTags({
    int page = 1,
    int pageSize = 500,
  }) async {
    if (page < 1 || pageSize < 1 || pageSize > 500) {
      throw RangeError('Tag page must be positive and page size at most 500.');
    }
    final response = await _request(
      'GET',
      '/api/tags/',
      query: {'page': '$page', 'page_size': '$pageSize'},
      timeout: _readTimeout,
    );
    final result = _parseSuccess(
      response,
      (value) => PageEnvelope.fromJson(value, TagView.fromJson),
    );
    final offset = (page - 1) * pageSize;
    final remaining = result.count - offset;
    final expectedLength = remaining < 0
        ? 0
        : remaining < pageSize
        ? remaining
        : pageSize;
    final next = result.next;
    final nextUri = next == null || next.isEmpty ? null : Uri.tryParse(next);
    if (result.results.length != expectedLength ||
        (nextUri != null &&
            (nextUri.hasScheme ||
                nextUri.hasAuthority ||
                nextUri.path != '/api/tags/' ||
                nextUri.queryParameters['page'] != '${page + 1}' ||
                nextUri.queryParameters['page_size'] != '$pageSize' ||
                nextUri.queryParameters.length != 2 ||
                offset + pageSize >= result.count)) ||
        (next != null && next.isNotEmpty && nextUri == null)) {
      throw _malformed(response, 'Suchi returned an invalid tag page.');
    }
    return result;
  }

  Future<void> changeDocumentTag(
    int documentId, {
    required int tagId,
    required bool add,
  }) async {
    if (documentId <= 0 || tagId <= 0) {
      throw RangeError('Document and tag ids must be positive.');
    }
    await _bulkEditOne(documentId, add ? 'add_tag' : 'remove_tag', {
      'tag_id': tagId,
    });
  }

  Future<List<String>> rescanLanguages() async {
    final response = await _request(
      'GET',
      '/api/documents/rescan-languages',
      timeout: _readTimeout,
    );
    return _parseSuccess(response, (value) {
      final codes = _asObject(value, 'OCR languages')['available'];
      if (codes is! List ||
          codes.any((code) => code is! String || code.trim().isEmpty)) {
        throw const ApiFormatException('Invalid OCR language choices.');
      }
      return codes.cast<String>().toSet().toList(growable: false);
    });
  }

  Future<void> rescanDocument(int id, {List<String>? ocrLanguages}) =>
      _bulkEditOne(id, 'rescan_enqueue', {'ocr_languages': ?ocrLanguages});

  Future<void> _bulkEditOne(
    int documentId,
    String method,
    Map<String, Object> parameters,
  ) async {
    final response = await _request(
      'POST',
      '/api/documents/bulk_edit',
      jsonBody: {
        'documents': [documentId],
        'method': method,
        'parameters': parameters,
      },
      timeout: _readTimeout,
    );
    final result = _parseSuccess(response, (value) {
      final json = _asObject(value, 'bulk edit response');
      final results = json['results'];
      if (json['method'] != method ||
          json['total'] != 1 ||
          json['applied'] is! int ||
          (json['applied'] != 0 && json['applied'] != 1) ||
          results is! List ||
          results.length != 1 ||
          results.single is! Map<String, dynamic>) {
        throw const ApiFormatException('invalid bulk edit response');
      }
      final item = results.single as Map<String, dynamic>;
      if (item['id'] != documentId || item['ok'] is! bool) {
        throw const ApiFormatException('invalid bulk edit result');
      }
      final ok = item['ok'] as bool;
      if (json['applied'] != (ok ? 1 : 0) ||
          (!ok &&
              (item['code'] is! String ||
                  (item['code'] as String).trim().isEmpty))) {
        throw const ApiFormatException('inconsistent bulk edit result');
      }
      return ok ? null : item['code'] as String;
    });
    if (result != null) {
      throw ApiException(
        kind: result == 'forbidden'
            ? ApiFailureKind.forbidden
            : ApiFailureKind.rejected,
        message: method == 'rescan_enqueue'
            ? 'Suchi refused the rescan ($result).'
            : 'Suchi refused the tag change ($result).',
        code: result,
        statusCode: response.statusCode,
        requestId: response.requestId,
      );
    }
  }

  Future<bool> processingPaused() async {
    final response = await _request(
      'GET',
      '/api/stats/',
      timeout: _readTimeout,
    );
    return _parseSuccess(response, (value) {
      final paused = _asObject(value, 'stats')['processing_paused'];
      if (paused == null) return false;
      if (paused is bool) return paused;
      throw const ApiFormatException('Invalid processing status.');
    });
  }

  Future<TasksResponse> tasksForDocument(int documentId) async {
    final response = await _request(
      'GET',
      '/api/tasks/',
      query: {
        'doc_id': '$documentId',
        'kind': 'post-',
        'include': 'jobs',
        'limit': '50',
      },
      timeout: _readTimeout,
    );
    return _parseSuccess(response, TasksResponse.fromJson);
  }

  Future<TasksResponse> listApprovals() async {
    final response = await _request(
      'GET',
      '/api/tasks/',
      query: const {'include': 'approvals', 'limit': '200'},
      timeout: _readTimeout,
    );
    return _parseSuccess(response, TasksResponse.fromJson);
  }

  Future<void> resolveApproval(int id, String choice) async {
    if (id <= 0 || choice.trim().isEmpty) {
      throw const ApiException(
        kind: ApiFailureKind.rejected,
        message: 'The approval task or choice is invalid.',
      );
    }
    final response = await _request(
      'POST',
      '/api/approvals/tasks/$id/resolve',
      jsonBody: {'choice': choice},
      expectedStatuses: const {204},
      timeout: _readTimeout,
    );
    if (response.body.isNotEmpty) {
      throw _malformed(
        response,
        'Suchi returned content after resolving the approval.',
      );
    }
  }

  Future<List<ReviewedDate>> reviewedDates(DocumentDetail document) async {
    final dates = <ReviewedDate>[];
    var seen = 0;
    for (var page = 1; ; page++) {
      final response = await _request(
        'GET',
        '/api/intelligence/',
        query: {
          'document_ids': '${document.id}',
          'type': 'date',
          'status': 'accepted',
          'precision': 'day',
          'page': '$page',
          'page_size': '500',
        },
        timeout: _readTimeout,
      );
      final result = _parseSuccess(
        response,
        (value) => PageEnvelope.fromJson(
          value,
          (row) => ReviewedDate.maybeFromJson(row, document),
        ),
      );
      dates.addAll(result.results.whereType<ReviewedDate>());
      seen += result.results.length;
      if (seen >= result.count) return dates;
      if (result.results.isEmpty || page >= 50) {
        throw _malformed(response, 'Suchi returned incomplete calendar dates.');
      }
    }
  }

  Future<List<PendingDateReview>> listPendingDates() async {
    final dates = <PendingDateReview>[];
    for (var page = 1; ; page++) {
      final response = await _request(
        'GET',
        '/api/intelligence/',
        query: {
          'type': 'date',
          'status': 'pending',
          'page': '$page',
          'page_size': '500',
        },
        timeout: _readTimeout,
      );
      final result = _parseSuccess(
        response,
        (value) => PageEnvelope.fromJson(value, PendingDateReview.fromJson),
      );
      dates.addAll(result.results);
      if (dates.length >= result.count) return dates;
      if (result.results.isEmpty || page >= 50) {
        throw _malformed(response, 'Suchi returned incomplete date reviews.');
      }
    }
  }

  Future<ReviewMutationResult> resolvePendingDate(
    int id,
    ReviewDecision decision,
  ) async {
    if (id <= 0) {
      throw const ApiException(
        kind: ApiFailureKind.rejected,
        message: 'The date review is invalid.',
      );
    }
    final response = await _request(
      'POST',
      '/api/intelligence/resolve',
      jsonBody: {
        'candidate_ids': [id],
        'decision': switch (decision) {
          ReviewDecision.accept => 'accepted',
          ReviewDecision.dismiss => 'rejected',
        },
      },
      timeout: _readTimeout,
    );
    final result = _parseSuccess(response, (value) {
      final json = _asObject(value, 'date review response');
      final rawResults = json['results'];
      if (json['total'] != 1 ||
          json['applied'] is! int ||
          (json['applied'] as int) < 0 ||
          (json['applied'] as int) > 1 ||
          rawResults is! List ||
          rawResults.length != 1) {
        throw const ApiFormatException('invalid date review response');
      }
      return ReviewMutationResult.fromJson(rawResults.single);
    });
    if (result.id != id) {
      throw _malformed(
        response,
        'Suchi returned a different date review result.',
      );
    }
    if (!result.ok) {
      final code = result.code;
      throw ApiException(
        kind: code == 'forbidden'
            ? ApiFailureKind.forbidden
            : const {
                'conflict',
                'stale_source',
                'invalid_evidence',
              }.contains(code)
            ? ApiFailureKind.conflict
            : ApiFailureKind.rejected,
        message: 'Suchi did not confirm the date review.',
        statusCode: response.statusCode,
        code: code,
        requestId: response.requestId,
      );
    }
    return result;
  }

  Future<int> patchDocument(
    int id, {
    String? title,
    String? sensitivity,
    int? jdCategoryId,
    List<String>? languages,
  }) async {
    final body = <String, Object>{
      'title': ?title,
      'sensitivity': ?sensitivity,
      'jd_category_id': ?jdCategoryId,
      'languages': ?languages,
    };
    if (body.isEmpty) {
      throw const ApiException(
        kind: ApiFailureKind.rejected,
        message: 'No document changes were provided.',
      );
    }
    final response = await _request(
      'PATCH',
      '/api/documents/$id',
      jsonBody: body,
      timeout: _readTimeout,
    );
    final json = _parseSuccess(
      response,
      (value) => _asObject(value, 'update response'),
    );
    final updatedId = json['id'];
    if (updatedId is! int || updatedId != id) {
      throw ApiException(
        kind: ApiFailureKind.malformedResponse,
        message: 'Suchi returned an invalid document update response.',
        statusCode: response.statusCode,
        requestId: response.requestId,
      );
    }
    return updatedId;
  }

  Future<void> trashDocument(int id) async {
    await _request(
      'DELETE',
      '/api/documents/$id',
      expectedStatuses: const {204},
      timeout: _readTimeout,
    );
  }

  Future<void> restoreDocument(int id) async {
    final response = await _request(
      'POST',
      '/api/documents/$id/restore',
      expectedStatuses: const {200},
      timeout: _readTimeout,
    );
    final json = _decodeSuccessJson(response);
    if (json case {'id': int restoredId, 'affected': int count}
        when restoredId == id && (count == 0 || count == 1)) {
      return;
    }
    throw _malformed(response, 'Suchi did not confirm the document restore.');
  }

  Future<String> emailPreview(int id, {bool reveal = false}) async {
    final response = await _request(
      'GET',
      '/api/documents/$id/preview',
      query: reveal ? const {'reveal': '1'} : null,
      timeout: _readTimeout,
      expectedStatuses: const {200, 202},
      bodyLimit: _jsonBodyLimit,
      accept: 'text/html',
    );
    if (response.statusCode == 202) {
      final json = _parseSuccess(
        response,
        (value) => _asObject(value, 'email preview gate'),
      );
      if (json['gated'] != true || json['sensitivity'] is! String) {
        throw _malformed(
          response,
          'Suchi returned an invalid email preview gate.',
        );
      }
      throw ApiException(
        kind: ApiFailureKind.rejected,
        message: 'Reveal this sensitive document before previewing it.',
        statusCode: response.statusCode,
        requestId: response.requestId,
      );
    }
    final contentType = response.contentType;
    late final MediaType mediaType;
    try {
      mediaType = MediaType.parse(contentType ?? '');
    } on FormatException {
      throw _malformed(
        response,
        'Suchi returned an invalid email preview type.',
      );
    }
    if (mediaType.mimeType != 'text/html' ||
        mediaType.parameters['charset']?.toLowerCase() != 'utf-8') {
      throw _malformed(
        response,
        'Suchi returned an unsupported email preview type.',
      );
    }
    try {
      return utf8.decode(response.body, allowMalformed: false);
    } on FormatException {
      throw _malformed(response, 'Suchi returned invalid UTF-8.');
    }
  }

  Future<DocumentDownload> downloadDocument(
    int id, {
    required File destination,
    bool reveal = false,
    bool preview = false,
    Future<void>? abortTrigger,
    void Function(int bytesReceived)? onProgress,
  }) async {
    const byteLimit = 64 * 1024 * 1024;
    if (id <= 0 || !_validToken(token ?? '')) {
      throw const ApiException(
        kind: ApiFailureKind.unauthorized,
        message: 'Pair this device with Suchi before continuing.',
      );
    }
    if (await FileSystemEntity.type(destination.path, followLinks: false) !=
        FileSystemEntityType.notFound) {
      throw const ApiException(
        kind: ApiFailureKind.rejected,
        message: 'The temporary document file already exists.',
      );
    }
    final abort = Completer<void>();
    var timedOut = false;
    void cancel() {
      if (!abort.isCompleted) abort.complete();
    }

    if (abortTrigger != null) unawaited(abortTrigger.then((_) => cancel()));
    final timer = Timer(const Duration(minutes: 3), () {
      timedOut = true;
      cancel();
    });
    RandomAccessFile? output;
    var completed = false;
    try {
      final request =
          http.AbortableRequest(
              'GET',
              origin.replace(
                path: '/api/documents/$id/${preview ? 'preview' : 'download'}',
                queryParameters: reveal ? const {'reveal': '1'} : null,
              ),
              abortTrigger: abort.future,
            )
            ..followRedirects = false
            ..maxRedirects = 0
            ..headers['Authorization'] = 'Token $token'
            ..headers['Accept'] = '*/*';
      final response = await _http.send(request).timeout(_readTimeout);
      if (response.statusCode >= 300 && response.statusCode < 400) {
        await response.stream.listen((_) {}).cancel();
        throw ApiException(
          kind: ApiFailureKind.redirect,
          message: 'Suchi redirected the document request. Check the server address.',
          statusCode: response.statusCode,
          requestId: _requestId(response.headers),
        );
      }
      if (response.statusCode != 200) {
        final error = await _readResponse(
          response,
          _jsonBodyLimit,
        ).timeout(_readTimeout);
        if (response.statusCode == 202) {
          throw ApiException(
            kind: ApiFailureKind.rejected,
            message:
                'Reveal this sensitive document before opening or sharing it.',
            statusCode: 202,
            requestId: error.requestId,
          );
        }
        throw _httpError(error);
      }
      final mimeType = response.headers['content-type']
          ?.split(';')
          .first
          .trim()
          .toLowerCase();
      if (mimeType == null ||
          !RegExp(r'^[a-z0-9!#$&^_.+-]+/[a-z0-9!#$&^_.+-]+$')
              .hasMatch(mimeType)) {
        await response.stream.listen((_) {}).cancel();
        throw const ApiException(
          kind: ApiFailureKind.malformedResponse,
          message: 'Suchi returned an invalid document type.',
        );
      }
      if ((response.contentLength ?? 0) > byteLimit) {
        await response.stream.listen((_) {}).cancel();
        throw const ApiException(
          kind: ApiFailureKind.rejected,
          message: 'Documents larger than 64 MiB must be opened in the Suchi web app.',
        );
      }
      output = await destination.open(mode: FileMode.write);
      final digestSink = _DigestSink();
      final digestInput = crypto.sha256.startChunkedConversion(digestSink);
      var received = 0;
      try {
        await for (final chunk in response.stream.timeout(_readTimeout)) {
          if (abort.isCompleted) {
            throw http.RequestAbortedException();
          }
          received += chunk.length;
          if (received > byteLimit) {
            throw const ApiException(
              kind: ApiFailureKind.rejected,
              message: 'Documents larger than 64 MiB must be opened in the Suchi web app.',
            );
          }
          digestInput.add(chunk);
          await output.writeFrom(chunk);
          onProgress?.call(received);
        }
      } finally {
        digestInput.close();
      }
      if (abort.isCompleted) throw http.RequestAbortedException();
      if (received == 0 ||
          response.contentLength != null &&
              received != response.contentLength) {
        throw const ApiException(
          kind: ApiFailureKind.malformedResponse,
          message: 'The document download was empty or incomplete.',
        );
      }
      await output.flush();
      final digest = digestSink.value;
      if (digest == null) {
        throw StateError('Document download digest was not finalized.');
      }
      completed = true;
      return DocumentDownload(
        mimeType: mimeType,
        byteSize: received,
        sha256: digest.toString(),
      );
    } on TimeoutException {
      throw const ApiException(
        kind: ApiFailureKind.timeout,
        message: 'The document download did not finish in time.',
      );
    } on http.RequestAbortedException {
      throw ApiException(
        kind: timedOut ? ApiFailureKind.timeout : ApiFailureKind.cancelled,
        message: timedOut
            ? 'The document download did not finish in time.'
            : 'The document download was cancelled.',
      );
    } on SocketException {
      throw const ApiException(
        kind: ApiFailureKind.network,
        message: 'Could not reach the Suchi server.',
      );
    } on TlsException {
      throw _tlsError;
    } on http.ClientException {
      throw const ApiException(
        kind: ApiFailureKind.network,
        message: 'The document download connection failed.',
      );
    } finally {
      timer.cancel();
      cancel();
      await output?.close();
      if (!completed && output != null && await destination.exists()) {
        await destination.delete();
      }
    }
  }

  Future<ThumbnailResult> thumbnail(
    int id, {
    bool reveal = false,
    int width = 160,
  }) async {
    if (width < 64 || width > 512) {
      throw const ApiException(
        kind: ApiFailureKind.rejected,
        message: 'Thumbnail width must be between 64 and 512 pixels.',
      );
    }
    final response = await _request(
      'GET',
      '/api/documents/$id/thumb',
      query: {'width': '$width', if (reveal) 'reveal': '1'},
      timeout: _readTimeout,
      expectedStatuses: const {200, 202, 404},
      bodyLimit: _imageBodyLimit,
    );
    if (response.statusCode == 404) return const ThumbnailUnavailable();
    if (response.statusCode == 202) {
      final json = _parseSuccess(
        response,
        (value) => _asObject(value, 'thumbnail gate'),
      );
      final sensitivity = json['sensitivity'];
      final gated = json['gated'];
      if (sensitivity is! String || gated != true) {
        throw _malformed(response, 'Suchi returned an invalid thumbnail gate.');
      }
      return ThumbnailGated(sensitivity: sensitivity);
    }
    if (!_isContentType(response.contentType, 'image/png')) {
      throw _malformed(
        response,
        'Suchi returned an unsupported thumbnail type.',
      );
    }
    return ThumbnailImage(bytes: response.body, etag: response.etag);
  }

  Future<UploadResult> uploadDocument({
    required File file,
    required int byteSize,
    required String sha256Hex,
    required String mimeType,
    required String filename,
    required String idempotencyKey,
    int? sourceMtime,
    String? ocrContent,
    double? ocrConfidence,
    String? ocrLanguage,
    void Function(int bytesSent)? onProgress,
    Future<void>? abortTrigger,
  }) async {
    if (!_validToken(token ?? '') ||
        !RegExp(
          r'^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$',
        ).hasMatch(idempotencyKey) ||
        !RegExp(r'^[0-9a-f]{64}$').hasMatch(sha256Hex) ||
        byteSize <= 0 ||
        !_validFilename(filename) ||
        !isWellFormedMime(mimeType) ||
        sourceMtime != null && sourceMtime <= 0) {
      throw const ApiException(
        kind: ApiFailureKind.rejected,
        message: 'The staged upload metadata is invalid.',
      );
    }
    final hasOcr =
        ocrContent != null || ocrConfidence != null || ocrLanguage != null;
    if (hasOcr &&
        (mimeType != 'application/pdf' ||
            ocrContent == null ||
            ocrContent.isEmpty ||
            utf8.encode(ocrContent).length > 1024 * 1024 ||
            ocrConfidence == null ||
            !ocrConfidence.isFinite ||
            ocrConfidence < 0 ||
            ocrConfidence > 1 ||
            ocrLanguage == null ||
            !RegExp(r'^[a-z]{2,3}(?:[-_][A-Z]{2})?$').hasMatch(ocrLanguage))) {
      throw const ApiException(
        kind: ApiFailureKind.rejected,
        message: 'The staged device text metadata is invalid.',
      );
    }
    if (await FileSystemEntity.type(file.path, followLinks: false) !=
            FileSystemEntityType.file ||
        await file.length() != byteSize) {
      throw const ApiException(
        kind: ApiFailureKind.rejected,
        message: 'The staged upload payload is missing or changed.',
      );
    }

    final abort = Completer<void>();
    if (abortTrigger != null) {
      unawaited(
        abortTrigger.whenComplete(() {
          if (!abort.isCompleted) abort.complete();
        }),
      );
    }
    var sent = 0;
    Stream<List<int>> countedPayload() async* {
      await for (final chunk in file.openRead()) {
        sent += chunk.length;
        onProgress?.call(sent.clamp(0, byteSize));
        yield chunk;
      }
    }

    final request =
        http.AbortableMultipartRequest(
            'POST',
            origin.replace(path: '/api/documents/'),
            abortTrigger: abort.future,
          )
          ..followRedirects = false
          ..maxRedirects = 0
          ..headers['Accept'] = 'application/json'
          ..headers['Authorization'] = 'Token $token'
          ..headers['Idempotency-Key'] = idempotencyKey
          ..files.add(
            http.MultipartFile(
              'document',
              countedPayload(),
              byteSize,
              filename: filename,
              contentType: MediaType.parse(mimeType),
            ),
          );
    if (sourceMtime != null) request.fields['source_mtime'] = '$sourceMtime';
    if (hasOcr) {
      request.fields['content'] = ocrContent!;
      request.fields['content_source'] = 'device_ocr';
      request.fields['content_confidence'] = ocrConfidence!.toString();
      request.fields['ocr_language'] = ocrLanguage!;
    }

    final response =
        await _sendPrepared(
          request,
          expectedStatuses: const {200, 201},
          bodyLimit: _jsonBodyLimit,
        ).timeout(
          const Duration(minutes: 5),
          onTimeout: () {
            if (!abort.isCompleted) abort.complete();
            throw const ApiException(
              kind: ApiFailureKind.timeout,
              message: 'The document upload did not finish in time.',
            );
          },
        );
    final result = _parseSuccess(
      response,
      (value) => UploadResult.fromJson(value, statusCode: response.statusCode),
    );
    if (result.sha256 != sha256Hex ||
        result.size != byteSize ||
        isSignatureCheckedMime(mimeType) && result.mimeType != mimeType ||
        response.headers['location'] != '/api/documents/${result.id}') {
      throw _malformed(
        response,
        'Suchi returned an inconsistent upload response.',
      );
    }
    return result;
  }

  void close() {
    if (_ownsClient) _http.close();
  }

  Future<_ApiResponse> _request(
    String method,
    String path, {
    Map<String, String>? query,
    Map<String, Object>? jsonBody,
    bool authenticated = true,
    required Duration timeout,
    Set<int> expectedStatuses = const {200, 201},
    int bodyLimit = _jsonBodyLimit,
    String accept = 'application/json',
  }) {
    return _requestUnbounded(
      method,
      path,
      query: query,
      jsonBody: jsonBody,
      authenticated: authenticated,
      expectedStatuses: expectedStatuses,
      bodyLimit: bodyLimit,
      accept: accept,
    ).timeout(
      timeout,
      onTimeout: () => throw const ApiException(
        kind: ApiFailureKind.timeout,
        message: 'Suchi did not respond in time.',
      ),
    );
  }

  Future<_ApiResponse> _requestUnbounded(
    String method,
    String path, {
    Map<String, String>? query,
    Map<String, Object>? jsonBody,
    required bool authenticated,
    required Set<int> expectedStatuses,
    required int bodyLimit,
    required String accept,
  }) async {
    if (!path.startsWith('/api/') || path.contains('?') || path.contains('#')) {
      throw const ApiException(
        kind: ApiFailureKind.rejected,
        message: 'The app attempted an invalid Suchi API path.',
      );
    }
    final uri = origin.replace(path: path, queryParameters: query);
    final request = http.Request(method, uri)
      ..followRedirects = false
      ..maxRedirects = 0
      ..headers['Accept'] = accept;
    if (authenticated) {
      final authToken = token;
      if (authToken == null || !_validToken(authToken)) {
        throw const ApiException(
          kind: ApiFailureKind.unauthorized,
          message: 'Pair this device with Suchi before continuing.',
        );
      }
      request.headers['Authorization'] = 'Token $authToken';
    }
    if (jsonBody != null) {
      request.headers['Content-Type'] = 'application/json; charset=utf-8';
      request.bodyBytes = utf8.encode(jsonEncode(jsonBody));
    }

    return _sendPrepared(
      request,
      expectedStatuses: expectedStatuses,
      bodyLimit: bodyLimit,
    );
  }

  Future<_ApiResponse> _sendPrepared(
    http.BaseRequest request, {
    required Set<int> expectedStatuses,
    required int bodyLimit,
  }) async {
    try {
      final streamed = await _http.send(request);
      final response = await _readResponse(streamed, bodyLimit);
      if (response.statusCode >= 300 && response.statusCode < 400) {
        throw ApiException(
          kind: ApiFailureKind.redirect,
          message:
              'Suchi redirected the API request. Check the server address.',
          statusCode: response.statusCode,
          requestId: response.requestId,
        );
      }
      if (!expectedStatuses.contains(response.statusCode)) {
        throw _httpError(response);
      }
      return response;
    } on ApiException {
      rethrow;
    } on http.RequestAbortedException catch (_) {
      throw const ApiException(
        kind: ApiFailureKind.cancelled,
        message: 'The request was paused.',
      );
    } on SocketException catch (_) {
      throw const ApiException(
        kind: ApiFailureKind.network,
        message: 'Could not reach the Suchi server.',
      );
    } on TlsException catch (_) {
      throw _tlsError;
    } on http.ClientException catch (_) {
      throw const ApiException(
        kind: ApiFailureKind.network,
        message: 'The connection to Suchi failed.',
      );
    }
  }

  Future<_ApiResponse> _readResponse(
    http.StreamedResponse response,
    int limit,
  ) async {
    final declaredLength = response.contentLength;
    if (declaredLength != null && declaredLength > limit) {
      throw ApiException(
        kind: ApiFailureKind.malformedResponse,
        message: 'Suchi returned a response that is too large.',
        statusCode: response.statusCode,
        requestId: _requestId(response.headers),
      );
    }
    final builder = BytesBuilder(copy: false);
    var length = 0;
    await for (final chunk in response.stream) {
      length += chunk.length;
      if (length > limit) {
        throw ApiException(
          kind: ApiFailureKind.malformedResponse,
          message: 'Suchi returned a response that is too large.',
          statusCode: response.statusCode,
          requestId: _requestId(response.headers),
        );
      }
      builder.add(chunk);
    }
    return _ApiResponse(
      statusCode: response.statusCode,
      headers: response.headers,
      body: builder.takeBytes(),
    );
  }

  Object? _decodeSuccessJson(_ApiResponse response) {
    if (!_isJson(response.contentType)) {
      throw _malformed(
        response,
        'Suchi returned an unsupported response type.',
      );
    }
    return _decodeJson(response);
  }

  Object? _decodeJson(_ApiResponse response) {
    try {
      return decodeJsonBody(utf8.decode(response.body, allowMalformed: false));
    } on FormatException catch (_) {
      throw _malformed(response, 'Suchi returned invalid UTF-8.');
    } on ApiFormatException catch (error) {
      throw _malformed(response, error.message);
    }
  }

  T _parseSuccess<T>(_ApiResponse response, T Function(Object? value) parser) {
    try {
      return parser(_decodeSuccessJson(response));
    } on ApiFormatException catch (error) {
      throw _malformed(response, error.message);
    }
  }

  ApiException _httpError(_ApiResponse response) {
    Object? json;
    if (_isJson(response.contentType)) {
      try {
        json = _decodeJson(response);
      } on ApiException catch (_) {
        json = null;
      }
    }
    final error = parseApiError(json);
    final kind = switch (response.statusCode) {
      401 => ApiFailureKind.unauthorized,
      403 => ApiFailureKind.forbidden,
      409 => ApiFailureKind.conflict,
      >= 500 => ApiFailureKind.server,
      _ => ApiFailureKind.rejected,
    };
    return ApiException(
      kind: kind,
      message: error.message,
      statusCode: response.statusCode,
      code: error.code,
      requestId: response.requestId,
      retryAfter: _retryAfter(response.headers['retry-after']),
    );
  }

  ApiException _malformed(_ApiResponse response, String message) =>
      ApiException(
        kind: ApiFailureKind.malformedResponse,
        message: message,
        statusCode: response.statusCode,
        requestId: response.requestId,
      );

  static bool _validFilename(String value) =>
      value.isNotEmpty &&
      value != '.' &&
      value != '..' &&
      utf8.encode(value).length <= 255 &&
      !value.contains('/') &&
      !value.contains('\\') &&
      !value.runes.any((rune) => rune < 0x20 || rune == 0x7f);

  static String _truncateUtf8(String value, int maximumBytes) {
    var bytes = 0;
    final runes = <int>[];
    for (final rune in value.runes) {
      final width = rune <= 0x7f
          ? 1
          : rune <= 0x7ff
          ? 2
          : rune <= 0xffff
          ? 3
          : 4;
      if (bytes + width > maximumBytes) break;
      runes.add(rune);
      bytes += width;
    }
    return String.fromCharCodes(runes);
  }

  static bool _validToken(String value) =>
      RegExp(r'^[0-9a-f]{64}$').hasMatch(value);

  static bool _isJson(String? contentType) =>
      _isContentType(contentType, 'application/json') ||
      (contentType?.toLowerCase().split(';').first.trim().endsWith('+json') ??
          false);

  static bool _isContentType(String? actual, String expected) =>
      actual?.toLowerCase().split(';').first.trim() == expected;

  static Duration? _retryAfter(String? value) {
    if (value == null) return null;
    final seconds = int.tryParse(value.trim());
    if (seconds != null && seconds >= 0) return Duration(seconds: seconds);
    try {
      final date = HttpDate.parse(value);
      final duration = date.difference(DateTime.now().toUtc());
      return duration.isNegative ? Duration.zero : duration;
    } on FormatException {
      return null;
    }
  }

  static String? _requestId(Map<String, String> headers) {
    final value = headers['x-request-id']?.trim();
    if (value == null || value.isEmpty || value.length > 200) return null;
    if (value.contains('\n') || value.contains('\r')) return null;
    return value;
  }
}

final class _DigestSink implements Sink<crypto.Digest> {
  crypto.Digest? value;

  @override
  void add(crypto.Digest data) {
    if (value != null) throw StateError('Document digest was emitted twice.');
    value = data;
  }

  @override
  void close() {}
}

final class _ApiResponse {
  const _ApiResponse({
    required this.statusCode,
    required this.headers,
    required this.body,
  });

  final int statusCode;
  final Map<String, String> headers;
  final Uint8List body;

  String? get contentType => headers['content-type'];
  String? get requestId => SuchiClient._requestId(headers);
  String? get etag => headers['etag'];
}

Map<String, Object?> _asObject(Object? value, String label) {
  if (value is! Map<String, dynamic>) {
    throw ApiFormatException('$label must be a JSON object');
  }
  return value;
}
