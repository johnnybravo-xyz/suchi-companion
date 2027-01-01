import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../l10n/l10n.dart';
import '../offline/offline_document_store.dart';
import '../theme/suchi_theme.dart';
import '../widgets/adaptive_layout.dart';
import '../widgets/suchi_widgets.dart';
import 'pairing_link.dart';
import 'session_controller.dart';

class PairScreen extends StatefulWidget {
  const PairScreen({required this.session, this.offlineDocuments, super.key});

  final SessionController session;
  final OfflineDocumentStore? offlineDocuments;
  @override
  State<PairScreen> createState() => _PairScreenState();
}

class _PairScreenState extends State<PairScreen> {
  final _server = TextEditingController();
  final _email = TextEditingController();
  final _password = TextEditingController();
  final _twoFactorCode = TextEditingController();
  final _token = TextEditingController();
  final _serverFocus = FocusNode();
  bool _useToken = false;
  bool _readingPairingLink = false;
  LocalizedMessage? _pairingError;
  int _pairingGeneration = 0;
  bool _removingOffline = false;

  @override
  void initState() {
    super.initState();
    _attachSession();
  }

  void _attachSession() {
    final session = widget.session;
    _server.text = (session.preparedOrigin ?? session.origin)?.toString() ?? '';
    session.addListener(_sessionChanged);
  }

