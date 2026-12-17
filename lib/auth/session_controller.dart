import 'package:flutter/foundation.dart';

import '../api/api_error.dart';
import '../api/api_models.dart';
import '../api/suchi_client.dart';
import 'account_identity.dart';
import 'credential_vault.dart';
import 'pairing_link.dart';
import 'server_origin.dart';

enum SessionState { loading, signedOut, verifying, signedIn, offline, expired }

typedef SuchiClientFactory = SuchiClient Function(Uri origin, String? token);

final class SessionController extends ChangeNotifier {
  SessionController({
    required this.vault,
    SuchiClientFactory? clientFactory,
    this.onPauseUploads,
    this.allowDevelopmentHttp = true,
    this.onClearMemoryCaches,
    this.onResumeUploads,
    this.onBeginOfflineSignOut,
    this.onRollbackOfflineSignOut,
    this.onFinishOfflineSignOut,
    this.onAccountEnded,
  }) : _clientFactory =
           clientFactory ??
           ((origin, token) => SuchiClient(origin: origin, token: token));
  final CredentialVault vault;
  final Future<void> Function()? onPauseUploads;
  final VoidCallback? onClearMemoryCaches;
  final Future<void> Function()? onResumeUploads;
  final Future<void> Function(AccountIdentity identity)? onBeginOfflineSignOut;
  final Future<void> Function(AccountIdentity identity)?
  onRollbackOfflineSignOut;
  final Future<void> Function(AccountIdentity identity)? onFinishOfflineSignOut;

  /// Runs after an account signs out or its pairing is rejected by the server,
  /// so per-account device state (such as picked folders) can be forgotten.
  final Future<void> Function(AccountIdentity identity)? onAccountEnded;
  // The production policy always rejects HTTP outside debug, even if true.
  final bool allowDevelopmentHttp;
  final SuchiClientFactory _clientFactory;

  SessionState _state = SessionState.loading;
  SuchiClient? _client;
  UserSelf? _user;
  Uri? _origin;
  String? _errorMessage;
  bool _requiresTwoFactorCode = false;
  bool _revocationUnconfirmed = false;
  String? _requestId;
  Uri? _preparedOrigin;
  StoredCredentials? _retryCredentials;
  int _generation = 0;

  SessionState get state => _state;
  SuchiClient? get client => _client;
  UserSelf? get user => _user;
  Uri? get origin => _origin;
  AccountIdentity? get identity {
    final user = _user;
    final origin = _origin;
    if ((_state != SessionState.signedIn && _state != SessionState.offline) ||
        user == null ||
        origin == null) {
      return null;
    }
    return AccountIdentity(
      origin: origin,
      userId: user.userId,
      systemId: user.systemId,
    );
  }

  String? get errorMessage => _errorMessage;
  bool get requiresTwoFactorCode => _requiresTwoFactorCode;
  bool get revocationUnconfirmed => _revocationUnconfirmed;
  String? get requestId => _requestId;
  bool get canRetryStoredCredentials => _retryCredentials != null;
  Uri? get preparedOrigin => _preparedOrigin;

  Future<void> initialize() async {
    final generation = ++_generation;
    _setState(SessionState.loading);
    try {
      final credentials = await vault.read();
      if (generation != _generation) return;
      if (credentials == null) {
        _setState(SessionState.signedOut);
        return;
      }
      _retryCredentials = credentials;
      await _verifyCredentials(
        credentials,
        generation: generation,
        restoring: true,
      );
    } catch (_) {
      if (generation != _generation) return;
      _setState(
        SessionState.signedOut,
        error: 'Secure credentials could not be read on this device.',
      );
    }
  }

  Future<bool> verifyServerAddress(String serverAddress) async {
    final generation = ++_generation;
    final Uri origin;
    try {
      origin = ServerOrigin.parse(
        serverAddress,
        allowDevelopmentHttp: allowDevelopmentHttp,
      );
    } on ServerOriginException catch (error) {
      _preparedOrigin = null;
      _setState(SessionState.signedOut, error: error.message);
      return false;
    }
    _preparedOrigin = null;
    _setState(SessionState.verifying);
    final probe = _clientFactory(origin, null);
    try {
      await probe.handshake();
      if (generation != _generation) return false;
      _preparedOrigin = origin;
      _setState(SessionState.signedOut);
      return true;
    } on ApiException catch (error) {
      if (generation != _generation) return false;
      _setState(
        SessionState.signedOut,
        error: error.message,
        requestId: error.requestId,
      );
    } catch (_) {
      if (generation != _generation) return false;
      _setState(
        SessionState.signedOut,
        error: 'This device could not verify the Suchi server.',
      );
    } finally {
      probe.close();
    }
    return false;
  }

