import 'dart:convert';
import 'dart:math';

import 'package:crypto/crypto.dart';
import 'package:http/http.dart' as http;

class DigestChallenge {
  const DigestChallenge({
    required this.realm,
    required this.nonce,
    this.qop,
    this.opaque,
    this.algorithm = 'MD5',
    this.stale = false,
  });

  final String realm;
  final String nonce;
  final String? qop;
  final String? opaque;
  final String algorithm;
  final bool stale;
}

/// Pure-Dart RFC 2617 / RFC 7616 HTTP Digest client with preemptive nonce caching
/// and Basic authentication fallback, compatible with Hikvision ISAPI endpoints.
class DigestHttpClient {
  DigestHttpClient({
    required this.username,
    required this.password,
    http.Client? innerClient,
  }) : _client = innerClient ?? http.Client();

  final String username;
  final String password;
  final http.Client _client;
  final Random _random = Random.secure();

  DigestChallenge? _cachedChallenge;
  bool _useBasic = false;
  int _nonceCount = 0;

  static final RegExp _paramRegex = RegExp(r'(\w+)\s*=\s*(?:"([^"]*)"|([^,\s]+))');

  Future<http.Response> get(
    Uri uri, {
    Duration timeout = const Duration(milliseconds: 2500),
  }) async {
    final headers = _buildPreemptiveHeaders('GET', uri);
    var response = await _client.get(uri, headers: headers).timeout(timeout);
    if (response.statusCode != 401) {
      return response;
    }
    final retryHeaders = _handleUnauthorized(response.headers, 'GET', uri);
    if (retryHeaders == null) {
      return response;
    }
    response = await _client.get(uri, headers: retryHeaders).timeout(timeout);
    return response;
  }

  Future<http.Response> post(
    Uri uri, {
    required String body,
    String contentType = 'application/xml; charset=utf-8',
    Duration timeout = const Duration(seconds: 15),
  }) async {
    final headers = _buildPreemptiveHeaders('POST', uri)
      ..['Content-Type'] = contentType;
    var response =
        await _client.post(uri, headers: headers, body: body).timeout(timeout);
    if (response.statusCode != 401) {
      return response;
    }
    final retryHeaders = _handleUnauthorized(response.headers, 'POST', uri);
    if (retryHeaders == null) {
      return response;
    }
    retryHeaders['Content-Type'] = contentType;
    response = await _client
        .post(uri, headers: retryHeaders, body: body)
        .timeout(timeout);
    return response;
  }

  Future<http.StreamedResponse> sendStreamingGet(
    Uri uri, {
    Duration timeout = const Duration(seconds: 10),
  }) async {
    final req1 = http.Request('GET', uri)
      ..headers.addAll(_buildPreemptiveHeaders('GET', uri));
    var streamed = await _client.send(req1).timeout(timeout);
    if (streamed.statusCode != 401) {
      return streamed;
    }
    // Drain 401 body so connection can be reused.
    await streamed.stream.drain<void>();
    final retryHeaders = _handleUnauthorized(streamed.headers, 'GET', uri);
    if (retryHeaders == null) {
      return streamed;
    }
    final req2 = http.Request('GET', uri)..headers.addAll(retryHeaders);
    return _client.send(req2).timeout(timeout);
  }

  Map<String, String> _buildPreemptiveHeaders(String method, Uri uri) {
    final headers = <String, String>{'Connection': 'keep-alive'};
    final challenge = _cachedChallenge;
    if (challenge != null) {
      _nonceCount++;
      headers['Authorization'] = buildDigestHeader(
        challenge: challenge,
        username: username,
        password: password,
        method: method,
        uri: _requestUri(uri),
        nc: _nonceCount,
        cnonce: _randomHex(8),
      );
    } else if (_useBasic) {
      headers['Authorization'] = _basicHeader();
    }
    return headers;
  }