  @override
  void didUpdateWidget(covariant PairScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.session != widget.session) {
      oldWidget.session.removeListener(_sessionChanged);
      _clearCredentials();
      _useToken = false;
      _attachSession();
    }
  }

  void _sessionChanged() {
    _pairingGeneration++;
    if (widget.session.preparedOrigin == null) {
      _clearCredentials();
    } else {
      _twoFactorCode.clear();
    }
  }

  void _clearCredentials() {
    _email.clear();
    _password.clear();
    _twoFactorCode.clear();
    _token.clear();
  }

  @override
  void dispose() {
    _pairingGeneration++;
    widget.session.removeListener(_sessionChanged);
    _server.dispose();
    _email.dispose();
    _password.dispose();
    _twoFactorCode.dispose();
    _token.dispose();
    _serverFocus.dispose();
    super.dispose();
  }

  Future<void> _verifyServer() async {
    FocusManager.instance.primaryFocus?.unfocus();
    final session = widget.session;
    final verified = await session.verifyServerAddress(_server.text);
    if (!mounted || widget.session != session) return;
    if (verified) {
      _server.text = session.preparedOrigin.toString();
      setState(() {});
    } else {
      _serverFocus.requestFocus();
    }
  }

  Future<void> _pair() async {
    FocusManager.instance.primaryFocus?.unfocus();
    if (_useToken) {
      await widget.session.pairWithToken(
        serverAddress: _server.text,
        token: _token.text,
      );
    } else {
      await widget.session.pairWithPassword(
        serverAddress: _server.text,
        email: _email.text,
        password: _password.text,
        twoFactorCode: widget.session.requiresTwoFactorCode
            ? _twoFactorCode.text
            : null,
      );
    }
  }

  Future<String?> _readDeviceName() async {
    try {
      final value = await const MethodChannel('page.suchi.companion/pairing')
          .invokeMethod<String>('deviceName')
          .timeout(const Duration(seconds: 2));
      final name = (value ?? '')
          .replaceAll(RegExp(r'[\x00-\x1f\x7f-\x9f]'), ' ')
          .trim();
      return name.isEmpty ? null : String.fromCharCodes(name.runes.take(64));
    } on MissingPluginException {
      return null;
    } on PlatformException {
      return null;
    } on TimeoutException {
      return null;
    }
  }

  Future<void> _readPairingLink({required bool scan}) async {
    if (_readingPairingLink) return;
    final session = widget.session;
    final generation = ++_pairingGeneration;
    setState(() {
      _readingPairingLink = true;
      _pairingError = null;
    });
    bool current() =>
        mounted &&
        identical(widget.session, session) &&
        generation == _pairingGeneration;
    try {
      final String? input;
      if (scan) {
        input = await const MethodChannel('page.suchi.companion/pairing')
            .invokeMethod<String>('scan');
      } else {
        var initialText = '';
        try {
          initialText =
              (await Clipboard.getData(Clipboard.kTextPlain))?.text ?? '';
        } on PlatformException {
          // Native paste controls remain available if clipboard reads fail.
        } on MissingPluginException {
          // Text entry remains available on hosts without a clipboard adapter.
        }
        if (!mounted || !current()) return;
        input = await showDialog<String>(
          context: context,
          builder: (_) => _PastePairingDialog(initialText: initialText),
        );
      }
      if (!mounted || !current() || input == null) return;
      final pairing = PairingLink.parse(input);
      final initialDeviceName = await _readDeviceName();
      if (!mounted || !current()) return;
      final deviceName = await showDialog<String>(
        context: context,
        builder: (context) => _ConfirmPairingDialog(
          pairing: pairing,
          initialDeviceName:
              initialDeviceName ??
              (Theme.of(context).platform == TargetPlatform.iOS
                  ? context.l10n.authDefaultIphone
                  : context.l10n.authDefaultAndroid),
        ),
      );
      if (!current() || deviceName == null) return;
      _server.text = pairing.origin.toString();
      await session.pairWithLink(pairing, deviceName: deviceName);
    } on PairingLinkException catch (error) {
      if (current()) {
        setState(() {
          _pairingError =
              error.originError?.localizedMessage ??
              ((l10n) => l10n.authInvalidPairingLink);
        });
      }
    } on MissingPluginException {
      if (current()) {
        setState(() => _pairingError = (l10n) => l10n.authQrUnavailable);
      }
    } on PlatformException {
      if (current()) {
        setState(() => _pairingError = (l10n) => l10n.authQrFailed);
      }
    } finally {
      if (mounted) setState(() => _readingPairingLink = false);
    }
  }

  Future<void> _removeOfflineCopies() async {
    final store = widget.offlineDocuments;
    if (store == null || _removingOffline || store.totalCount == 0) return;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(context.l10n.authRemoveCopiesTitle),
        content: Text(context.l10n.authRemoveCopiesWarning),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: Text(context.l10n.cancel),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: Text(context.l10n.removeCopies),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    setState(() => _removingOffline = true);
    try {
      await store.clearAll();
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(context.l10n.removeCopiesFailed)),
        );
      }
    } finally {
      if (mounted) setState(() => _removingOffline = false);
    }
  }

  Widget _offlineCleanup() {
    final store = widget.offlineDocuments;
    if (store == null) return const SizedBox.shrink();
    return ListenableBuilder(
      listenable: store,
      builder: (context, _) {
        final count = store.totalCount;
        if (count == 0) return const SizedBox.shrink();
        return Padding(
          padding: const EdgeInsets.only(top: 18),
          child: SuchiCard(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                SectionLabel(context.l10n.authProtectedCopies),
                const SizedBox(height: 10),
                Text(context.l10n.authRemainingCopies(count)),
                const SizedBox(height: 12),
                OutlinedButton.icon(
                  key: const ValueKey('remove-unpaired-offline'),
                  onPressed: _removingOffline ? null : _removeOfflineCopies,
                  icon: const Icon(Icons.delete_sweep_outlined),
                  label: Text(context.l10n.authRemoveOfflineCopies),
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: widget.session,
    builder: (context, _) {
      final session = widget.session;
      final colors = SuchiColors.of(context);
      final authenticating = session.state == SessionState.verifying;
      final busy = authenticating || _readingPairingLink;
      final prepared = session.preparedOrigin;
      final requiresCode = session.requiresTwoFactorCode;
      return Scaffold(
        body: SafeArea(
          child: AdaptiveCenteredContent(
            child: SingleChildScrollView(
              padding: const EdgeInsets.fromLTRB(23, 22, 23, 28),
              child: ConstrainedBox(
                constraints: BoxConstraints(
                  minHeight:
                      MediaQuery.sizeOf(context).height -
                      MediaQuery.paddingOf(context).vertical -
                      50,
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Row(
                      children: [
                        const BrandMark(size: 36),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Text(
                            context.l10n.authPairTitle,
                            style: Theme.of(context).textTheme.headlineMedium,
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 10),
                    Text(
                      context.l10n.authPairPrivacy,
                      style: Theme.of(context).textTheme.bodyMedium
                          ?.copyWith(color: colors.muted),
                    ),
                    if (session.state == SessionState.expired) ...[
                      const SizedBox(height: 18),
                      InlineError(message: context.l10n.authPairAfterExpiry),
                    ],
                    if (session.revocationUnconfirmed) ...[
                      const SizedBox(height: 18),
                      Semantics(
                        liveRegion: true,
                        child: SuchiCard(
                          color: colors.warning.withValues(alpha: 0.10),
                          padding: const EdgeInsets.all(16),
                          child: Text(context.l10n.authRevocationUnconfirmed),
                        ),
                      ),
                    ],
                    _offlineCleanup(),
                    const SizedBox(height: 22),
                    SuchiCard(
                      padding: const EdgeInsets.all(16),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          SectionLabel(context.l10n.authQuickPairing),
                          const SizedBox(height: 10),
                          Text(context.l10n.authGenerateCode),
                          const SizedBox(height: 14),
                          FilledButton.icon(
                            onPressed: busy
                                ? null
                                : () => _readPairingLink(scan: true),
                            icon: const Icon(Icons.qr_code_scanner),
                            label: Text(context.l10n.authScanQr),
                          ),
                          const SizedBox(height: 8),
                          OutlinedButton.icon(
                            onPressed: busy
                                ? null
                                : () => _readPairingLink(scan: false),
                            icon: const Icon(Icons.content_paste),
                            label: Text(context.l10n.authPasteLink),
                          ),
                          if (_pairingError case final message?) ...[
                            const SizedBox(height: 12),
                            InlineError(message: message(context.l10n)),
                          ],
                        ],
                      ),
                    ),
                    const SizedBox(height: 16),
                    SuchiCard(
                      padding: const EdgeInsets.all(16),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          SectionLabel(context.l10n.authManualPairing),
                          const SizedBox(height: 12),
                          TextField(
                            key: const ValueKey('pair-server'),
                            controller: _server,
                            focusNode: _serverFocus,
                            enabled: !busy && prepared == null,
                            keyboardType: TextInputType.url,
                            textInputAction: TextInputAction.go,
                            autocorrect: false,
                            enableSuggestions: false,
                            decoration: InputDecoration(
                              labelText: context.l10n.authServerAddress,
                              hintText: context.l10n.authServerHint,
                              prefixIcon: const Icon(Icons.dns_outlined),
                            ),
                            onSubmitted: prepared == null && !busy
                                ? (_) => _verifyServer()
                                : null,
                          ),
                          if (prepared == null) ...[
                            const SizedBox(height: 13),
                            OutlinedButton.icon(
                              key: const ValueKey('verify-server'),
                              onPressed: busy ? null : _verifyServer,
                              icon: authenticating
                                  ? SizedBox.square(
                                      dimension: 18,
                                      child: CircularProgressIndicator(
                                        strokeWidth: 2,
                                        color: colors.accent,
                                      ),
                                    )
                                  : const Icon(Icons.verified_user_outlined),
                              label: Text(
                                authenticating
                                    ? context.l10n.authVerifyingServer
                                    : context.l10n.authVerifyServer,
                              ),
                            ),
                          ] else ...[
                            const SizedBox(height: 10),
                            Row(
                              children: [
                                Icon(
                                  Icons.check_circle,
                                  size: 18,
                                  color: colors.success,
                                ),
                                const SizedBox(width: 7),
                                Expanded(
                                  child: Text(
                                    prepared.scheme == 'http'
                                        ? context.l10n.authVerifiedDevelopment
                                        : context.l10n.authVerifiedServer,
                                    style: Theme.of(context).textTheme.bodySmall
                                        ?.copyWith(
                                          color: prepared.scheme == 'http'
                                              ? colors.warning
                                              : colors.success,
                                          fontWeight: FontWeight.w600,
                                        ),
                                  ),
                                ),
                                TextButton(
                                  onPressed: busy
                                      ? null
                                      : () {
                                          widget.session.clearPreparedServer();
                                          _serverFocus.requestFocus();
                                        },
                                  child: Text(context.l10n.authChangeServer),
                                ),
                              ],
                            ),
                            const SizedBox(height: 5),
                            SegmentedButton<bool>(
                              segments: [
                                ButtonSegment(
                                  value: false,
                                  label: Text(context.l10n.authEmail),
                                  icon: const Icon(Icons.person_outline),
                                ),
                                ButtonSegment(
                                  value: true,
                                  label: Text(context.l10n.authApiToken),
                                  icon: const Icon(Icons.key_outlined),
                                ),
                              ],
                              selected: {_useToken},
                              onSelectionChanged: busy
                                  ? null
                                  : (selection) => setState(() {
                                      _useToken = selection.single;
                                      _password.clear();
                                      _token.clear();
                                      session.clearPairingFeedback();
                                    }),
                            ),
                            const SizedBox(height: 8),
                            Text(
                              context.l10n.authPairingMethods,
                              style: Theme.of(context).textTheme.bodySmall,
                            ),
                            const SizedBox(height: 13),
                            if (_useToken)
                              TextField(
                                key: const ValueKey('pair-token'),
                                controller: _token,
                                enabled: !busy,
                                obscureText: true,
                                autocorrect: false,
                                enableSuggestions: false,
                                keyboardType: TextInputType.visiblePassword,
                                textInputAction: TextInputAction.done,
                                decoration: InputDecoration(
                                  labelText: context.l10n.authSuchiToken,
                                  prefixIcon: const Icon(Icons.key_outlined),
                                ),
                                onSubmitted: busy ? null : (_) => _pair(),
                              )
                            else ...[
                              TextField(
                                key: const ValueKey('pair-email'),
                                controller: _email,
                                enabled: !busy,
                                keyboardType: TextInputType.emailAddress,
                                textInputAction: TextInputAction.next,
                                autocorrect: false,
                                onChanged: (_) =>
                                    session.clearPairingFeedback(),
                                decoration: InputDecoration(
                                  labelText: context.l10n.authEmailAddress,
                                  prefixIcon: const Icon(Icons.person_outline),
                                ),
                              ),
                              const SizedBox(height: 12),
                              TextField(
                                key: const ValueKey('pair-password'),
                                controller: _password,
                                enabled: !busy,
                                obscureText: true,
                                autocorrect: false,
                                enableSuggestions: false,
                                textInputAction: requiresCode
                                    ? TextInputAction.next
                                    : TextInputAction.done,
                                decoration: InputDecoration(
                                  labelText: context.l10n.authPassword,
                                  prefixIcon: const Icon(Icons.lock_outline),
                                ),
                                onChanged: (_) =>
                                    session.clearPairingFeedback(),
                                onSubmitted: busy || requiresCode
                                    ? null
                                    : (_) => _pair(),
                              ),
                              if (requiresCode) ...[
                                const SizedBox(height: 12),
                                Semantics(
                                  liveRegion: true,
                                  child: Text(context.l10n.authTwoFactorHint),
                                ),
                                const SizedBox(height: 12),
                                TextField(
                                  key: const ValueKey('pair-two-factor-code'),
                                  controller: _twoFactorCode,
                                  enabled: !busy,
                                  autofocus: true,
                                  obscureText: true,
                                  autocorrect: false,
                                  enableSuggestions: false,
                                  enableIMEPersonalizedLearning: false,
                                  keyboardType: TextInputType.visiblePassword,
                                  autofillHints: const [
                                    AutofillHints.oneTimeCode,
                                  ],
                                  textInputAction: TextInputAction.done,
                                  decoration: InputDecoration(
                                    labelText: context.l10n.authTwoFactorCode,
                                    prefixIcon: const Icon(
                                      Icons.shield_outlined,
                                    ),
                                  ),
                                  onSubmitted: busy ? null : (_) => _pair(),
                                ),
                              ],
                            ],
                            const SizedBox(height: 13),
                            FilledButton(
                              key: const ValueKey('pair-submit'),
                              onPressed: busy ? null : _pair,
                              child: Text(
                                authenticating
                                    ? context.l10n.authPairing
                                    : context.l10n.authPairThisDevice,
                              ),
                            ),
                          ],
                        ],
                      ),
                    ),
                    if (session.errorMessage case final message?) ...[
                      const SizedBox(height: 14),
                      InlineError(
                        message: message(context.l10n),
                        requestId: session.requestId,
                        onRetry: session.canRetryStoredCredentials && !busy
                            ? session.retryStoredCredentials
                            : null,
                      ),
                    ],
                    const SizedBox(height: 24),
                    Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Icon(
                          Icons.lock_outline,
                          size: 18,
                          color: colors.success,
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            context.l10n.authVerificationPrivacy,
                            style: Theme.of(context).textTheme.bodySmall,
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      );
    },
  );
}

class _ConfirmPairingDialog extends StatefulWidget {
  const _ConfirmPairingDialog({
    required this.pairing,
    required this.initialDeviceName,
  });

  final PairingLink pairing;
  final String initialDeviceName;

  @override
  State<_ConfirmPairingDialog> createState() => _ConfirmPairingDialogState();
}

class _ConfirmPairingDialogState extends State<_ConfirmPairingDialog> {
  final _form = GlobalKey<FormState>();
  late final _deviceName = TextEditingController(
    text: widget.initialDeviceName,
  );

  @override
  void dispose() {
    _deviceName.dispose();
    super.dispose();
  }

  void _confirm() {
    if (_form.currentState!.validate()) {
      Navigator.pop(context, _deviceName.text.trim());
    }
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: Text(context.l10n.authConfirmServer),
    scrollable: true,
    content: Form(
      key: _form,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          SelectableText(widget.pairing.origin.toString()),
          const SizedBox(height: 14),
          if (widget.pairing.certificateSha256 case final pin?) ...[
            Text(context.l10n.authConfirmCertificate),
            const SizedBox(height: 8),
            SelectableText(
              [for (var i = 0; i < pin.length; i += 8) pin.substring(i, i + 8)]
                  .join(' '),
              textDirection: TextDirection.ltr,
              style: Theme.of(context).textTheme.bodySmall
                  ?.copyWith(fontFamily: SuchiTheme.monoFont),
            ),
          ] else
            Text(context.l10n.authConfirmServerWarning),
          const SizedBox(height: 14),
          TextFormField(
            key: const ValueKey('pair-device-name'),
            controller: _deviceName,
            textCapitalization: TextCapitalization.words,
            textInputAction: TextInputAction.done,
            maxLength: 64,
            decoration: InputDecoration(labelText: context.l10n.authDeviceName),
            validator: (value) {
              final name = (value ?? '').trim();
              if (name.isEmpty) return context.l10n.authDeviceNameRequired;
              if (name.runes.length > 64) {
                return context.l10n.authDeviceNameTooLong;
              }
              if (RegExp(r'[\x00-\x1f\x7f-\x9f]').hasMatch(name)) {
                return context.l10n.authDeviceNameInvalid;
              }
              return null;
            },
            onFieldSubmitted: (_) => _confirm(),
          ),
          const SizedBox(height: 6),
          Text(context.l10n.authDeviceNameHint),
          if (widget.pairing.origin.scheme == 'http') ...[
            const SizedBox(height: 10),
            Text(context.l10n.authHttpWarning),
          ],
        ],
      ),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: Text(context.l10n.cancel),
      ),
      FilledButton(
        onPressed: _confirm,
        child: Text(context.l10n.authPairThisDevice),
      ),
    ],
  );
}

class _PastePairingDialog extends StatefulWidget {
  const _PastePairingDialog({required this.initialText});

  final String initialText;

  @override
  State<_PastePairingDialog> createState() => _PastePairingDialogState();
}

class _PastePairingDialogState extends State<_PastePairingDialog> {
  late final _controller = TextEditingController(text: widget.initialText);

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: Text(context.l10n.authPasteLink),
    scrollable: true,
    content: TextField(
      controller: _controller,
      autofocus: true,
      obscureText: true,
      autocorrect: false,
      enableSuggestions: false,
      keyboardType: TextInputType.visiblePassword,
      decoration: InputDecoration(labelText: context.l10n.authPairingLink),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: Text(context.l10n.cancel),
      ),
      FilledButton(
        onPressed: () => Navigator.pop(context, _controller.text),
        child: Text(context.l10n.authReviewServer),
      ),
    ],
  );
}
