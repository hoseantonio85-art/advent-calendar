import 'package:advent_calendar/advent_calendar.dart';
import 'package:flutter/foundation.dart';
// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:timezone/data/latest.dart' as zones;

import 'main.dart' show MyApp;

const _fixtureUrl = String.fromEnvironment('ADVENT_INTERNET_FIXTURE_URL');

/// The Android test APK uses a synthetic embedded fallback and the normal
/// package HTTPS transport. The signed demo keeps its original entrypoint.
void main() {
  if (!kDebugMode ||
      kIsWeb ||
      defaultTargetPlatform != TargetPlatform.android) {
    throw UnsupportedError('Internet QA requires a local Android debug build.');
  }
  if (_fixtureUrl.isEmpty) throw StateError('Set ADVENT_INTERNET_FIXTURE_URL.');
  zones.initializeTimeZones();
  runApp(MyApp(
    clock: _PreviewClock(),
    updates: AdventContentUpdates(endpoint: Uri.parse(_fixtureUrl)),
  ));
}

class _PreviewClock implements AdventClock {
  final _elapsed = Stopwatch()..start();

  @override
  DateTime nowUtc() => DateTime.utc(2026, 12, 14, 12).add(_elapsed.elapsed);
}
