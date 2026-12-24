import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart' show Locale;
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:suchi_companion/api/api_models.dart';
import 'package:suchi_companion/api/suchi_client.dart';
import 'package:suchi_companion/auth/server_origin.dart';
import 'package:suchi_companion/detail/calendar_export.dart';
import 'package:suchi_companion/detail/document_export_labels.dart';
import 'package:suchi_companion/detail/document_files.dart';
import 'package:suchi_companion/l10n/l10n.dart';
import 'package:suchi_companion/scan/storage_protection.dart';

class _Capacity implements StorageCapacity {
  final checked = Completer<void>();
  final result = Completer<int>();

  @override
  Future<int> availableBytes(String absolutePath) {
    checked.complete();
    return result.future;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late AppLocalizations l10n;
  setUpAll(() async {
    l10n = await AppLocalizations.delegate.load(const Locale('en'));
  });
  final document = DocumentDetail.fromJson(
    jsonDecode(
      File('test/fixtures/api/v1/document-detail.json').readAsStringSync(),
    ),
  );
  final origin = Uri.parse('https://suchi.example.com:8443');
  const row = {
    'id': 81,
    'document_id': 91,
    'document_title': 'Home insurance',
    'type': 'date',
    'role': 'renewal',
    'status': 'accepted',
    'reviewed_at': 1780200000,
    'value': {'date': '2028-02-29', 'precision': 'day'},
    'sort_value': '2028-02-29',
    'evidence_text': 'Private quotation',
  };
  final date = ReviewedDate.maybeFromJson(row, document)!;
  CalendarFile file({
    ReviewedDate? event,
    Uri? server,
    CalendarReminder? reminder,
  }) => CalendarFile(
    event: event ?? date,
    summary: l10n.calendarEventTitle(event ?? date),
    description: l10n.detailCalendarDescription,
    origin: server ?? origin,
    systemCode: 'S02',
    reminder: reminder ?? CalendarReminder.forRole((event ?? date).role),
    now: DateTime.parse('2026-09-06T10:34:56.789-02:00'),
  );
  String unfold(CalendarFile file) =>
      utf8.decode(file.bytes).replaceAll('\r\n ', '');

  test(
    'one private all-day event links to the captured system without evidence',
    () {
      final result = file();
      expect(result.filename, 'suchi-date-81-2028-02-29.ics');
      expect(unfold(result).split('\r\n'), [
        'BEGIN:VCALENDAR',
        'VERSION:2.0',
        'PRODID:-//Suchi//Document dates//EN',
        'BEGIN:VEVENT',
        'UID:https://suchi.example.com:8443/#suchi-date-81-1780200000',
        'DTSTAMP:20260906T123456Z',
        'DTSTART;VALUE=DATE:20280229',
        'DTEND;VALUE=DATE:20280301',
        'SUMMARY:Renewal: Home insurance',
        r'DESCRIPTION:Reviewed document date from Suchi.\nhttps://suchi.example.com:8443/#/doc/91?system=S02',
        'URL:https://suchi.example.com:8443/#/doc/91?system=S02',
        'CLASS:PRIVATE',
        'TRANSP:TRANSPARENT',
        'BEGIN:VALARM',
        'ACTION:DISPLAY',
        'TRIGGER:-P7D',
        'DESCRIPTION:Renewal: Home insurance',
        'END:VALARM',
        'END:VEVENT',
        'END:VCALENDAR',
        '',
      ]);
    },
  );

  test(
    'calendar handoff preserves the reserve and cancels on identity cleanup',
    () async {
      final directory = await Directory.systemTemp.createTemp(
        'suchi-ics-test-',
      );
      addTearDown(() => directory.delete(recursive: true));
      const channel = MethodChannel('test.suchi/calendar-files');
      final calls = <String>[];
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(channel, (call) async {
        calls.add(call.method);
        return null;
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      final event = file();
      final low = _Capacity()
        ..result.complete(
          minimumFreeStorageReserveBytes + event.bytes.length - 1,
        );
      final blocked = DocumentFiles(
        root: directory,
        channel: channel,
        storageCapacity: low,
      );
      await expectLater(
        blocked.handoffCalendar(event, share: true),
        throwsA(isA<StorageCapacityException>()),
      );

      final capacity = _Capacity();
      final files = DocumentFiles(
        root: directory,
        channel: channel,
        storageCapacity: capacity,
      );
      final handoff = files.handoffCalendar(event, share: false);
      await capacity.checked.future;
      final cleanup = files.clear();
      capacity.result.complete(
        minimumFreeStorageReserveBytes + event.bytes.length,
      );
      await handoff;
      await cleanup;
      expect(calls, ['dismiss']);
      expect(await directory.list().toList(), isEmpty);
    },
  );

  test('reminder overrides do not change event identity', () {
    const triggers = {
      CalendarReminder.none: null,
      CalendarReminder.onDay: 'PT0S',
      CalendarReminder.day: '-P1D',
      CalendarReminder.week: '-P7D',
      CalendarReminder.thirtyDays: '-P30D',
      CalendarReminder.sixtyDays: '-P60D',
      CalendarReminder.ninetyDays: '-P90D',
    };
    for (final option in CalendarReminder.values) {
      final output = unfold(file(reminder: option));
      expect(
        output,
        contains(
          'UID:https://suchi.example.com:8443/#suchi-date-81-1780200000',
        ),
      );
      if (triggers[option] case final trigger?) {
        expect(output, contains('\r\nTRIGGER:$trigger\r\n'));
      } else {
        expect(output, isNot(contains('VALARM')));
      }
    }
    for (final role in [
      'issued',
      'due',
      'start',
      'end',
      'expiry',
      'service',
      'other',
    ]) {
      final event = ReviewedDate.maybeFromJson({
        ...row,
        'role': role,
      }, document)!;
      final output = unfold(file(event: event));
      expect(output, switch (role) {
        'due' => contains('TRIGGER:-P1D'),
        'expiry' => contains('TRIGGER:-P7D'),
        _ => isNot(contains('VALARM')),
      });
    }
  });

  test('folds Unicode by octet and escapes title content as text', () {
    final title = 'A, B; C\\D\r\nBEGIN:VEVENT\u0000${'नेपाल' * 20}';
    final result = file(
      event: ReviewedDate.maybeFromJson({
        ...row,
        'document_title': title,
      }, document)!,
    );
    for (final line in utf8.decode(result.bytes).split('\r\n')) {
      expect(utf8.encode(line).length, lessThanOrEqualTo(75));
    }
    final lines = unfold(result).split('\r\n');
    expect(lines.where((line) => line == 'BEGIN:VEVENT'), hasLength(1));
    expect(
      lines,
      contains(r'SUMMARY:Renewal: A\, B\; C\\D\nBEGIN:VEVENT' + 'नेपाल' * 20),
    );
  });

  test(
    'refuses credentials, path, query or fragment in the supplied origin',
    () {
      for (final unsafe in [
        'https://token@archive.test',
        'https://archive.test/s/x',
        'https://archive.test/?token=x',
        'https://archive.test/#/doc/1',
        'file:///tmp',
      ]) {
        expect(
          () => file(server: Uri.parse(unsafe)),
          throwsA(isA<ServerOriginException>()),
        );
      }
    },
  );

  test('legacy reviewed dates export as exact days', () async {
    final client = SuchiClient(
      origin: origin,
      token: 'a' * 64,
      httpClient: MockClient((request) async {
        expect(request.url.queryParameters['precision'], 'day');
        return http.Response(
          jsonEncode({
            'count': 2,
            'results': [
              {...row, 'id': 80, 'reviewed_at': null},
              {
                ...row,
                'value': {'date': '2028-02-29'},
              },
            ],
          }),
          200,
          headers: {'content-type': 'application/json'},
        );
      }),
    );
    final dates = await client.reviewedDates(document);
    expect(unfold(file(event: dates.single)), unfold(file()));
  });

  test(
    'never exports unreviewed, partial, impossible or out-of-scope days',
    () {
      for (final change in [
        {'reviewed_at': null},
        {
          'value': {'date': '2028-01-01', 'precision': 'year'},
        },
        {
          'value': {'date': '2028-02-01', 'precision': 'month'},
        },
        {
          'value': {'date': '2028-02-29', 'precision': null},
        },
        {
          'value': {'date': '9999-12-31', 'precision': 'day'},
          'sort_value': '9999-12-31',
        },
      ]) {
        expect(
          ReviewedDate.maybeFromJson({...row, ...change}, document),
          isNull,
        );
      }
      for (final change in [
        {'status': 'pending'},
        {'status': 'rejected'},
        {'type': 'unknown'},
        {'reviewed_at': 0},
        {'reviewed_at': '1'},
        {'document_id': 92},
        {'document_sensitivity': 'restricted'},
        {'role': 'deadline'},
        {'id': 0},
        {
          'value': {'date': '2028-02-28'},
        },
        {
          'value': {'date': '2027-02-29'},
          'sort_value': '2027-02-29',
        },
        for (final day in [
          '0000-01-01',
          '2027-02-29',
          '2026-2-02',
          '2028-02-29\r\n',
        ])
          {
            'value': {'date': day, 'precision': 'day'},
            'sort_value': day,
          },
      ]) {
        expect(
          () => ReviewedDate.maybeFromJson({...row, ...change}, document),
          throwsA(isA<ApiFormatException>()),
        );
      }
    },
  );

  test(
    'pages past automatic dates without following a supplied next URL',
    () async {
      final client = SuchiClient(
        origin: origin,
        token: 'a' * 64,
        httpClient: MockClient((request) async {
          expect(request.url.origin, origin.origin);
          expect(request.url.path, '/api/intelligence/');
          final page = request.url.queryParameters['page'];
          expect(request.url.queryParameters, {
            'document_ids': '91',
            'type': 'date',
            'status': 'accepted',
            'precision': 'day',
            'page': page,
            'page_size': '500',
          });
          return http.Response(
            jsonEncode({
              'count': 2,
              'next': 'https://other.test/',
              'results': [
                if (page == '1') {...row, 'reviewed_at': null} else row,
              ],
            }),
            200,
            headers: {'content-type': 'application/json'},
          );
        }),
      );
      final result = await client.reviewedDates(document);
      expect(result.single.id, 81);
    },
  );
}
