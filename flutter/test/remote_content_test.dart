import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:advent_calendar/advent_calendar.dart';
// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:timezone/data/latest.dart' as zones;

import 'fixtures/accepted_calendar.dart';

final endpoint = Uri.https('test.invalid', '/calendar.json');
const first = 'december-2026-01', third = 'december-2026-03';

class TestBundle extends CachingAssetBundle {
  TestBundle([this.payload = acceptedCalendarJson]);
  final String payload;

  @override
  Future<ByteData> load(String key) async =>
      ByteData.sublistView(Uint8List.fromList(utf8.encode(payload)));
}

class MemoryPreferences implements SharedPreferencesAsync {
  final values = <String, String>{};
  final controls = <String, bool>{};
  set failWrites(bool value) => controls['failWrites'] = value;
  @override
  Future<String?> getString(String key) async => values[key];
  @override
  Future<void> setString(String key, String value) async {
    if (controls['failWrites'] == true) throw StateError('test write failed');
    values[key] = value;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class MemoryProgress implements AdventBoolStorage {
  final values = <String, bool>{};
  @override
  Future<bool?> read(String key) async => values[key];
  @override
  Future<void> write(String key, bool value) async => values[key] = value;
}

class MoscowClock implements AdventClock {
  MoscowClock([int day = 3]) : value = DateTime.utc(2026, 12, day, 12);
  DateTime value;

  @override
  DateTime nowUtc() => value;
}

class Scenario {
  Scenario({MemoryPreferences? disk}) : disk = disk ?? MemoryPreferences();
  final MemoryPreferences disk;
  Duration elapsed = Duration.zero;
  int requests = 0;
  final requestHeaders = <Map<String, String>>[];

  AdventContentUpdates configure(FutureOr<http.Response> Function() respond) {
    return AdventContentUpdates(
        endpoint: endpoint,
        preferences: disk,
        elapsed: () => elapsed,
        client: MockClient((request) async {
          expectSync(request.followRedirects, isFalse);
          expectSync(request.url, endpoint);
          requestHeaders.add(request.headers);
          requests++;
          return await respond();
        }));
  }

  void advance() => elapsed += AdventContentUpdates.minimumInterval;
}

Map<String, dynamic> _data(int version) =>
    (jsonDecode(acceptedCalendarJson) as Map<String, dynamic>)
      ..['contentVersion'] = version;

Map<String, dynamic> _day(Map<String, dynamic> data, int day) =>
    (data['days'] as List)[day - 1] as Map<String, dynamic>;

Map<String, dynamic> _event(Map<String, dynamic> data, int day) =>
    _day(data, day)['event'] as Map<String, dynamic>;

Map<String, dynamic> _edited(int version) {
  final data = _data(version);
  _event(data, 1).addAll({
    'place': 'Контрольный адрес',
    'locations': ['Контрольный адрес'],
    'time': '14:45',
    'startTime': '14:45',
  });
  return data;
}

Map<String, dynamic> _moved(int version) {
  final data = _edited(version);
  final old = _day(data, 1), next = _day(data, 3), event = _event(data, 1);
  old.addAll({
    'event': null,
    'kind': 'advice',
    'title': old['advice']['title'],
    'art': 'spark',
    'theme': 'alt',
    'columns': 1
  });
  next.addAll({
    'event': event,
    'kind': 'event',
    'title': event['title'],
    'art': event['art'],
    'theme': event['theme'],
    'columns': 2
  });
  return data;
}

http.Response _reply(Object data, {int status = 200}) => http.Response.bytes(
      utf8.encode(data is String ? data : jsonEncode(data)),
      status,
      headers: {
        'etag': '"test-tag"',
        'last-modified': 'Wed, 02 Dec 2026 12:00:00 GMT'
      },
    );

Future<AdventContent> _open(AdventContentUpdates source) =>
    AdventContent.load(bundle: TestBundle(), updates: source);

void main() {
  setUpAll(zones.initializeTimeZones);

  test('the real generated bundle also passes remote validation', () async {
    final payload = File('assets/advent/calendar_2026.json').readAsStringSync();
    final embedded = AdventContent.decode(payload);
    final bundle = TestBundle(payload);
    final data = jsonDecode(payload) as Map<String, dynamic>;
    data['contentVersion'] = embedded.contentVersion + 1;
    final source = Scenario().configure(() => _reply(data));
    await AdventContent.load(bundle: bundle, updates: source);
    await source.refresh();
    expect(source.snapshots.value!.contentVersion, embedded.contentVersion + 1);
    expect(source.snapshots.value!.calendar.days.map((d) => d.data),
        embedded.calendar.days.map((d) => d.data));
  });

  test(
      'initial open is local, then accepts and restores verified content at restart',
      () async {
    final tester = Scenario(), reply = Completer<http.Response>();
    final source = tester.configure(() => reply.future);
    final bundled = await _open(source);
    expect(bundled.contentVersion, 0);
    expect(tester.requests, 0);
    final inFlight = source.refresh();
    expect(identical(source.refresh(), inFlight), isTrue);
    reply.complete(_reply(_edited(1)));
    await inFlight;
    expect(tester.requests, 1);
    expect(source.snapshots.value!.calendar.days.first.event!['startTime'],
        '14:45');
    expect(bundled.calendar.days.first.event!['startTime'], '18:00');
    expect(source.snapshots.value!.calendar.days.first.event!['place'],
        'Контрольный адрес');

    final offline = Scenario(disk: tester.disk);
    final reader =
        offline.configure(() => throw http.ClientException('offline'));
    expect((await _open(reader)).contentVersion, 1);
    await reader.refresh();
    expect(reader.snapshots.value!.contentVersion, 1);
    expect(offline.requestHeaders.single['if-none-match'], '"test-tag"');
    expect(offline.requestHeaders.single['if-modified-since'], isNotEmpty);

    final firstBoot = Scenario();
    final disconnected =
        firstBoot.configure(() => throw http.ClientException('offline'));
    expect((await _open(disconnected)).contentVersion, 0);
    await disconnected.refresh();
    expect(disconnected.snapshots.value!.calendar.days, hasLength(31));
    expect(firstBoot.disk.values, isEmpty);
  });

  test(
      'conditional requests, deduplication, five-minute interval, stale and rollback',
      () async {
    final tester = Scenario();
    var reply = _reply(_edited(2));
    final source = tester.configure(() => reply);
    await _open(source);
    await source.refresh();
    final updated = source.snapshots.value;
    reply = _reply('', status: 304);
    await source.refresh();
    expect(tester.requests, 1);
    tester.advance();
    await source.refresh();
    expect(tester.requests, 2);
    expect(tester.requestHeaders.last['if-none-match'], '"test-tag"');
    expect(source.snapshots.value, same(updated));
    for (final payload in [_data(1), _data(2)]) {
      tester.advance();
      reply = _reply(payload);
      await source.refresh();
      expect(source.snapshots.value, same(updated));
    }
    tester.advance();
    reply = _reply(_data(3)); // Explicit rollback based on earlier content.
    await source.refresh();
    expect(source.snapshots.value!.contentVersion, 3);
    expect(source.snapshots.value!.calendar.days.first.event!['startTime'],
        '18:00');
  });

  test(
      'invalid responses and failed writes cannot damage the active snapshot or cache',
      () async {
    final tester = Scenario();
    var reply = _reply(_edited(1));
    final source = tester.configure(() => reply);
    await _open(source);
    await source.refresh();
    final saved = Map.of(tester.disk.values);
    final bad = <Object>['{invalid', 'x' * (256 * 1024 + 1)];
    for (final mutate in <void Function(Map<String, dynamic>)>[
      (data) => data['schemaVersion'] = 2,
      (data) => data.remove('contentVersion'),
      (data) => data['campaignId'] = 'december-2027',
      (data) => data['year'] = 2027,
      (data) => data['days'].removeLast(),
      (data) => data['days'][0]['id'] = third,
      (data) => data['assets']['gift'] = '../unknown.webp',
      (data) => _day(data, 1)['art'] = 'unknown-art',
      (data) => _event(data, 1)['mapUrl'] = 'javascript:alert(1)',
      (data) => _event(data, 1)['mapUrl'] = 'https://yandex.com.invalid/maps/',
      (data) => _event(data, 1)['mapUrl'] = 'https://yandex.com:8000/maps/',
      (data) => _event(data, 1)['mapUrl'] = 'https://@yandex.com/maps/',
      (data) => _event(data, 1)['startTime'] = '25:99',
      (data) => _event(data, 1)['duration'] = -1,
      (data) => _event(data, 1).remove('place'),
      (data) => _day(data, 4).remove('revealOnDate'),
    ]) {
      final data = _data(2);
      mutate(data);
      bad.add(data);
    }
    for (final input in bad) {
      tester.advance();
      reply = _reply(input);
      await source.refresh();
      expect(source.snapshots.value!.contentVersion, 1);
      expect(tester.disk.values, saved);
    }
    for (final status in [302, 404, 503]) {
      tester.advance();
      reply = _reply('', status: status);
      await source.refresh();
      expect(tester.disk.values, saved);
    }
    tester.advance();
    reply = _reply(_edited(2));
    tester.disk.failWrites = true;
    await source.refresh();
    expect(source.snapshots.value!.contentVersion, 1);
    expect(tester.disk.values, saved);

    tester.disk.values[saved.keys.single] = '{bad cache';
    final restarted = Scenario(disk: tester.disk);
    expect(
        (await _open(restarted.configure(() => _reply('', status: 503))))
            .contentVersion,
        0);
    tester.disk.failWrites = false;
    tester.advance();
    await source.refresh();
    expect(source.snapshots.value!.contentVersion, 2);
  });

  test(
      'parallel sources sharing one cache cannot persist an older snapshot last',
      () async {
    final tester = Scenario(), oldResponse = Completer<http.Response>();
    final older = tester.configure(() => oldResponse.future);
    final newer = tester.configure(() => _reply(_edited(4)));
    await Future.wait([_open(older), _open(newer)]);
    final waiting = older.refresh();
    await newer.refresh();
    oldResponse.complete(_reply(_edited(3)));
    await waiting;
    expect(older.snapshots.value!.contentVersion, 4);
    expect((await _open(tester.configure(() => _reply('')))).contentVersion, 4);
  });

  testWidgets(
      'five-second timeout aborts a stalled body without preventing opening',
      (t) async {
    final body = StreamController<List<int>>();
    final aborted = Completer<void>();
    final source = AdventContentUpdates(
        endpoint: endpoint,
        preferences: MemoryPreferences(),
        client: MockClient.streaming((request, _) async {
          unawaited((request as http.AbortableRequest)
              .abortTrigger!
              .then((_) => aborted.complete()));
          return http.StreamedResponse(body.stream, 200);
        }));
    final initialized = _open(source);
    await t.pump();
    expect((await initialized).contentVersion, 0);
    final waiting = source.refresh();
    await t.pump(const Duration(seconds: 5));
    await waiting;
    expect(aborted.isCompleted, isTrue);
    expect(source.snapshots.value!.contentVersion, 0);
    await body.close();
  });

  testWidgets(
      'open route defers update until the sheet closes and keeps Moscow state',
      (t) async {
    final tester = Scenario(), pending = Completer<http.Response>();
    var response = pending.future;
    final source = tester.configure(() => response);
    final time = CampaignTime.moscow(clock: MoscowClock()),
        memory = MemoryProgress();
    final load = _open(source);
    await t.pump();
    final old = await load;
    final store = LocalAdventRepository(
        storage: memory, calendar: old.calendar, userId: 'remote-test');
    await store.recordOpened(AdventProgress.campaignId, third);
    await store.setSaved(AdventProgress.campaignId, third, true);
    final progress =
        AdventProgress(calendar: old.calendar, time: time, repository: store);
    await t.pumpWidget(MaterialApp(
      builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context).copyWith(disableAnimations: true),
          child: child!),
      home: AdventCalendarScreen(
          content: old, time: time, progress: progress, savedAdvice: store),
    ));
    await t.pump();
    Future<void> tapDay(int day) async {
      final tile = find.byKey(ValueKey('day-$day'));
      await t.ensureVisible(tile);
      await t.tap(tile);
      await t.pump();
      await t.pump(const Duration(milliseconds: 400));
    }

    await tapDay(1);
    expect(find.byKey(const ValueKey('sheet-chrome')), findsOneWidget);
    expect(find.textContaining('18:00'), findsWidgets);
    pending.complete(_reply(_edited(1)));
    await t.pump();
    expect(source.snapshots.value!.contentVersion, 1);
    expect(find.text('Контрольный адрес'), findsNothing);
    expect(find.textContaining('18:00'), findsWidgets);
    await t.tap(find.byTooltip('Закрыть'));
    await t.pump();
    await tapDay(1);
    expect(find.text('Контрольный адрес'), findsOneWidget);
    expect(find.textContaining('14:45'), findsWidgets);
    await t.tap(find.byTooltip('Закрыть'));
    await t.pump();
    expect(find.text('2 / 31'), findsOneWidget);

    final savedFacts = Map.of(memory.values);
    tester.advance();
    response = Future.value(_reply(_moved(2)));
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await t.pump();
    expect(tester.requests, 2);
    expect(source.snapshots.value!.calendar.days.first.kind, DayKind.advice);
    expect(source.snapshots.value!.calendar.days[2].kind, DayKind.event);
    await tapDay(3);
    expect(find.text('Контрольный адрес'), findsOneWidget);
    expect(find.text('Совет сохранён'), findsNothing);
    await t.tap(find.byTooltip('Закрыть'));
    await t.pump();
    expect(memory.values, savedFacts);

    await tapDay(4);
    expect(find.text('Сюрприз откроется 4 декабря'), findsOneWidget);
    expect(find.byKey(const ValueKey('sheet-chrome')), findsNothing);
    tester.advance();
    response = Future.value(_reply(_data(3)));
    await source.refresh();
    await t.pump();
    await tapDay(3);
    expect(find.text('Совет сохранён'), findsOneWidget);
    expect(memory.values, savedFacts);
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('polls only the foreground calendar and resumes on return',
      (t) async {
    final elapsed = Scenario();
    final updates = elapsed.configure(() => _reply(_data(1)));
    final loading = _open(updates);
    await t.pump();
    final content = await loading;
    final store = LocalAdventRepository(
        storage: MemoryProgress(),
        calendar: content.calendar,
        userId: 'polling-test');
    final time = CampaignTime.moscow(clock: MoscowClock());
    await t.pumpWidget(MaterialApp(
      builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context).copyWith(disableAnimations: true),
          child: child!),
      home: AdventCalendarScreen(
          content: content,
          time: time,
          savedAdvice: store,
          progress: AdventProgress(
              calendar: content.calendar, time: time, repository: store)),
    ));
    await t.pump();
    expect(elapsed.requests, 1);

    const interval = AdventContentUpdates.minimumInterval;
    const second = Duration(seconds: 1);
    await t.pump(interval - second);
    expect(elapsed.requests, 1);
    elapsed.advance();
    await t.pump(second);
    expect(elapsed.requests, 2);
    elapsed.advance();
    await t.pump(interval);
    expect(elapsed.requests, 3);

    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    elapsed.advance();
    await t.pump(interval);
    expect(elapsed.requests, 3);
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await t.pump();
    expect(elapsed.requests, 4);

    final nav = Navigator.of(t.element(find.byType(AdventCalendarScreen)));
    unawaited(nav.push<void>(MaterialPageRoute<void>(
      builder: (_) => const Scaffold(body: Text('Host route')),
    )));
    await t.pumpAndSettle();
    elapsed.advance();
    await t.pump(interval);
    expect(elapsed.requests, 4);
    nav.pop();
    await t.pumpAndSettle();
    expect(elapsed.requests, 5);
    await t.pumpWidget(const SizedBox());
    elapsed.advance();
    await t.pump(interval);
    expect(elapsed.requests, 5);
  });