  void clearPreparedServer() {
    if (_state == SessionState.verifying) return;
    _preparedOrigin = null;
    _setState(SessionState.signedOut);
  }

  void clearPairingFeedback() {
    if (_state == SessionState.signedOut &&
        _preparedOrigin != null &&
        (_requiresTwoFactorCode || _errorMessage != null)) {
      _setState(SessionState.signedOut);
    }
  }

  Future<void> pairWithToken({
    required String serverAddress,
    required String token,
  }) async {
    final normalizedToken = token.trim();
    if (!RegExp(r'^[0-9a-f]{64}$').hasMatch(normalizedToken)) {
      _setState(
        SessionState.signedOut,
        error: 'API token must be 64 lowercase hexadecimal characters.',
      );
      return;
    }
    await _pair(
      serverAddress: serverAddress,
      obtainToken: (probe) async => normalizedToken,
    );
  }

  Future<void> pairWithPassword({
    required String serverAddress,
    required String email,
    required String password,
    String? twoFactorCode,
  }) async {
    final normalizedEmail = email.trim();
    if (normalizedEmail.isEmpty || password.isEmpty) {
      _setState(
        SessionState.signedOut,
        error: 'Enter both your email address and password.',
      );
      return;
    }
    final code = twoFactorCode?.trim();
    if (_requiresTwoFactorCode && code == '') {
      _setState(
        SessionState.signedOut,
        requiresTwoFactorCode: true,
        error: 'Enter an authenticator code or a recovery code.',
      );
      return;
    }
    await _pair(
      serverAddress: serverAddress,
      obtainToken: (probe) => probe.exchangePassword(
        email: normalizedEmail,
        password: password,
        twoFactorCode: code,
      ),
      onExchangeError: (error) => _passwordExchangeFailed(
        error,
        submittedCode: code != null && code.isNotEmpty,
      ),
    );
  }

  void _passwordExchangeFailed(
    ApiException error, {
    required bool submittedCode,
  }) {
    final seconds = error.retryAfter?.inSeconds ?? 0;
    final (requiresCode, message) = switch ((error.statusCode, error.code)) {
      (401, 'two_factor_required') => (true, null),
      (401, 'invalid_credentials') => (
        submittedCode,
        submittedCode
            ? 'Check your email and password and try a new authenticator or recovery code.'
            : 'Check your email address and password.',
      ),
      (403, 'two_factor_locked') => (
        false,
        'Two-factor authentication is locked. Contact your Suchi administrator to reset it.',
      ),
      (429, 'too_many_attempts') => (
        submittedCode,
        seconds > 0
            ? 'Too many attempts. Try again in $seconds ${seconds == 1 ? 'second' : 'seconds'}.'
            : 'Too many attempts. Wait before trying again.',
      ),
      _ => (submittedCode, error.message),
    };
    _setState(
      SessionState.signedOut,
      requiresTwoFactorCode: requiresCode,
      error: message,
      requestId: error.requestId,
    );
  }

  Future<void> pairWithLink(
    PairingLink pairing, {
    required String deviceName,
  }) => _pair(
    serverAddress: pairing.origin.toString(),
    reuseVerifiedOrigin: false,
    obtainToken: (probe) =>
        probe.exchangePairingCode(pairing.code, deviceName: deviceName),
  );

  Future<void> retryStoredCredentials() async {
    final credentials = _retryCredentials;
    if (credentials == null) return;
    final generation = ++_generation;
    _setState(SessionState.verifying);
    await _verifyCredentials(
      credentials,
      generation: generation,
      restoring: true,
    );
  }

  Future<void> expire(ApiException error) async {
    if (!error.expiresSession || _state == SessionState.expired) return;
    final account = identity;
    ++_generation;
    try {
      await onPauseUploads?.call();
    } catch (_) {
      // An expired token must fail closed even if local cleanup fails.
    }
    _closeClient();
    _user = null;
    onClearMemoryCaches?.call();
    _preparedOrigin = null;
    _retryCredentials = null;
    try {
      await vault.clear();
    } catch (_) {
      // Authentication still fails closed when secure-storage deletion fails.
    }
    _setState(
      SessionState.expired,
      error: 'Your Suchi session expired. Pair this device again.',
      requestId: error.requestId,
    );
    await _endAccount(account);
  }

