import 'dart:convert';
import 'dart:io';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:suchi_companion/api/api_models.dart';
import 'package:suchi_companion/auth/credential_vault.dart';

const _key = 'suchi.mobile.credentials.v1';
const _token =
    'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() => FlutterSecureStorage.setMockInitialValues({}));

  test('round-trips a verified user snapshot with the credential', () async {
    final vault = SecureCredentialVault();
    final snapshot = UserSelf.fromJson(
      jsonDecode(File('test/fixtures/api/v1/whoami.json').readAsStringSync()),
    );

    await vault.save(
      StoredCredentials(
        origin: Uri.parse('https://suchi.example.com'),
        token: _token,
        certificateSha256: 'ab' * 32,
        userSnapshot: snapshot,
      ),
    );
    final restored = await vault.read();

    expect(restored?.origin, Uri.parse('https://suchi.example.com'));
    expect(restored?.token, _token);
    expect(restored?.certificateSha256, 'ab' * 32);
    expect(restored?.userSnapshot?.userId, 7);
    expect(restored?.userSnapshot?.systemId, 1);
    expect(restored?.userSnapshot?.scopes, [
      'documents:read',
      'documents:write',
    ]);
  });

  test(
    'keeps the filing tree distinct from the offline account identity',
    () async {
      final vault = SecureCredentialVault();
      final value = jsonDecode(
        File('test/fixtures/api/v1/whoami.json').readAsStringSync(),
      ) as Map<String, dynamic>;
      value['filing_tree_name'] = 'Solo filing';
      await vault.save(
        StoredCredentials(
          origin: Uri.parse('https://suchi.example.com'),
          token: _token,
          userSnapshot: UserSelf.fromJson(value),
        ),
      );
      final user = (await vault.read())!.userSnapshot!;
      expect(user.filingTreeName, 'Solo filing');
      expect(user.systemName, 'Archive');
      expect(user.systemId, 1);
    },
  );

  test(
    'reads legacy credentials without treating them as verified offline',
    () async {
      FlutterSecureStorage.setMockInitialValues({
        _key: jsonEncode({
          'origin': 'https://suchi.example.com',
          'token': _token,
        }),
      });

      final restored = await SecureCredentialVault().read();

      expect(restored?.token, _token);
      expect(restored?.userSnapshot, isNull);
    },
  );

  test(
    'deletes malformed or under-scoped snapshots instead of trusting them',
    () async {
      final snapshot = jsonDecode(
        File('test/fixtures/api/v1/whoami.json').readAsStringSync(),
      ) as Map<String, dynamic>..['scopes'] = ['documents:read'];
      FlutterSecureStorage.setMockInitialValues({
        _key: jsonEncode({
          'origin': 'https://suchi.example.com',
          'token': _token,
          'user_snapshot': snapshot,
        }),
      });
      final vault = SecureCredentialVault();

      expect(await vault.read(), isNull);
      expect(await vault.read(), isNull);
    },
  );

  test(
    'deletes snapshots with fields the stored schema does not own',
    () async {
      final snapshot = jsonDecode(
        File('test/fixtures/api/v1/whoami.json').readAsStringSync(),
      ) as Map<String, dynamic>..['unexpected'] = true;
      FlutterSecureStorage.setMockInitialValues({
        _key: jsonEncode({
          'origin': 'https://suchi.example.com',
          'token': _token,
          'user_snapshot': snapshot,
        }),
      });

      expect(await SecureCredentialVault().read(), isNull);
    },
  );

  test('never downgrades a broken pin to ordinary HTTPS', () async {
    for (final pin in [null, '', 'not a hash', 42]) {
      FlutterSecureStorage.setMockInitialValues({
        _key: jsonEncode({
          'origin': 'https://suchi.example.com',
          'token': _token,
          'cert_sha256': pin,
        }),
      });
      expect(await SecureCredentialVault().read(), isNull);
    }
  });

  test('deletes an oversized credential record before decoding it', () async {
    FlutterSecureStorage.setMockInitialValues({
      _key: jsonEncode({
        'origin': 'https://suchi.example.com',
        'token': _token,
        'padding': 'x' * (64 * 1024),
      }),
    });

    expect(await SecureCredentialVault().read(), isNull);
  });
}