  Map<String, String>? _handleUnauthorized(
    Map<String, String> responseHeaders,
    String method,
    Uri uri,
  ) {
    final wwwAuth = responseHeaders.entries
        .where((e) => e.key.toLowerCase() == 'www-authenticate')
        .map((e) => e.value)
        .firstOrNull;
    if (wwwAuth == null) return null;

    if (wwwAuth.toLowerCase().contains('digest ')) {
      final idx = wwwAuth.toLowerCase().indexOf('digest ');
      final challenge = parseDigestChallenge(wwwAuth.substring(idx));
      if (challenge == null) return null;
      _cachedChallenge = challenge;
      _useBasic = false;
      _nonceCount = 1;
      return {
        'Connection': 'keep-alive',
        'Authorization': buildDigestHeader(
          challenge: challenge,
          username: username,
          password: password,
          method: method,
          uri: _requestUri(uri),
          nc: _nonceCount,
          cnonce: _randomHex(8),
        ),
      };
    }

    if (wwwAuth.toLowerCase().startsWith('basic')) {
      _cachedChallenge = null;
      _useBasic = true;
      return {
        'Connection': 'keep-alive',
        'Authorization': _basicHeader(),
      };
    }

    return null;
  }

  String _basicHeader() {
    final token = base64Encode(utf8.encode('$username:$password'));
    return 'Basic $token';
  }

  String _randomHex(int byteCount) {
    final sb = StringBuffer();
    for (var i = 0; i < byteCount; i++) {
      sb.write(_random.nextInt(256).toRadixString(16).padLeft(2, '0'));
    }
    return sb.toString();
  }

  static String _requestUri(Uri uri) {
    final path = uri.path.isEmpty ? '/' : uri.path;
    return uri.hasQuery ? '$path?${uri.query}' : path;
  }

  static DigestChallenge? parseDigestChallenge(String header) {
    final trimmed = header.trimLeft();
    if (!trimmed.toLowerCase().startsWith('digest ')) return null;
    final params = <String, String>{};
    for (final match in _paramRegex.allMatches(trimmed.substring(7))) {
      final key = match.group(1)!.toLowerCase();
      final value = match.group(2) ?? match.group(3) ?? '';
      params[key] = value;
    }
    final realm = params['realm'];
    final nonce = params['nonce'];
    if (realm == null || nonce == null) return null;
    final rawQop = params['qop'];
    String? selectedQop;
    if (rawQop != null) {
      for (final part in rawQop.split(',')) {
        if (part.trim().toLowerCase() == 'auth') {
          selectedQop = 'auth';
          break;
        }
      }
    }
    return DigestChallenge(
      realm: realm,
      nonce: nonce,
      qop: selectedQop,
      opaque: params['opaque'],
      algorithm: params['algorithm'] ?? 'MD5',
      stale: params['stale']?.toLowerCase() == 'true',
    );
  }

  static String buildDigestHeader({
    required DigestChallenge challenge,
    required String username,
    required String password,
    required String method,
    required String uri,
    required int nc,
    required String cnonce,
  }) {
    final algoUpper = challenge.algorithm.toUpperCase();
    final useSha256 = algoUpper.startsWith('SHA-256');
    String hashFn(String input) {
      final bytes = latin1.encode(input);
      return (useSha256 ? sha256.convert(bytes) : md5.convert(bytes)).toString();
    }

    var ha1 = hashFn('$username:${challenge.realm}:$password');
    if (algoUpper.endsWith('-SESS')) {
      ha1 = hashFn('$ha1:${challenge.nonce}:$cnonce');
    }
    final ha2 = hashFn('$method:$uri');
    final ncHex = nc.toRadixString(16).padLeft(8, '0');

    final responseHash = challenge.qop != null
        ? hashFn('$ha1:${challenge.nonce}:$ncHex:$cnonce:${challenge.qop}:$ha2')
        : hashFn('$ha1:${challenge.nonce}:$ha2');

    final parts = <String>[
      'username="$username"',
      'realm="${challenge.realm}"',
      'nonce="${challenge.nonce}"',
      'uri="$uri"',
      'response="$responseHash"',
      'algorithm=${challenge.algorithm}',
    ];
    if (challenge.qop != null) {
      parts.add('qop=${challenge.qop}');
      parts.add('nc=$ncHex');
      parts.add('cnonce="$cnonce"');
    }
    if (challenge.opaque != null && challenge.opaque!.isNotEmpty) {
      parts.add('opaque="${challenge.opaque}"');
    }
    return 'Digest ${parts.join(', ')}';
  }

  void close() {
    _client.close();
  }
}
