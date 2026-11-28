part of 'content.dart';

/// Optional, campaign-scoped source. Reuse one instance across calendar routes.
/// Constructing it or loading local content does not make a network request.
class AdventContentUpdates {
  AdventContentUpdates(
      {required this.endpoint,
      http.Client? client,
      SharedPreferencesAsync? preferences,
      Duration Function()? elapsed})
      : _client = client,
        _preferences = preferences ?? SharedPreferencesAsync(),
        _elapsed = elapsed ?? _startClock() {
    if (!_usesHttps(endpoint) || endpoint.hasFragment || endpoint.hasQuery) {
      throw ArgumentError(
          'Expected a stable HTTPS content endpoint on port 443');
    }
  }

  /// GitHub Pages endpoint for demos and tests. Production hosts supply their own URL.
  static const pagesEndpoint =
      'https://hoseantonio85-art.github.io/advent-calendar/flutter/assets/advent/calendar_2026.json';
  static const minimumInterval = Duration(minutes: 5);
  static const _networkTimeout = Duration(seconds: 5);
  static const _maxBytes = 256 * 1024;
  static final _cacheWrites = <String, Future<void>>{};

  final Uri endpoint;
  final http.Client? _client;
  final SharedPreferencesAsync _preferences;
  final Duration Function() _elapsed;
  late final _key =
      'advent.content.v1.${base64Url.encode(utf8.encode(endpoint.toString()))}';
  final _latest = ValueNotifier<AdventContent?>(null);

  /// The latest verified snapshot. Consumers own their listener registration.
  ValueListenable<AdventContent?> get snapshots => _latest;

  late AdventContent _embedded;
  Future<AdventContent>? _initializing;
  Future<void>? _inFlight;
  Duration? _lastAttempt;
  _CachedContent? _cached;

  static Duration Function() _startClock() {
    final stopwatch = Stopwatch()..start();
    return () => stopwatch.elapsed;
  }

  Future<AdventContent> _initialize(AdventContent embedded) =>
      _initializing ??= _loadLocal(embedded);

  Future<AdventContent> _loadLocal(AdventContent embedded) async {
    _embedded = embedded;
    _CachedContent? cached;
    try {
      cached = await _readCache();
    } catch (_) {
      debugPrint('Advent Calendar: local content cache could not be read.');
    }
    if (cached != null &&
        cached.content.contentVersion > embedded.contentVersion) {
      _use(cached);
    } else {
      _latest.value = _attach(embedded);
    }
    return _latest.value!;
  }

  AdventContent _attach(AdventContent content) => AdventContent._(
      content.calendar, content.assets, content.contentVersion, this);

  void _use(_CachedContent cached) {
    _cached = cached;
    _latest.value = _attach(cached.content);
  }

  Future<_CachedContent?> _readCache() async {
    final raw =
        await _preferences.getString(_key).timeout(const Duration(seconds: 1));
    if (raw == null) return null;
    try {
      if (raw.length > _maxBytes * 2 + 2048) throw const FormatException();
      final record = jsonDecode(raw) as Map<String, dynamic>;
      final body = record['body'] as String;
      if (utf8.encode(body).length > _maxBytes) throw const FormatException();
      return _CachedContent(
          _decodeRemote(body, _embedded),
          body,
          _safeValidator(record['etag']),
          _safeValidator(record['lastModified']));
    } catch (_) {
      debugPrint('Advent Calendar: local content cache failed validation.');
      return null;
    }
  }

  /// Starts or joins one refresh. Failures leave the active snapshot alone.
  Future<void> refresh() {
    if (_inFlight case final task?) return task;
    final now = _elapsed();
    final last = _lastAttempt;
    if (_latest.value == null ||
        (last != null && now - last < minimumInterval)) {
      return Future<void>.value();
    }
    _lastAttempt = now;
    return _inFlight = _refresh().whenComplete(() => _inFlight = null);
  }

  Future<void> _refresh() async {
    try {
      final candidate = await _fetch();
      if (candidate == null ||
          candidate.content.contentVersion <= _latest.value!.contentVersion)
        return;
      await _save(candidate);
    } on TimeoutException {
      debugPrint('Advent Calendar: content update timed out.');
    } on FormatException {
      debugPrint(
          'Advent Calendar: rejected invalid or incompatible remote content.');
    } catch (error) {
      debugPrint(
          'Advent Calendar: content update unavailable (${error.runtimeType}).');
    }
  }

  Future<_CachedContent?> _fetch() async {
    final client = _client ?? http.Client();
    final abort = Completer<void>();
    final request =
        http.AbortableRequest('GET', endpoint, abortTrigger: abort.future)
          ..followRedirects = false
          ..headers['accept'] = 'application/json';
    // Browsers manage their own HTTP cache; explicit validators can require a
    // CORS preflight that a static file host does not offer.
    final cached = _cached;
    if (!kIsWeb && cached != null) {
      if (cached.etag case final etag?) request.headers['if-none-match'] = etag;
      if (cached.lastModified case final time?)
        request.headers['if-modified-since'] = time;
    }
    try {
      return await _readResponse(client, request).timeout(_networkTimeout);
    } finally {
      abort.complete();
      if (_client == null) client.close();
    }
  }

  Future<_CachedContent?> _readResponse(
      http.Client client, http.BaseRequest request) async {
    final response = await client.send(request);
    if (response.statusCode == 304) return null;
    if (response.statusCode != 200)
      throw StateError('Content endpoint returned a non-success status');
    if ((response.contentLength ?? 0) > _maxBytes)
      throw const FormatException('Content too large');
    final bytes = BytesBuilder(copy: false);
    await for (final chunk in response.stream) {
      if (chunk.length > _maxBytes - bytes.length)
        throw const FormatException('Content too large');
      bytes.add(chunk);
    }
    final body = utf8.decode(bytes.takeBytes());
    return _CachedContent(
        _decodeRemote(body, _embedded),
        body,
        _safeValidator(response.headers['etag']),
        _safeValidator(response.headers['last-modified']));
  }

  Future<void> _save(_CachedContent candidate) async {
    // Serialise commits across sources for the same URL in this isolate. Keep
    // payload and HTTP validators in one preference value (one DataStore write
    // on Android), separate from all user progress. Only publish after commit.
    final previous = _cacheWrites[_key] ?? Future<void>.value();
    final task = previous.then((_) async {
      try {
        final persisted = await _readCache();
        if (persisted != null &&
            persisted.content.contentVersion >=
                candidate.content.contentVersion) {
          if (persisted.content.contentVersion > _latest.value!.contentVersion)
            _use(persisted);
          return;
        }
        await _preferences.setString(
            _key,
            jsonEncode({
              'body': candidate.body,
              'etag': candidate.etag,
              'lastModified': candidate.lastModified,
            }));
      } catch (_) {
        debugPrint('Advent Calendar: content update could not be saved.');
        return;
      }
      _use(candidate);
    });
    _cacheWrites[_key] = task;
    try {
      await task;
    } finally {
      if (identical(_cacheWrites[_key], task)) _cacheWrites.remove(_key);
    }
  }
}

String? _safeValidator(Object? value) => value is String &&
        value.isNotEmpty &&
        value.length <= 512 &&
        !RegExp(r'[\x00-\x1f\x7f]').hasMatch(value)
    ? value
    : null;

class _CachedContent {
  _CachedContent(this.content, this.body, this.etag, this.lastModified);

  final AdventContent content;
  final String body;
  final String? etag;
  final String? lastModified;
}
