// A direct-HTTP host link: connects straight to the Host's `dsh web` with the
// official session cookie (launch-token login or device pairing). No SSH
// tunnel, no relay. Reconnects with backoff when the connection drops; the
// cookie is re-read each attempt so a renewed cookie is picked up.

import 'dart:async';

import 'package:dsh_client/dsh_client.dart';

import '../link_status.dart';
import 'direct_http_config.dart';

class DirectHttpLink implements HostLink {
  DirectHttpLink({
    required this.config,
    required this.loadCookie,
    Stream<void>? kicks,
    Backoff? backoff,
  }) : _backoff = backoff ?? Backoff() {
    _kickSub = kicks?.listen((_) => kick());
  }

  final DirectHttpHostConfig config;
  final Future<String?> Function() loadCookie;
  final Backoff _backoff;

  final _statuses = StreamController<HostLinkStatus>.broadcast(sync: true);
  final _clients = StreamController<DshClient>.broadcast();
  final _delay = InterruptibleDelay();
  StreamSubscription<void>? _kickSub;
  StreamSubscription<DshConnectionState>? _muxSub;
  HostLinkStatus _status = HostLinkStatus.idle;
  DshClient? _client;
  bool _closed = false;
  bool _connecting = false;

  @override
  HostLinkStatus get status => _status;

  @override
  DshClient? get currentClient => _status.isConnected ? _client : null;

  @override
  Stream<HostLinkStatus> get statuses => _statuses.stream;

  @override
  Stream<DshClient> get clients => _clients.stream;

  void _emit(HostLinkStatus s) {
    _status = s;
    _statuses.add(s);
  }

  @override
  Future<DshClient> open() async {
    _connecting = true;
    _emit(const HostLinkStatus(HostLinkPhase.connecting, step: HostLinkStep.connect));
    try {
      final cookie = await loadCookie();
      final client = await _connect(cookie);
      _client = client;
      _watchMux(client);
      _connecting = false;
      _emit(const HostLinkStatus(HostLinkPhase.connected));
      _clients.add(client);
      return client;
    } catch (e) {
      _connecting = false;
      _emit(HostLinkStatus(HostLinkPhase.failed, error: HostLinkError(HostLinkErrorKind.unreachable, '$e', retryable: true)));
      rethrow;
    }
  }

  Future<DshClient> _connect(String? cookie) async {
    final uri = Uri.parse(config.url);
    DshCookie? dshCookie;
    if (cookie != null && cookie.isNotEmpty) {
      // A Set-Cookie value carries attributes (`; Max-Age=…`); keep name=value only.
      final pair = cookie.split(';').first.trim();
      final eq = pair.indexOf('=');
      if (eq > 0) {
        dshCookie = DshCookie(name: pair.substring(0, eq), value: pair.substring(eq + 1), authority: uri.authority);
      }
    }
    return DshClient.connect(baseUri: uri, cookie: dshCookie);
  }

  void _watchMux(DshClient client) {
    unawaited(_muxSub?.cancel());
    _muxSub = client.mux.states.listen((state) {
      if (_closed) return;
      if (state == DshConnectionState.closed && !_connecting) _scheduleReconnect();
    });
  }

  void _scheduleReconnect() {
    if (_closed || _connecting) return;
    _connecting = true;
    final attempt = _backoff.attempt + 1;
    _emit(HostLinkStatus(HostLinkPhase.reconnecting, attempt: attempt, step: HostLinkStep.connect));
    unawaited(() async {
      while (!_closed && !_backoff.exhausted) {
        final delay = _backoff.next();
        await _delay.wait(delay);
        if (_closed) return;
        try {
          final cookie = await loadCookie();
          final client = await _connect(cookie);
          _client = client;
          _watchMux(client);
          _connecting = false;
          _backoff.reset();
          _emit(const HostLinkStatus(HostLinkPhase.connected));
          _clients.add(client);
          return;
        } catch (_) {
          // keep backing off
        }
      }
      _connecting = false;
      _emit(HostLinkStatus(HostLinkPhase.failed, error: const HostLinkError(HostLinkErrorKind.unreachable, 'reconnect exhausted', retryable: true)));
    }());
  }

  @override
  void kick() {
    if (_closed || _connecting) return;
    _backoff.reset();
    _scheduleReconnect();
  }

  @override
  void retry() {
    if (_closed) return;
    _backoff.reset();
    _connecting = false;
    _scheduleReconnect();
  }

  @override
  Future<void> close() async {
    _closed = true;
    await _muxSub?.cancel();
    await _kickSub?.cancel();
    await _client?.close();
    _client = null;
    await _statuses.close();
    await _clients.close();
    _emit(const HostLinkStatus(HostLinkPhase.idle));
  }
}
