import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:suchi_companion/api/suchi_client.dart';
import 'package:suchi_companion/auth/credential_vault.dart';
import 'package:suchi_companion/auth/pair_screen.dart';
import 'package:suchi_companion/auth/session_controller.dart';
import 'package:suchi_companion/l10n/l10n.dart';
import 'package:suchi_companion/theme/suchi_theme.dart';

String _fixture(String name) =>
    File('test/fixtures/api/v1/$name').readAsStringSync();

void main() {
  testWidgets('does not render credential fields before a verified handshake', (
    tester,
  ) async {
    final requests = <http.Request>[];
    final controller = SessionController(
      vault: _EmptyVault(),
      clientFactory: (origin, token) => SuchiClient(
        origin: origin,
        token: token,
        httpClient: MockClient((request) async {
          requests.add(request);
          return http.Response(
            _fixture('handshake.json'),
            200,
            headers: {'content-type': 'application/json'},
          );
        }),
      ),
    );
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        theme: SuchiTheme.light,
        home: PairScreen(session: controller),
      ),
    );

    expect(find.byKey(const ValueKey('pair-email')), findsNothing);
    expect(find.byKey(const ValueKey('pair-token')), findsNothing);

    await tester.enterText(
      find.byKey(const ValueKey('pair-server')),
      'https://suchi.example.com',
    );
    await tester.ensureVisible(find.byKey(const ValueKey('verify-server')));
    await tester.tap(find.byKey(const ValueKey('verify-server')));
    await tester.pumpAndSettle();

    expect(requests, hasLength(1));
    expect(requests.single.url.path, '/api/handshake');
    expect(requests.single.headers.containsKey('Authorization'), isFalse);
    expect(find.byKey(const ValueKey('pair-email')), findsOneWidget);
    expect(find.byKey(const ValueKey('pair-password')), findsOneWidget);
  });

  group('two-factor pairing form', () {
    final email = find.byKey(const ValueKey('pair-email'));
    final password = find.byKey(const ValueKey('pair-password'));
    final factor = find.byKey(const ValueKey('pair-two-factor-code'));
    final submit = find.byKey(const ValueKey('pair-submit'));
    const recovery = 'ABCD-EFGH-IJKL-MNOP-QRST-UVWX';
    late SessionController controller;
    late List<Map<String, dynamic>> exchanges;

    Future<void> tap(WidgetTester tester, Finder finder) async {
      await tester.ensureVisible(finder);
      await tester.tap(finder);
      await tester.pumpAndSettle();
    }

    Future<void> showChallenge(WidgetTester tester) async {
      const headers = {'content-type': 'application/json'};
      exchanges = [];
      final transport = MockClient((request) async {
        if (request.url.path == '/api/handshake') {
          return http.Response(
            _fixture('handshake.json'),
            200,
            headers: headers,
          );
        }
        if (request.url.path == '/api/whoami') {
          return http.Response(_fixture('whoami.json'), 200, headers: headers);
        }
        final body = jsonDecode(request.body) as Map<String, dynamic>;
        exchanges.add(body);
        return switch (body['two_factor_code']) {
          null => http.Response(
            '{"code":"two_factor_required"}',
            401,
            headers: headers,
          ),
          recovery => http.Response(
            jsonEncode({'token': 'a' * 64}),
            200,
            headers: headers,
          ),
          _ => http.Response(
            '{"code":"invalid_credentials"}',
            401,
            headers: headers,
          ),
        };
      });
      controller = SessionController(
        vault: _EmptyVault(),
        clientFactory: (origin, token) =>
            SuchiClient(origin: origin, token: token, httpClient: transport),
      );
      addTearDown(controller.dispose);
      await tester.pumpWidget(
        MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          theme: SuchiTheme.light,
          home: PairScreen(session: controller),
        ),
      );
      await tester.enterText(
        find.byKey(const ValueKey('pair-server')),
        'https://suchi.example.com',
      );
      await tap(tester, find.byKey(const ValueKey('verify-server')));
      expect(factor, findsNothing);
      await tester.enterText(email, 'reader@example.com');
      await tester.enterText(password, 'secret');
      await tap(tester, submit);
      expect(factor, findsOneWidget);
      expect(find.textContaining('recovery code'), findsOneWidget);
      expect(exchanges.single.containsKey('two_factor_code'), isFalse);
    }

    testWidgets('clears a rejected code and accepts a full recovery code', (
      tester,
    ) async {
      await tester.binding.setSurfaceSize(const Size(320, 640));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await showChallenge(tester);
      final codeInput = tester.widget<TextField>(factor);
      expect(codeInput.obscureText, isTrue);
      await tester.enterText(factor, '000012');
      await tap(tester, submit);
      expect(exchanges.last['two_factor_code'], '000012');
      expect(codeInput.controller!.text, isEmpty);
      expect(find.textContaining('new authenticator'), findsOneWidget);
      await tester.enterText(factor, ' $recovery ');
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pumpAndSettle();
      expect(exchanges.last, {
        'email': 'reader@example.com',
        'password': 'secret',
        'two_factor_code': recovery,
      });
      expect(codeInput.controller!.text, isEmpty);
      expect(controller.state, SessionState.signedIn);
      expect(factor, findsNothing);
    });

    for (final change in ['email', 'password', 'method', 'server']) {
      testWidgets('changing $change discards the pending code', (tester) async {
        await showChallenge(tester);
        final input = tester.widget<TextField>(factor).controller!;
        await tester.enterText(factor, recovery);
        switch (change) {
          case 'email':
            await tester.enterText(email, 'other@example.com');
          case 'password':
            await tester.enterText(password, 'other password');
          case 'method':
            await tap(tester, find.text('API token'));
            await tap(tester, find.text('Email'));
          case 'server':
            await tap(tester, find.text('Change'));
            await tester.enterText(
              find.byKey(const ValueKey('pair-server')),
              'https://other.example.com',
            );
            await tap(tester, find.byKey(const ValueKey('verify-server')));
            expect(tester.widget<TextField>(email).controller!.text, isEmpty);
        }
        await tester.pumpAndSettle();
        expect(input.text, isEmpty);
        expect(factor, findsNothing);
        if (change == 'method' || change == 'server') {
          expect(tester.widget<TextField>(password).controller!.text, isEmpty);
          await tester.enterText(email, 'reader@example.com');
          await tester.enterText(password, 'new password');
        }
        await tap(tester, submit);
        expect(exchanges, hasLength(2));
        expect(exchanges.last.containsKey('two_factor_code'), isFalse);
      });
    }
  });

  testWidgets(
    'network loss at logout shows local success and web instructions',
    (tester) async {
      final controller = SessionController(
        vault: _EmptyVault(),
        clientFactory: (origin, token) => SuchiClient(
          origin: origin,
          token: token,
          httpClient: MockClient((request) async {
            if (request.url.path == '/api/logout') {
              throw const SocketException('offline');
            }
            return http.Response(
              _fixture(
                request.url.path == '/api/handshake'
                    ? 'handshake.json'
                    : 'whoami.json',
              ),
              200,
              headers: {'content-type': 'application/json'},
            );
          }),
        ),
      );
      addTearDown(controller.dispose);
      const address = 'https://suchi.example.com';
      await controller.pairWithToken(serverAddress: address, token: 'a' * 64);
      expect(controller.state, SessionState.signedIn);
      expect(await controller.signOut(), isTrue);

      await tester.binding.setSurfaceSize(const Size(320, 640));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await tester.pumpWidget(
        MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          theme: SuchiTheme.light,
          home: MediaQuery(
            data: const MediaQueryData(
              size: Size(320, 640),
              textScaler: TextScaler.linear(1.5),
            ),
            child: PairScreen(session: controller),
          ),
        ),
      );
      expect(find.textContaining('Signed out on this device.'), findsOneWidget);
      expect(find.textContaining('Settings → Mobile app'), findsOneWidget);
      expect(find.text('Retry'), findsNothing);

      await controller.verifyServerAddress(address);
      await tester.pumpAndSettle();
      expect(find.textContaining('Signed out on this device.'), findsNothing);
    },
  );

  testWidgets('rejects an HTTP DNS origin without making a request', (
    tester,
  ) async {
    var requestCount = 0;
    final controller = SessionController(
      vault: _EmptyVault(),
      clientFactory: (origin, token) => SuchiClient(
        origin: origin,
        token: token,
        httpClient: MockClient((request) async {
          requestCount++;
          return http.Response('', 500);
        }),
      ),
    );
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        theme: SuchiTheme.light,
        home: PairScreen(session: controller),
      ),
    );

    await tester.enterText(
      find.byKey(const ValueKey('pair-server')),
      'http://suchi.example.com',
    );
    await tester.ensureVisible(find.byKey(const ValueKey('verify-server')));
    await tester.tap(find.byKey(const ValueKey('verify-server')));
    await tester.pumpAndSettle();

    expect(requestCount, 0);
    expect(find.textContaining('private literal IP'), findsOneWidget);
    expect(find.byKey(const ValueKey('pair-email')), findsNothing);
  });
}

final class _EmptyVault implements CredentialVault {
  @override
  Future<void> clear() async {}

  @override
  Future<StoredCredentials?> read() async => null;

  @override
  Future<void> save(StoredCredentials credentials) async {}
}
