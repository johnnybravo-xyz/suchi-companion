import 'package:flutter/widgets.dart';

import '../api/api_error.dart';
import 'generated/app_localizations.dart';

export 'generated/app_localizations.dart' show AppLocalizations;

typedef LocalizedMessage = String Function(AppLocalizations l10n);

extension LocalizedContext on BuildContext {
  AppLocalizations get l10n => AppLocalizations.of(this);
}

/// Background tasks have no widget tree. Resolve the same OS language as the app.
AppLocalizations get deviceL10n => lookupAppLocalizations(
  basicLocaleListResolution(
    WidgetsBinding.instance.platformDispatcher.locales,
    AppLocalizations.supportedLocales,
  ),
);

extension ArchiveLabels on AppLocalizations {
  String sensitivityLabel(String value) => switch (value) {
    'public' => publicLabel,
    'internal' => internalLabel,
    'restricted' => restricted,
    'confidential' => confidential,
    _ => sensitive,
  };

  String dateRole(String role) => switch (role) {
    'issued' => dateIssued,
    'due' => dateDue,
    'start' => dateStart,
    'end' => dateEnd,
    'expiry' => dateExpiry,
    'renewal' => dateRenewal,
    'service' => dateService,
    _ => dateOther,
  };

  String apiMessage(ApiException error, {String? fallback}) {
    if (error.code == 'pairing_certificate') return apiPairingCertificate;
    if (error.statusCode == 423) return apiLocked;
    if (error.statusCode == 413) return apiTooLarge;
    if (error.statusCode == 429) return error.message ?? apiRateLimited;
    if (error.statusCode == 404 && fallback != null) return apiNotFound;
    return switch (error.kind) {
      ApiFailureKind.network || ApiFailureKind.timeout => apiNetwork,
      ApiFailureKind.redirect => apiRedirect,
      ApiFailureKind.incompatibleServer => apiIncompatible,
      ApiFailureKind.malformedResponse => fallback ?? apiMalformed,
      ApiFailureKind.forbidden => apiForbidden,
      ApiFailureKind.cancelled => apiRequestPaused,
      ApiFailureKind.server when fallback != null => apiServer,
      _ when fallback != null => fallback,
      _ when error.statusCode == null => apiRejected,
      _ =>
        error.message ??
            switch (error.statusCode) {
              400 => apiBadRequest,
              401 => apiUnauthorized,
              404 => apiItemMissing,
              409 => apiConflict,
              _ =>
                error.kind == ApiFailureKind.server ? apiServer : apiRejected,
            },
    };
  }
}