  Future<void> _endAccount(AccountIdentity? account) async {
    if (account == null) return;
    try {
      await onAccountEnded?.call(account);
    } catch (_) {
      // The account is already signed out; leftover device state stays hidden
      // because it is bound to that account.
    }
  }

  Future<bool> signOut() async {
    final previousState = _state;
    final account = identity;
    var offlineQuarantined = false;
    final generation = ++_generation;
    try {
      await onPauseUploads?.call();
      if (account != null && onBeginOfflineSignOut != null) {
        await onBeginOfflineSignOut!(account);
        offlineQuarantined = true;
      }
      await vault.clear();
    } catch (_) {
      var offlineRestored = true;
      if (offlineQuarantined &&
          account != null &&
          onRollbackOfflineSignOut != null) {
        try {
          await onRollbackOfflineSignOut!(account);
        } catch (_) {
          offlineRestored = false;
        }
      }
      _setState(
        previousState,
        error: offlineRestored
            ? 'This device could not clear protected local data. You are still signed in.'
            : 'This device could not clear protected local data. You are still signed in, and offline-copy recovery will retry after restart.',
      );
      if (previousState == SessionState.signedIn) {
        try {
          await onResumeUploads?.call();
        } catch (_) {
          // The credential remains usable even if queued work cannot resume yet.
        }
      }
      return false;
    }
    if (offlineQuarantined &&
        account != null &&
        onFinishOfflineSignOut != null) {
      try {
        await onFinishOfflineSignOut!(account);
      } catch (_) {
        // Credentials are gone. Protected leftovers stay visible to storage
        // management for an explicit retry.
      }
    }
    final client = _client;
    var unconfirmed = previousState == SessionState.offline;
    if (client != null) {
      try {
        await client.logout();
      } on ApiException catch (error) {
        unconfirmed = !error.expiresSession;
      } catch (_) {
        unconfirmed = true;
      }
    }
    if (generation != _generation) return true;
    _closeClient();
    _user = null;
    _origin = null;
    _retryCredentials = null;
    _preparedOrigin = null;
    onClearMemoryCaches?.call();
    _setState(SessionState.signedOut, revocationUnconfirmed: unconfirmed);
    await _endAccount(account);
    return true;
  }

  Future<void> _pair({
    required String serverAddress,
    required Future<String> Function(SuchiClient probe) obtainToken,
    void Function(ApiException)? onExchangeError,
    bool reuseVerifiedOrigin = true,
  }) async {
    final generation = ++_generation;
    final Uri origin;
    try {
      origin = ServerOrigin.parse(
        serverAddress,
        allowDevelopmentHttp: allowDevelopmentHttp,
      );
    } on ServerOriginException catch (error) {
      _preparedOrigin = null;
      _setState(SessionState.signedOut, error: error.message);
      return;
    }

    final handshakeComplete = reuseVerifiedOrigin && _preparedOrigin == origin;
    if (!handshakeComplete) _preparedOrigin = null;
    _setState(
      SessionState.verifying,
      requiresTwoFactorCode:
          handshakeComplete &&
          onExchangeError != null &&
          _requiresTwoFactorCode,
    );
    final probe = _clientFactory(origin, null);
    try {
      if (!handshakeComplete) await probe.handshake();
      if (generation != _generation) return;
      final String token;
      try {
        token = await obtainToken(probe);
      } on ApiException catch (error) {
        if (onExchangeError == null) rethrow;
        if (generation == _generation) onExchangeError(error);
        return;
      }
      if (generation != _generation) return;
      if (!RegExp(r'^[0-9a-f]{64}$').hasMatch(token)) {
        throw const ApiException(
          kind: ApiFailureKind.malformedResponse,
          message: 'Suchi returned an invalid API token.',
        );
      }
      final credentials = StoredCredentials(origin: origin, token: token);
      await _verifyCredentials(
        credentials,
        generation: generation,
        restoring: false,
        handshakeComplete: true,
      );
    } on ApiException catch (error) {
      if (generation != _generation) return;
      _setState(
        SessionState.signedOut,
        error: error.message,
        requestId: error.requestId,
      );
    } catch (_) {
      if (generation != _generation) return;
      _setState(
        SessionState.signedOut,
        error: 'This device could not verify the Suchi server.',
      );
    } finally {
      probe.close();
    }
  }

