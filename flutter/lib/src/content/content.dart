import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';
import '../domain/calendar.dart';

part 'content_updates.dart';
part 'remote_validation.dart';

class AdventContent {
  AdventContent._(this.calendar, this.assets, this.contentVersion,
      [this.updates]);
  final AdventCalendar calendar;
  final Map<String, String> assets;
  final int contentVersion;
  final AdventContentUpdates? updates;

  factory AdventContent.decode(String source) {
    final json = jsonDecode(source) as Map<String, dynamic>;
    if (json['schemaVersion'] != 1 || json['campaignId'] != 'december-2026') {
      throw FormatException('Unsupported campaign');
    }
    final calendar = AdventCalendar((json['days'] as List)
        .map((d) => AdventDay(d as Map<String, dynamic>)));
    final assets = Map<String, String>.unmodifiable(
        (json['assets'] as Map).cast<String, String>());
    for (final day in calendar.days) {
      if (!assets.containsKey(day.art))
        throw FormatException('Missing art: ${day.art}');
    }
    final version =
        json.containsKey('contentVersion') ? json['contentVersion'] : 0;
    if (version is! int || version < 0 || version > _maxContentVersion) {
      throw const FormatException('Invalid content version');
    }
    return AdventContent._(calendar, assets, version);
  }

  /// Returns an embedded or cached snapshot. Network refresh starts separately.
  static Future<AdventContent> load(
      {AssetBundle? bundle, AdventContentUpdates? updates}) async {
    final embedded = AdventContent.decode(await (bundle ?? rootBundle)
        .loadString(
            'packages/advent_calendar/assets/advent/calendar_2026.json'));
    return updates == null ? embedded : updates._initialize(embedded);
  }
}
