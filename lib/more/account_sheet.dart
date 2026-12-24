import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:url_launcher/url_launcher.dart';

import '../auth/session_controller.dart';
import '../l10n/l10n.dart';
import '../theme/suchi_theme.dart';
import '../widgets/adaptive_layout.dart';

Future<void> showAccountDetails(
  BuildContext context,
  SessionController session,
) async {
  final identity = session.identity;
  final user = session.user;
  final origin = session.origin;
  if (identity == null || user == null || origin == null) return;
  ModalRoute<void>? sheet;
  var invalidated = false;
  void accountChanged() {
    if (session.identity == identity &&
        (session.state == SessionState.signedIn ||
            session.state == SessionState.offline)) {
      return;
    }
    invalidated = true;
    scheduleMicrotask(() {
      final route = sheet;
      if (route != null && route.isActive) route.navigator?.removeRoute(route);
    });
  }

  session.addListener(accountChanged);
  try {
    await showModalBottomSheet<void>(
      context: context,
      useRootNavigator: true,
      isScrollControlled: true,
      useSafeArea: true,
      backgroundColor: SuchiColors.of(context).paper,
      sheetAnimationStyle: SuchiMotion.sheetStyle(context),
      builder: (context) {
        sheet = ModalRoute.of<void>(context);
        return ListenableBuilder(
          listenable: session,
          builder: (context, _) {
            if (invalidated) {
              accountChanged();
              return const SizedBox.shrink();
            }
            final offline = session.state == SessionState.offline;
            final colors = SuchiColors.of(context);
            final type = Theme.of(context).textTheme;
            return AdaptiveSheetContent(
              child: SingleChildScrollView(
                padding: EdgeInsets.only(
                  bottom: MediaQuery.paddingOf(context).bottom,
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Row(
                      children: [
                        Expanded(
                          child: Text(
                            context.l10n.moreAccountDetails,
                            style: type.titleLarge,
                          ),
                        ),
                        TextButton(
                          onPressed: () => Navigator.pop(context),
                          child: Text(context.l10n.close),
                        ),
                      ],
                    ),
                    const SizedBox(height: 16),
                    SelectableText(user.label, style: type.headlineSmall),
                    if (user.label != user.email) SelectableText(user.email),
                    if (user.filingTreeName case final name?
                        when name.isNotEmpty) ...[
                      const SizedBox(height: 20),
                      Text(
                        context.l10n.moreFilingTree,
                        style: SuchiTheme.monoLabel.copyWith(
                          color: colors.muted,
                        ),
                      ),
                      const SizedBox(height: 6),
                      SelectableText(name),
                    ],
                    const SizedBox(height: 20),
                    Text(
                      context.l10n.moreVerifiedHost,
                      style: SuchiTheme.monoLabel.copyWith(color: colors.muted),
                    ),
                    const SizedBox(height: 6),
                    SelectableText(user.instanceHost),
                    SelectableText(origin.toString(), style: type.bodySmall),
                    const SizedBox(height: 12),
                    Row(
                      children: [
                        Icon(
                          offline
                              ? Icons.cloud_off_outlined
                              : Icons.cloud_done_outlined,
                          color: offline ? colors.warning : colors.success,
                          size: 18,
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            offline
                                ? context.l10n.moreWorkingOffline
                                : context.l10n.moreSignedIn,
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 16),
                    if (offline)
                      OutlinedButton.icon(
                        onPressed: session.canRetryStoredCredentials
                            ? () {
                                Navigator.pop(context);
                                session.retryStoredCredentials();
                              }
                            : null,
                        icon: const Icon(Icons.refresh),
                        label: Text(context.l10n.moreRetryConnection),
                      )
                    else
                      OutlinedButton.icon(
                        onPressed: () async {
                          if (invalidated || session.identity != identity) {
                            return;
                          }
                          try {
                            if (await launchUrl(
                              origin,
                              mode: LaunchMode.externalApplication,
                            )) {
                              return;
                            }
                          } on PlatformException {
                            // Some platforms throw instead of returning false.
                          }
                          if (context.mounted && !invalidated) {
                            ScaffoldMessenger.of(context).showSnackBar(
                              SnackBar(
                                content: Text(context.l10n.moreWebAppFailed),
                              ),
                            );
                          }
                        },
                        icon: const Icon(Icons.open_in_browser),
                        label: Text(context.l10n.moreOpenWebApp),
                      ),
                  ],
                ),
              ),
            );
          },
        );
      },
    );
  } finally {
    session.removeListener(accountChanged);
  }
}