  Future<void> _verifyCredentials(
    StoredCredentials credentials, {
    required int generation,
    required bool restoring,
    bool handshakeComplete = false,
  }) async {
    _setState(SessionState.verifying);
    SuchiClient? client;
    final Uri origin;
    try {
      origin = ServerOrigin.parse(
        credentials.origin.toString(),
        allowDevelopmentHttp: allowDevelopmentHttp,
      );
    } on ServerOriginException catch (error) {
      if (generation == _generation) {
        _setState(SessionState.signedOut, error: error.message);
      }
      return;
    }
    try {
      if (!handshakeComplete) {
        final probe = _clientFactory(origin, null);
        try {
          await probe.handshake();
        } finally {
          probe.close();
        }
      }
      if (generation != _generation) return;
      client = _clientFactory(origin, credentials.token);
      final user = await client.whoAmI();
      if (!user.hasMobileScopes) {
        throw const ApiException(
          kind: ApiFailureKind.forbidden,
          message: 'The token needs documents:read and documents:write scopes.',
        );
      }
      if (generation != _generation) return;
      final verifiedCredentials = credentials.withUserSnapshot(user);
      await vault.save(verifiedCredentials);
      if (generation != _generation) return;
      _closeClient();
      _client = client;
      client = null;
      _user = user;
      _origin = origin;
      _retryCredentials = verifiedCredentials;
      _preparedOrigin = null;
      final recoveryError = restoring
          ? await _restoreInterruptedOfflineSignOut(
              AccountIdentity(
                origin: origin,
                userId: user.userId,
                systemId: user.systemId,
              ),
            )
          : null;
      if (generation != _generation) return;
      _setState(SessionState.signedIn, error: recoveryError);
      await onResumeUploads?.call();
    } on ApiException catch (error) {
      if (generation != _generation) return;
      if (restoring &&
          credentials.userSnapshot != null &&
          (error.kind == ApiFailureKind.network ||
              error.kind == ApiFailureKind.timeout)) {
        _closeClient();
        _client = null;
        _user = credentials.userSnapshot;
        _origin = origin;
        _retryCredentials = credentials;
        _preparedOrigin = null;
        final recoveryError = await _restoreInterruptedOfflineSignOut(
          AccountIdentity(
            origin: origin,
            userId: credentials.userSnapshot!.userId,
            systemId: credentials.userSnapshot!.systemId,
          ),
        );
        if (generation != _generation) return;
        try {
          await onPauseUploads?.call();
        } catch (_) {
          // Local-only access remains safe when already-paused work fails.
        }
        if (generation != _generation) return;
        _setState(
          SessionState.offline,
          error: recoveryError ?? 'Suchi could not be reached. Saved documents and scans remain available; uploads are paused.',
          requestId: error.requestId,
        );
        return;
      }
      if (restoring && error.expiresSession) {
        try {
          await vault.clear();
        } catch (_) {
          // Session remains expired and cannot use the rejected credential.
        }
        _retryCredentials = null;
        _setState(
          SessionState.expired,
          error: 'Your saved Suchi token is no longer valid.',
          requestId: error.requestId,
        );
      } else {
        _setState(
          SessionState.signedOut,
          error: error.message,
          requestId: error.requestId,
        );
      }
    } catch (_) {
      if (generation != _generation) return;
      _setState(
        SessionState.signedOut,
        error: 'This device could not verify the Suchi server.',
      );
    } finally {
      client?.close();
    }
  }

  Future<String?> _restoreInterruptedOfflineSignOut(
    AccountIdentity account,
  ) async {
    if (onRollbackOfflineSignOut == null) return null;
    try {
      await onRollbackOfflineSignOut!(account);
      return null;
    } catch (_) {
      return 'Offline copies from an interrupted sign-out remain protected. Restart Suchi Companion to retry recovery.';
    }
  }

  void _setState(
    SessionState state, {
    String? error,
    String? requestId,
    bool requiresTwoFactorCode = false,
    bool revocationUnconfirmed = false,
  }) {
    _state = state;
    _requiresTwoFactorCode = requiresTwoFactorCode;
    _revocationUnconfirmed = revocationUnconfirmed;
    _errorMessage = error;
    _requestId = requestId;
    notifyListeners();
  }

  void _closeClient() {
    _client?.close();
    _client = null;
  }

  @override
  void dispose() {
    ++_generation;
    _closeClient();
    super.dispose();
  }
}
