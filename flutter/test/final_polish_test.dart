import 'dart:async';
import 'dart:convert';
import 'dart:io';
// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:advent_calendar/advent_calendar.dart';
import 'package:timezone/data/latest.dart' as zones;
import 'package:url_launcher_platform_interface/url_launcher_platform_interface.dart';
import 'package:url_launcher_platform_interface/link.dart';
import 'visual_test.dart' show TestAssets, VisualClock, VisualStore;
import 'fixtures/accepted_calendar.dart';

class PendingStore extends VisualStore {
  final gate = Completer<void>();
  bool fail = false;
  @override
  Future<void> recordOpened(String campaign, String id) async {
    await gate.future;
    if (fail) throw StateError('storage unavailable');
    return super.recordOpened(campaign, id);
  }
}

class MapLauncher extends UrlLauncherPlatform {
  @override
  LinkDelegate? get linkDelegate => null;
  final urls = <String>[];
  bool available = true, fail = false;
  @override
  Future<bool> launchUrl(String url, LaunchOptions options) async {
    urls.add(url);
    expect(options.mode, PreferredLaunchMode.externalApplication);
    if (fail) throw PlatformException(code: 'no_handler');
    return available;
  }
}

class ReorderedStore extends VisualStore {
  final gates = <String, Completer<void>>{};
  @override
  Future<void> recordOpened(String campaign, String id) async {
    await gates.putIfAbsent(id, () => Completer<void>()).future;
    return super.recordOpened(campaign, id);
  }
}

