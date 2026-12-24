import '../api/api_models.dart';
import '../l10n/l10n.dart';

extension DocumentExportLabels on AppLocalizations {
  String shareLinkText(String title, Uri publicUrl) {
    final name = title.replaceAll(RegExp(r'\s+'), ' ').trim();
    return detailSharedLink(
      name.isEmpty ? detailUntitled : name,
      publicUrl.toString(),
    );
  }

  String calendarEventTitle(ReviewedDate event) => detailCalendarSummary(
    dateRole(event.role),
    event.title.isEmpty
        ? detailCalendarUntitled(event.documentId)
        : event.title,
  );
}
