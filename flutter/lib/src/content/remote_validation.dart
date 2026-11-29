part of 'content.dart';

const _maxContentVersion = 2147483647;
const _eventThemes = {
  'ruby',
  'green',
  'moss',
  'purple',
  'sand',
  'ice',
  'night'
};
const _surpriseDates = {4, 9, 11, 15};
const _mapHosts = {
  'yandex.com',
  'yandex.ru',
  'maps.google.com',
  'maps.apple.com'
};
final _clockTime = RegExp(r'^([01][0-9]|2[0-3]):[0-5][0-9]$');
final _numericTime = RegExp(r'^[0-9]+:[0-9]+$');
final _unsafeUrl = RegExp(r'[\s\\\x00-\x1f\x7f]|%(?![\da-fA-F]{2})');
final _urlCredentials = RegExp(r'^https://[^/?#]*@');

bool _usesHttps(Uri uri) =>
    uri.scheme == 'https' &&
    uri.host.isNotEmpty &&
    !uri.authority.contains('@') &&
    uri.port == 443;

bool _approvedMap(String value) {
  final uri = Uri.tryParse(value);
  return value.startsWith('https://') &&
      !_unsafeUrl.hasMatch(value) &&
      !_urlCredentials.hasMatch(value) &&
      uri != null &&
      _usesHttps(uri) &&
      _mapHosts.contains(uri.host) &&
      (!uri.host.startsWith('yandex.') ||
          uri.path == '/maps' ||
          uri.path.startsWith('/maps/'));
}

bool _nonEmptyText(Object? value) => value is String && value.trim().isNotEmpty;

// Apply stricter checks only to untrusted data. The accepted local-load API
// still supports previously bundled schema 1 assets and custom test bundles.
AdventContent _decodeRemote(String body, AdventContent embedded) {
  final json = jsonDecode(body);
  if (json is! Map<String, dynamic> ||
      json['year'] != 2026 ||
      json['month'] != 12 ||
      json['contentVersion'] is! int ||
      json['contentVersion'] <= 0) {
    throw const FormatException('Invalid remote content metadata');
  }
  final content = AdventContent.decode(body);
  if (!mapEquals(content.assets, embedded.assets)) {
    throw const FormatException(
        'Remote artwork must use exactly the bundled catalogue');
  }
  for (final day in content.calendar.days) {
    final event = day.event;
    if (!_nonEmptyText(day.title) ||
        (day.data.containsKey('revealOnDate') &&
            day.data['revealOnDate'] is! bool) ||
        day.revealOnDate !=
            (event != null && _surpriseDates.contains(day.date.day)) ||
        day.title != (event ?? day.advice)['title'] ||
        (event == null && !{'', 'alt'}.contains(day.theme))) {
      throw const FormatException('Invalid remote day');
    }
    if (event != null) _validateRemoteEvent(day, event);
  }
  return content;
}

void _validateRemoteEvent(AdventDay day, Map<String, dynamic> event) {
  if (['title', 'shortTitle', 'time', 'place', 'desc', 'verification']
          .any((key) => !_nonEmptyText(event[key])) ||
      !_eventThemes.contains(day.theme) ||
      day.theme != event['theme'] ||
      day.art != event['art']) {
    throw const FormatException('Invalid remote event fields');
  }
  final time = event['time'] as String;
  final timed = _clockTime.hasMatch(time);
  final duration = event['duration'];
  final place = event['place'] as String;
  final locations = event['locations'];
  final cardLines = event['cardLines'];
  if ((!timed && _numericTime.hasMatch(time.trim())) ||
      !event.containsKey('startTime') ||
      event['startTime'] != (timed ? time : null) ||
      !event.containsKey('duration') ||
      (duration != null &&
          (duration is! int || duration <= 0 || duration > 31 * 24 * 60)) ||
      locations is! List ||
      !listEquals(locations, place.split('; ').map((s) => s.trim()).toList()) ||
      (event.containsKey('mapUrl') &&
          !_approvedMap(event['mapUrl'] as String)) ||
      (event.containsKey('cta') && !_nonEmptyText(event['cta'])) ||
      (event.containsKey('sourceCopy') && event['sourceCopy'] is! bool) ||
      (event.containsKey('cardLines') &&
          (cardLines is! List ||
              cardLines.isEmpty ||
              !cardLines.every(_nonEmptyText)))) {
    throw const FormatException(
        'Invalid remote event schedule, location or optional fields');
  }
}
