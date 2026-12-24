import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:intl/intl.dart';

import '../api/api_error.dart';
import '../api/api_models.dart';
import '../api/suchi_client.dart';
import '../auth/account_identity.dart';
import '../auth/session_controller.dart';
import '../l10n/l10n.dart';
import '../scan/storage_protection.dart';
import '../widgets/adaptive_layout.dart';
import 'calendar_export.dart';
import 'document_export_labels.dart';
import 'document_files.dart';

class DocumentCalendarSheet extends StatefulWidget {
  const DocumentCalendarSheet({
    required this.document,
    required this.client,
    required this.session,
    required this.files,
    super.key,
  });

  final DocumentDetail document;
  final SuchiClient client;
  final SessionController session;
  final DocumentFiles files;

  @override
  State<DocumentCalendarSheet> createState() => _DocumentCalendarSheetState();
}

class _DocumentCalendarSheetState extends State<DocumentCalendarSheet>
    with WidgetsBindingObserver {
  late final AccountIdentity? _identity;
  List<ReviewedDate> _dates = const [];
  ReviewedDate? _selected;
  CalendarReminder _reminder = CalendarReminder.none;
  LocalizedMessage? _error;
  bool _busy = true;
  bool _writing = false;

  bool get _sameAccount =>
      mounted &&
      widget.session.state == SessionState.signedIn &&
      widget.session.identity == _identity &&
      identical(widget.client, widget.session.client) &&
      widget.session.user?.canReviewDates == true;

  bool get _current => _sameAccount && ModalRoute.isCurrentOf(context) == true;

  @override
  void initState() {
    super.initState();
    _identity = widget.session.identity;
    WidgetsBinding.instance.addObserver(this);
    _load();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed) _close();
  }

  @override
  void didHaveMemoryPressure() => _close();

  void _close() {
    final route = ModalRoute.of(context)!;
    if (!route.isActive) return;
    // A dropdown can be above the sheet when sensitive content is concealed.
    Navigator.of(context).popUntil((candidate) => candidate == route);
    Navigator.pop(context);
  }

  void _select(ReviewedDate date) {
    _selected = date;
    _reminder = CalendarReminder.forRole(date.role);
  }

  Future<void> _load() async {
    if (!_sameAccount) return;
    setState(() {
      _error = null;
      _busy = true;
    });
    try {
      final dates = await widget.client.reviewedDates(widget.document);
      if (!_current) return;
      _dates = dates;
      if (dates.isNotEmpty) _select(dates.first);
    } on ApiException catch (error) {
      if (_current) _failed(error);
    } finally {
      if (_current) setState(() => _busy = false);
    }
  }

  void _failed(ApiException error) {
    if (error.expiresSession) {
      widget.session.expire(error);
      return;
    }
    _selected = null;
    _dates = const [];
    _error = (l10n) =>
        l10n.apiMessage(error, fallback: l10n.detailCalendarVerifyError);
  }

  Future<void> _export({required bool share}) async {
    final date = _selected;
    if (!_current || date == null || _busy) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      // The sheet may have stayed open across a permission or metadata change.
      final dates = await widget.client.reviewedDates(widget.document);
      if (!mounted || !_current) return;
      if (!dates.any(
        (item) =>
            item.id == date.id &&
            item.reviewedAt == date.reviewedAt &&
            item.date == date.date &&
            item.role == date.role &&
            item.title == date.title,
      )) {
        _selected = null;
        _dates = const [];
        _error = (l10n) => l10n.detailCalendarChanged;
        return;
      }
      final l10n = context.l10n;
      final calendar = CalendarFile(
        event: date,
        summary: l10n.calendarEventTitle(date),
        description: l10n.detailCalendarDescription,
        origin: widget.client.origin,
        systemCode: widget.session.user!.systemCode,
        reminder: _reminder,
        now: DateTime.now(),
      );
      _writing = true;
      await widget.files.handoffCalendar(calendar, share: share);
      _writing = false;
      if (_current) _close();
    } on ApiException catch (error) {
      if (_current) _failed(error);
    } on StorageCapacityException {
      _error = (l10n) => l10n.storageFull;
    } on FileSystemException {
      _error = (l10n) => l10n.detailCalendarSaveError;
    } on PlatformException catch (error) {
      _error = (l10n) => error.code == 'viewer_unavailable'
          ? l10n.detailCalendarViewerMissing
          : l10n.detailCalendarOpenError;
    } finally {
      _writing = false;
      if (_current) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final style = Theme.of(context).textTheme;
    final selected = _selected;
    final l10n = context.l10n;
    final format = DateFormat.yMMMd(l10n.localeName);
    String label(ReviewedDate date) => l10n.detailCalendarDate(
      l10n.dateRole(date.role),
      format.format(date.date),
    );
    String reminderLabel(CalendarReminder reminder) => switch (reminder) {
      CalendarReminder.none => l10n.detailCalendarNoReminder,
      CalendarReminder.onDay => l10n.detailCalendarReminderOnDay,
      CalendarReminder.day => l10n.detailCalendarReminderDays(1),
      CalendarReminder.week => l10n.detailCalendarReminderDays(7),
      CalendarReminder.thirtyDays => l10n.detailCalendarReminderDays(30),
      CalendarReminder.sixtyDays => l10n.detailCalendarReminderDays(60),
      CalendarReminder.ninetyDays => l10n.detailCalendarReminderDays(90),
    };
    return PopScope<void>(
      onPopInvokedWithResult: (didPop, _) {
        if (didPop && _writing) widget.files.cancelPending();
      },
      child: AdaptiveSheetContent(
        child: SafeArea(
          child: SingleChildScrollView(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              mainAxisSize: MainAxisSize.min,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        l10n.detailCalendarAdd,
                        style: style.headlineSmall,
                      ),
                    ),
                    CloseButton(onPressed: _close),
                  ],
                ),
                const SizedBox(height: 12),
                if (_error case final error?) ...[
                  Text(
                    error(l10n),
                    style: TextStyle(
                      color: Theme.of(context).colorScheme.error,
                    ),
                  ),
                  if (selected == null)
                    OutlinedButton(onPressed: _load, child: Text(l10n.retry)),
                ],
                if (selected != null) ...[
                  Text(selected.title, style: style.titleMedium),
                  const SizedBox(height: 12),
                  if (_dates.length == 1)
                    Text(label(selected))
                  else
                    DropdownButtonFormField<ReviewedDate>(
                      initialValue: selected,
                      isExpanded: true,
                      itemHeight: null,
                      borderRadius: BorderRadius.circular(14),
                      decoration: InputDecoration(
                        labelText: l10n.detailCalendarReviewedDate,
                      ),
                      items: [
                        for (final date in _dates)
                          DropdownMenuItem(
                            value: date,
                            child: Text(label(date)),
                          ),
                      ],
                      onChanged: _busy
                          ? null
                          : (date) {
                              if (date != null) setState(() => _select(date));
                            },
                    ),
                  const SizedBox(height: 16),
                  DropdownButtonFormField<CalendarReminder>(
                    key: ValueKey(selected.id),
                    initialValue: _reminder,
                    isExpanded: true,
                    itemHeight: null,
                    borderRadius: BorderRadius.circular(14),
                    decoration: InputDecoration(
                      labelText: l10n.detailCalendarReminder,
                    ),
                    items: [
                      for (final option in CalendarReminder.values)
                        DropdownMenuItem(
                          value: option,
                          child: Text(reminderLabel(option)),
                        ),
                    ],
                    onChanged: _busy
                        ? null
                        : (value) {
                            if (value != null) {
                              setState(() => _reminder = value);
                            }
                          },
                  ),
                  const SizedBox(height: 16),
                  Text(l10n.detailCalendarPrivacy, style: style.bodySmall),
                  const SizedBox(height: 16),
                  if (Platform.isAndroid) ...[
                    FilledButton.icon(
                      onPressed: _busy ? null : () => _export(share: false),
                      icon: const Icon(Icons.event_outlined),
                      label: Text(l10n.detailCalendarOpen),
                    ),
                    const SizedBox(height: 8),
                  ],
                  FilledButton.tonalIcon(
                    onPressed: _busy ? null : () => _export(share: true),
                    icon: const Icon(Icons.ios_share_outlined),
                    label: Text(l10n.detailCalendarShare),
                  ),
                ] else if (!_busy && _error == null)
                  Text(l10n.detailCalendarEmpty),
                if (_busy) const LinearProgressIndicator(),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