void main() {
  setUpAll(zones.initializeTimeZones);
  final source = acceptedCalendarJson;
  final content = AdventContent.decode(source);
  const mapUrl = 'https://yandex.com/maps/org/navka_arena/26422616706/';

  Future<VisualStore> mount(WidgetTester t, {VisualStore? store, double width = 390,
    double scale = 1, int day = 14, AdventSystemActions? actions,
    bool animate = false}) async {
    t.view.physicalSize = Size(width, 844); t.view.devicePixelRatio = 1;
    addTearDown(t.view.resetPhysicalSize); addTearDown(t.view.resetDevicePixelRatio);
    final repository = store ?? VisualStore();
    final time = CampaignTime.moscow(clock: VisualClock(DateTime.utc(2026, 12, day, 9)));
    await t.pumpWidget(DefaultAssetBundle(bundle: TestAssets(), child: MaterialApp(
      builder: (context, child) => MediaQuery(data: MediaQuery.of(context).copyWith(
        disableAnimations: !animate, textScaler: TextScaler.linear(scale)), child: child!),
      home: AdventCalendarScreen(content: content, time: time,
        progress: AdventProgress(calendar: content.calendar, time: time, repository: repository),
        savedAdvice: repository, actions: actions))));
    if (animate) {
      await t.pump();
    } else {
      await t.pumpAndSettle();
    }
    return repository;
  }
  Future<void> open(WidgetTester t, int day) async {
    final tile = find.byKey(ValueKey('day-$day'));
    await t.ensureVisible(tile); await t.pumpAndSettle();
    await t.tap(tile); await t.pumpAndSettle();
  }
  Future<void> close(WidgetTester t) async {
    await t.tap(find.byTooltip('Закрыть')); await t.pumpAndSettle();
  }

  test('mapUrl remains optional and rejects malformed or non-HTTPS runtime URLs', () {
    expect(content.calendar.days[13].event!['mapUrl'], mapUrl);
    expect(content.calendar.days[13].event!['locations'],
      ['Москва, ул. Нижние Мнёвники, 10А']);
    for (final value in [null, 42, '', 'javascript:alert(1)', 'http://example.com',
      'https:example.com', 'https://', 'https://u:p@example.com/',
      'https://example.com/a b', r'https://example.com/\bad', 'https://example.com/%zz',
      'https://example.com:99999/']) {
      final json = jsonDecode(source) as Map<String, dynamic>;
      json['days'][13]['event']['mapUrl'] = value;
      expect(() => AdventContent.decode(jsonEncode(json)), throwsFormatException, reason: '$value');
    }
    final json = jsonDecode(source) as Map<String, dynamic>;
    json['days'][13]['event'].remove('mapUrl');
    expect(AdventContent.decode(jsonEncode(json)).calendar.days[13].event!.containsKey('mapUrl'), isFalse);
  });

  testWidgets('sheet begins on tap before slow storage, and still records once', (t) async {
    final store = PendingStore(); await mount(t, store: store);
    await t.tap(find.byKey(const ValueKey('day-1')));
    await t.pump(const Duration(milliseconds: 16));
    expect(find.byKey(const ValueKey('sheet-chrome')), findsOneWidget);
    expect(store.ids, isEmpty, reason: 'route never waits for the pending write');
    store.gate.complete(); await t.pumpAndSettle();
    expect(store.ids, {content.calendar.days.first.id});
    await close(t); expect(find.text('1 / 31'), findsOneWidget);
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('storage failure preserves usable sheet without fabricated progress', (t) async {
    final store = PendingStore()..fail = true; await mount(t, store: store);
    await open(t, 1); expect(find.byTooltip('Закрыть'), findsOneWidget);
    store.gate.complete(); await t.pumpAndSettle();
    expect(store.ids, isEmpty); await close(t);
    expect(find.text('0 / 31'), findsOneWidget);
    expect(find.text('Не удалось открыть день. Попробуйте ещё раз.'), findsOneWidget);
    expect(t.takeException(), isNull); await t.pumpWidget(const SizedBox());
  });

  testWidgets('quick close/reopen and reversed storage completion credit both unique days', (t) async {
    final store = ReorderedStore(); await mount(t, store: store);
    final one = content.calendar.days[0].id, two = content.calendar.days[1].id;
    await open(t, 1); await close(t);
    await open(t, 2); store.gates[two]!.complete(); await t.pumpAndSettle(); await close(t);
    expect(find.text('1 / 31'), findsOneWidget);
    store.gates[one]!.complete(); await t.pumpAndSettle();
    expect(store.ids, {one, two}); expect(find.text('2 / 31'), findsOneWidget);
    expect(t.takeException(), isNull); await t.pumpWidget(const SizedBox());
  });

  testWidgets('past advice gains and loses only its heart through save/remove', (t) async {
    final store = await mount(t, day: 11);
    final tile = find.byKey(const ValueKey('day-10'));
    await t.ensureVisible(tile); await t.pumpAndSettle();
    final star = find.descendant(of: tile, matching: find.byKey(const ValueKey('current-day-star')));
    final heart = find.descendant(of: tile, matching: find.byKey(const ValueKey('advice-saved-indicator')));
    expect(star, findsNothing); expect(heart, findsNothing);
    await open(t, 10);
    await t.ensureVisible(find.text('Сохранить совет')); await t.tap(find.text('Сохранить совет')); await t.pumpAndSettle();
    await close(t);
    expect(star, findsNothing); expect(heart, findsOneWidget);
    expect(store.saved, {content.calendar.days[9].id});
    await open(t, 10); await t.ensureVisible(find.text('Совет сохранён'));
    await t.tap(find.text('Совет сохранён')); await t.pumpAndSettle(); await close(t);
    expect(star, findsNothing); expect(heart, findsNothing); expect(store.saved, isEmpty);
    expect(t.takeException(), isNull); await t.pumpWidget(const SizedBox());
  });

  testWidgets('current advice swaps star and heart in the same gold-framed slot', (t) async {
    await mount(t, day: 10);
    final tile = find.byKey(const ValueKey('day-10'));
    await t.ensureVisible(tile);
    await t.pumpAndSettle();
    final current = find.byKey(const ValueKey('current-day-indicator'));
    final heart = find.descendant(of: tile, matching: find.byKey(const ValueKey('advice-saved-indicator')));
    final star = find.byKey(const ValueKey('current-day-star'));
    expect(current, findsOneWidget);
    expect(find.descendant(of: tile, matching: current), findsOneWidget);
    expect(current, paints..rrect(style: PaintingStyle.stroke));
    expect(find.descendant(of: tile, matching: star), findsOneWidget);
    expect(star, paints..path(style: PaintingStyle.fill));
    final slot = t.getRect(star);
    await open(t, 10);
    await t.ensureVisible(find.text('Сохранить совет'));
    await t.tap(find.text('Сохранить совет'));
    await t.pumpAndSettle();
    await close(t);
    expect(star, findsNothing);
    expect(t.getRect(heart), slot);
    expect(find.descendant(of: tile, matching: current), findsOneWidget);
    await open(t, 10);
    await t.ensureVisible(find.text('Совет сохранён'));
    await t.tap(find.text('Совет сохранён'));
    await t.pumpAndSettle();
    await close(t);
    expect(heart, findsNothing);
    expect(t.getRect(star), slot);
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('animated grid has only one indicator per date through the heart shimmer', (t) async {
    // Include a saved future advice and a stale saved fact under an event.
    final store = VisualStore()
      ..saved.addAll([2, 3, 6, 10, 12].map((day) => content.calendar.days[day - 1].id));
    final star = find.byKey(const ValueKey('current-day-star'));
    final heart = find.byKey(const ValueKey('advice-saved-indicator'));
    final frame = find.byKey(const ValueKey('current-day-indicator'));
    Finder tile(int day) => find.byKey(ValueKey('day-$day'));
    Finder inside(int day, Finder marker) => find.descendant(of: tile(day), matching: marker);
    void check(int today, {required int? starDay, required List<int> hearts}) {
      expect(frame, today == 0 || today == 32 ? findsNothing : findsOneWidget);
      if (today != 0 && today != 32) expect(inside(today, frame), findsOneWidget);
      expect(star, starDay == null ? findsNothing : findsOneWidget);
      if (starDay != null) expect(inside(starDay, star), findsOneWidget);
      expect(heart, findsNWidgets(hearts.length));
      for (final day in hearts) {
        expect(inside(day, heart), findsOneWidget);
        expect(inside(day, star), findsNothing);
      }
    }
    for (final (today, starDay, hearts) in <(int, int?, List<int>)>[
      (0, null, []), (3, null, [3]), (4, 4, [3]), (5, 5, [3]),
      (8, 8, [3, 6]), (10, null, [3, 6, 10]), (15, 15, [3, 6, 10, 12]),
      (32, null, [3, 6, 10, 12]),
    ]) {
      await mount(t, day: today, store: store, animate: true);
      check(today, starDay: starDay, hearts: hearts);
      await t.pump(const Duration(milliseconds: 6600));
      check(today, starDay: starDay, hearts: hearts);
      if (hearts.isNotEmpty) {
        final paint = find.descendant(of: inside(hearts.first, heart), matching: find.byType(CustomPaint));
        expect(paint, paints..path(color: const Color(0xffe04460))..clipPath()..rect());
      }
      await t.pump(const Duration(milliseconds: 1800));
      check(today, starDay: starDay, hearts: hearts);
      await t.pumpWidget(const SizedBox());
    }
  });

  testWidgets('14/17/18 places, external URL, unavailable/error and retry; old host actions stay compatible', (t) async {
    final original = UrlLauncherPlatform.instance, launcher = MapLauncher();
    UrlLauncherPlatform.instance = launcher; addTearDown(() => UrlLauncherPlatform.instance = original);
    final semantics = t.ensureSemantics();
    try {
    await mount(t);
    for (final entry in {14:'Москва, ул. Нижние Мнёвники, 10А',
      17:'БКЗ, корпус Г', 18:'Елка возле переговорной Б.39.04'}.entries) {
      await open(t, entry.key); expect(find.text(entry.value), findsOneWidget);
      final link = find.byKey(const ValueKey('event-map-link'));
      if (entry.key == 14) {
        await t.ensureVisible(link); await t.pumpAndSettle();
        expect(t.getSemantics(link).getSemanticsData().flagsCollection.isLink, isTrue);
        for (var scenario = 0; scenario < 3; scenario++) {
          launcher.available = scenario != 0; launcher.fail = scenario == 1;
          await t.tap(link); await t.pumpAndSettle();
          expect(launcher.urls.last, mapUrl);
          if (scenario == 0) expect(find.text('Действие недоступно на этом устройстве'), findsOneWidget);
          if (scenario == 1) expect(find.text('Не удалось выполнить действие. Попробуйте ещё раз.'), findsOneWidget);
          await t.pump(const Duration(seconds: 5)); await t.pumpAndSettle();
        }
      } else { expect(link, findsNothing); }
      await close(t);
    }
    expect(launcher.urls, [mapUrl, mapUrl, mapUrl]);
    expect(t.takeException(), isNull); await t.pumpWidget(const SizedBox());
    } finally { semantics.dispose(); }
  });

  for (final width in [320.0, 360.0, 390.0, 430.0]) {
    testWidgets('advice Share bottom edge is visible and tappable at $width, including large text', (t) async {
      var shares = 0;
      final actions = NativeAdventActions(confirmCalendar: (_) async => null,
        shareOrigin: () => const Rect.fromLTWH(0, 0, 10, 10),
        share: (_, __, ___) async { shares++; return SystemActionResult.cancelled; });
      for (final scale in [1.0, 2.0]) {
        await mount(t, width: width, scale: scale, actions: actions);
        await open(t, 3);
        final button = find.byKey(const ValueKey('advice-share'));
        await t.ensureVisible(button); await t.pumpAndSettle();
        final rect = t.getRect(button);
        expect(rect.height, greaterThanOrEqualTo(48)); expect(rect.bottom, lessThanOrEqualTo(844));
        final text = t.getRect(find.text('Поделиться советом'));
        expect(rect.contains(text.topLeft), isTrue); expect(rect.contains(text.bottomRight), isTrue);
        final touch = await t.startGesture(Offset(rect.center.dx, rect.bottom - 2));
        await t.pump(const Duration(milliseconds: 150));
        expect(t.takeException(), isNull);
        await touch.up(); await t.pumpAndSettle();
        await t.pumpWidget(const SizedBox());
      }
      expect(shares, 2, reason: 'both bottom-edge taps reach the real Share callback');
    });
  }
  for (final width in [320.0, 360.0, 390.0, 430.0]) {
    testWidgets('14 December: address stays one line and venue is bold in description at $width', (t) async {
      await t.runAsync(() async {
        await (FontLoader('packages/advent_calendar/Roboto')..addFont(Future.value(
          ByteData.sublistView(File('assets/fonts/Roboto-Variable.ttf').readAsBytesSync())))).load();
      });
      await mount(t, width: width); await open(t, 14);
      const address = 'Москва, ул. Нижние Мнёвники, 10А';
      final place = find.text(address);
      await t.ensureVisible(place); await t.pumpAndSettle();
      final paragraph = t.renderObject<RenderParagraph>(place);
      expect(paragraph.getBoxesForSelection(TextSelection(baseOffset: 0, extentOffset: address.length)),
        hasLength(1), reason: 'full address fits one line with the real Roboto font');
      final description = t.widget<Text>(find.byWidgetPredicate((widget) => widget is Text &&
        widget.textSpan?.toPlainText().contains('пройдёт на площадке «Навка Арена»') == true));
      final spans = (description.textSpan! as TextSpan).children!.whereType<TextSpan>();
      expect(spans.any((span) => span.text == '«Навка Арена»' && span.style?.fontWeight == FontWeight.w800), isTrue);
      expect(t.takeException(), isNull); await t.pumpWidget(const SizedBox());
    });
  }
}
