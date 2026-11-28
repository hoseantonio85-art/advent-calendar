import 'package:advent_calendar/advent_calendar.dart';
import 'package:flutter/foundation.dart';
// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;
import 'package:timezone/data/latest.dart' as zones;

import 'main.dart' show MyApp;

// Deliberately separate from the normal, signed demo entrypoint.
void main() {
  if (!kDebugMode ||
      kIsWeb ||
      defaultTargetPlatform != TargetPlatform.android) {
    throw UnsupportedError(
        'The remote fixture is for local Android debug builds only.');
  }
  zones.initializeTimeZones();
  runApp(MyApp(
    clock: _DemoClock(),
    updates: AdventContentUpdates(
      endpoint: Uri.https('advent-content-demo.invalid', '/calendar.json'),
      client: _UsbFixtureClient(),
    ),
  ));
}

class _DemoClock implements AdventClock {
  final _elapsed = Stopwatch()..start();
  @override
  DateTime nowUtc() => DateTime.utc(2026, 12, 14, 12).add(_elapsed.elapsed);
}

/// Only the test entrypoint uses adb reverse to reach the loopback fixture.
class _UsbFixtureClient extends http.BaseClient {
  final _inner = http.Client();
  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) {
    final original = request as http.AbortableRequest;
    final local = http.AbortableRequest(
      original.method,
      Uri.http('127.0.0.1:8765', '/calendar.json'),
      abortTrigger: original.abortTrigger,
    )
      ..followRedirects = false
      ..headers.addAll(original.headers);
    return _inner.send(local);
  }

  @override
  void close() => _inner.close();
}