  testWidgets('Internet QA moves the artwork and wide tile from 14 to 16',
      (t) async {
    String fixture(String stage) {
      final process = Process.runSync(
          'node', ['../tools/remote-content-internet-fixture.cjs', stage],
          stdoutEncoding: utf8, stderrEncoding: utf8);
      expect(process.exitCode, 0, reason: process.stderr as String);
      return process.stdout as String;
    }

    final tester = Scenario(), clock = MoscowClock(14);
    final time = CampaignTime.moscow(clock: clock);
    var body = fixture('baseline');
    final source = tester.configure(() => _reply(body));
    final load = AdventContent.load(
        bundle: TestBundle(fixture('embedded')), updates: source);
    await t.pump();
    final old = await load;
    final memory = MemoryProgress();
    final store = LocalAdventRepository(
        storage: memory, calendar: old.calendar, userId: 'internet-test');
    final priorAdvice = LocalAdventRepository(
        storage: memory,
        calendar: AdventContent.decode(fixture('move')).calendar,
        userId: 'internet-test');
    await store.setSaved(AdventProgress.campaignId, 'december-2026-13', true);
    await store.setSaved(AdventProgress.campaignId, 'december-2026-16', true);
    await priorAdvice.setSaved(
        AdventProgress.campaignId, 'december-2026-14', true);
    await t.pumpWidget(MaterialApp(
      builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context).copyWith(disableAnimations: false),
          child: child!),
      home: AdventCalendarScreen(
          content: old,
          time: time,
          savedAdvice: store,
          progress: AdventProgress(
              calendar: old.calendar, time: time, repository: store)),
    ));
    await t.pump();

