import 'dart:convert';
import 'dart:typed_data';

import '../api/api_models.dart';
import '../auth/server_origin.dart';

enum CalendarReminder {
  none(null, 'No reminder'),
  onDay('PT0S', 'On the day'),
  day('-P1D', '1 day before'),
  week('-P7D', '7 days before'),
  thirtyDays('-P30D', '30 days before'),
  sixtyDays('-P60D', '60 days before'),
  ninetyDays('-P90D', '90 days before');

  const CalendarReminder(this.trigger, this.label);
  final String? trigger;
  final String label;

  static CalendarReminder forRole(String role) => switch (role) {
    'due' => day,
    'expiry' || 'renewal' => week,
    _ => none,
  };
}

final class CalendarFile {
  const CalendarFile._(this.filename, this.bytes);

  final String filename;
  final Uint8List bytes;

  factory CalendarFile({
    required ReviewedDate event,
    required Uri origin,
    required String systemCode,
    required CalendarReminder reminder,
    required DateTime now,
  }) {
    final root = ServerOrigin.parse(origin.toString()).resolve('/');
    final system = systemCode.isEmpty
        ? ''
        : '?system=${Uri.encodeComponent(systemCode)}';
    final link = '$root#/doc/${event.documentId}$system';
    final title = event.title.isEmpty
        ? 'Document #${event.documentId}'
        : event.title;
    final summary = _escape('${event.roleLabel}: $title');
    final date = event.date.toIso8601String().substring(0, 10);
    final end = event.date.add(const Duration(days: 1));
    final stamp = now.toUtc().toIso8601String().substring(0, 19);
    final lines = [
      'BEGIN:VCALENDAR',
      'VERSION:2.0',
      'PRODID:-//Suchi//Document dates//EN',
      'BEGIN:VEVENT',
      'UID:${_escape('$root#suchi-date-${event.id}-${event.reviewedAt}')}',
      'DTSTAMP:${stamp.replaceAll('-', '').replaceAll(':', '')}Z',
      'DTSTART;VALUE=DATE:${date.replaceAll('-', '')}',
      'DTEND;VALUE=DATE:${end.toIso8601String().substring(0, 10).replaceAll('-', '')}',
      'SUMMARY:$summary',
      'DESCRIPTION:Reviewed document date from Suchi.\\n${_escape(link)}',
      'URL:$link',
      'CLASS:PRIVATE',
      'TRANSP:TRANSPARENT',
      if (reminder.trigger case final trigger?) ...[
        'BEGIN:VALARM',
        'ACTION:DISPLAY',
        'TRIGGER:$trigger',
        'DESCRIPTION:$summary',
        'END:VALARM',
      ],
      'END:VEVENT',
      'END:VCALENDAR',
    ];
    final output = BytesBuilder(copy: false);
    for (final line in lines) {
      // RFC 5545: at most 75 UTF-8 octets including continuation whitespace.
      final bytes = utf8.encode(line);
      var start = 0;
      var limit = 75;
      while (limit < bytes.length) {
        while (bytes[limit] & 0xc0 == 0x80) {
          limit--;
        }
        output.add(Uint8List.sublistView(bytes, start, limit));
        output.add(const [13, 10, 32]);
        start = limit;
        limit += 74;
      }
      output.add(start == 0 ? bytes : Uint8List.sublistView(bytes, start));
      output.add(const [13, 10]);
    }
    return CalendarFile._(
      'suchi-date-${event.id}-$date.ics',
      output.takeBytes(),
    );
  }

  static String _escape(String value) => value
      .replaceAll(RegExp(r'[\x00-\x08\x0b\x0c\x0e-\x1f\x7f]'), '')
      .replaceAll(r'\', r'\\')
      .replaceAll(RegExp(r'\r\n?|\n'), r'\n')
      .replaceAll(';', r'\;')
      .replaceAll(',', r'\,');
}
