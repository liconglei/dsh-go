// Device-pairing client for the official DSH pairing-code flow.
//
// Mirrors the server routes in the DSH engine (packages/client/remote-connection
// /src/pairing-routes.ts): the app creates a request, the server returns a
// human-readable code, an already-signed-in device approves it, and polling the
// status yields the session cookie (Set-Cookie header) once approved. No relay
// involved: these are the Host's own anonymous endpoints.

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:dsh_client/dsh_client.dart' show deviceDirectoryHintHeaders;

/// One pairing attempt: the request credential + the server's display code.
class PairingSession {
  PairingSession({required this.id, required this.secret, required this.code, required this.pollInterval});

  final String id;
  final String secret;

  /// The 8-character code shown to the person to compare on the approving device.
  final String code;
  final Duration pollInterval;
}

enum PairingStatus { pending, completed, denied, expired, cancelled, unavailable }

/// Client version reported in the pairing User-Agent so the Host can place the
/// device in its directory instead of labelling it unknown.
const _appVersion = '1.7.0';

/// Platform token in the pairing User-Agent, same convention as the remote
/// account device name; the Host uses it to label the paired device.
String get _platformToken => switch (Platform.operatingSystem) {
  'ohos' => 'HarmonyOS',
  'ios' => 'iOS',
  'windows' => 'Windows',
  _ => 'Android',
};

class PairingClient {
  PairingClient(this.baseUrl);

  final String baseUrl;

  /// Creates a pairing request and returns the session (with display code).
  Future<PairingSession> request() async {
    final cred = _newCredential();
    final body = await _post('request', {'id': cred.id, 'secret': cred.secret});
    final code = body['code'];
    if (code is! String || !RegExp(r'^[23456789ABCDEFGHJKLMNPQRSTUVWXYZ]{8}$').hasMatch(code)) {
      throw StateError('pairing: bad code from server');
    }
    final pollMs = body['pollIntervalMs'];
    return PairingSession(
      id: cred.id,
      secret: cred.secret,
      code: code,
      pollInterval: Duration(milliseconds: pollMs is int ? pollMs : 2000),
    );
  }

  /// Polls the pairing status; returns the session cookie (Set-Cookie) when completed.
  Future<({PairingStatus status, String? cookie})> poll(String id, String secret) async {
    final result = await _postFull('status', {'id': id, 'secret': secret});
    final body = result.body;
    final status = body['status'];
    return switch (status) {
      'completed' => (status: PairingStatus.completed, cookie: result.setCookie),
      'denied' => (status: PairingStatus.denied, cookie: null),
      'expired' => (status: PairingStatus.expired, cookie: null),
      'cancelled' => (status: PairingStatus.cancelled, cookie: null),
      'unavailable' => (status: PairingStatus.unavailable, cookie: null),
      _ => (status: PairingStatus.pending, cookie: null),
    };
  }

  Future<void> cancel(String id, String secret) async {
    try {
      await _post('cancel', {'id': id, 'secret': secret});
    } catch (_) {}
  }

  Future<Map<String, Object?>> _post(String operation, Object cred) async => (await _postFull(operation, cred)).body;

  Future<({Map<String, Object?> body, String? setCookie})> _postFull(String operation, Object cred) async {
    final uri = Uri.parse('$baseUrl/pairing/$operation');
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 10);
    try {
      final req = await client.postUrl(uri);
      req.headers.set(HttpHeaders.contentTypeHeader, 'application/json');
      // The server infers the device directory entry (model/kind) from the
      // request's browser identity; a bare Dart UA leaves it "未知设备".
      req.headers.set(HttpHeaders.userAgentHeader, 'DSH-Go/$_appVersion ($_platformToken)');
      // Client Hints name the device for the Host's device directory so it is
      // not labelled "未知设备"; the Host honours the model when the platform
      // matches the credential.
      deviceDirectoryHintHeaders().forEach(req.headers.set);
      req.write(jsonEncode(cred));
      final resp = await req.close();
      final text = await resp.transform(utf8.decoder).join();
      if (resp.statusCode != 200) throw StateError('pairing $operation: HTTP ${resp.statusCode}');
      final decoded = jsonDecode(text);
      final setCookie = resp.headers.value(HttpHeaders.setCookieHeader);
      return (body: decoded is Map<String, Object?> ? decoded : <String, Object?>{}, setCookie: setCookie);
    } finally {
      client.close(force: true);
    }
  }

  /// Browser-style credential: a UUID id + a random base64url secret.
  ({String id, String secret}) _newCredential() {
    final rnd = Random.secure();
    final bytes = List<int>.generate(16, (_) => rnd.nextInt(256));
    bytes[6] = (bytes[6] & 0x0f) | 0x40;
    bytes[8] = (bytes[8] & 0x3f) | 0x80;
    String hex(int i, int n) => bytes.sublist(i, i + n).map((b) => b.toRadixString(16).padLeft(2, '0')).join();
    final id = '${hex(0, 4)}-${hex(4, 2)}-${hex(6, 2)}-${hex(8, 2)}-${hex(10, 6)}';
    final secret = base64Url.encode(List<int>.generate(32, (_) => rnd.nextInt(256))).replaceAll('=', '');
    return (id: id, secret: secret);
  }
}