    Finder tile(int day) => find.byKey(ValueKey('day-$day'));
    Finder card(int day) =>
        find.byKey(ValueKey('december-2026-${day.toString().padLeft(2, '0')}'));
    final star = find.byKey(const ValueKey('current-day-star'));
    final heart = find.byKey(const ValueKey('advice-saved-indicator'));
    void checkCurrent(int day, {required List<int> hearts}) {
      final marker = find.byKey(const ValueKey('current-day-indicator'));
      expect(marker, findsOneWidget);
      expect(find.descendant(of: tile(day), matching: marker), findsOneWidget);
      if (hearts.contains(day)) {
        expect(star, findsNothing);
      } else {
        expect(star, findsOneWidget);
        expect(find.descendant(of: tile(day), matching: star), findsOneWidget);
      }
      expect(heart, findsNWidgets(hearts.length));
      for (final savedDay in hearts) {
        expect(find.descendant(of: tile(savedDay), matching: heart),
            findsOneWidget);
        expect(
            find.descendant(of: tile(savedDay), matching: star), findsNothing);
      }
      for (var n = 1; n <= 31; n++) {
        expect(card(n), findsOneWidget);
      }
    }

    double width(int day) => t.getSize(tile(day)).width;
    double row(int day) => t.getTopLeft(tile(day)).dy;
    Finder ornament(int day) => find.descendant(
        of: tile(day),
        matching: find.byWidgetPredicate((widget) =>
            widget is Image &&
            widget.image is AssetImage &&
            (widget.image as AssetImage).assetName.endsWith('/orb.webp')));
    Future<void> open(int day) async {
      await t.ensureVisible(tile(day));
      await t.tap(tile(day));
      await t.pump();
      await t.pump(const Duration(milliseconds: 400));
    }

    Future<void> close() async {
      await t.tap(find.byTooltip('Закрыть'));
      await t.pump();
      await t.pump(const Duration(milliseconds: 400));
    }

    Future<void> publish(String stage) async {
      body = fixture(stage);
      tester.advance();
      await source.refresh();
      await t.pump();
    }

    expect(source.snapshots.value!.contentVersion, 2);
    checkCurrent(14, hearts: [13]);
    final originalCard = t.element(card(14));
    expect(width(14), greaterThan(width(16)));
    expect(row(14), row(13));
    expect(row(16), row(15));
    expect(ornament(14), findsOneWidget);
    expect(ornament(16), findsNothing);
    await open(14);
    expect(find.textContaining('18:30'), findsWidgets);
    body = fixture('time');
    tester.advance();
    await t.pump(AdventContentUpdates.minimumInterval);
    await t.pump();
    expect(source.snapshots.value!.contentVersion, 3);
    expect(find.textContaining('18:30'), findsWidgets);
    await close();
    checkCurrent(14, hearts: [13]);
    expect(t.element(card(14)), same(originalCard));
    await open(14);
    expect(find.textContaining('19:00'), findsWidgets);
    await close();
    await publish('move');
    checkCurrent(14, hearts: [13, 14]);
    await t.pump(const Duration(milliseconds: 6600));
    checkCurrent(14, hearts: [13, 14]);
    expect(t.element(card(14)), same(originalCard));
    expect(width(16), greaterThan(width(14)));
    expect(row(14), row(15));
    expect(row(16), row(17));
    expect(ornament(14), findsNothing);
    expect(ornament(16), findsOneWidget);
    await open(14);
    expect(find.text('Тестовый совет №14'), findsWidgets);
    await close();
    await open(16);
    expect(find.textContaining('19:00'), findsWidgets);
    expect(find.text('Тестовая встреча «Снежный шар»'), findsWidgets);
    await close();
    expect(find.text('1 / 31'), findsOneWidget);
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    clock.value = DateTime.utc(2026, 12, 15, 21);
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await t.pump();
    checkCurrent(16, hearts: [13, 14]);
    await t.pumpWidget(const SizedBox());
  });

  test(
      'reject unsafe endpoint URI schemes, credentials, ports and query strings',
      () {
    for (final value in [
      'http://test.invalid/remote',
      'https://user:secret@test.invalid/',
      'https://test.invalid:444/',
      'https://test.invalid/?token=value',
      'https://test.invalid/#a'
    ]) {
      expect(
          () => AdventContentUpdates(
              endpoint: Uri.parse(value), preferences: MemoryPreferences()),
          throwsArgumentError,
          reason: value);
    }
  });
}
