// Add / edit a direct-HTTP host: reach the Host's `dsh web` over HTTP(S) with
// the official launch token or device-pairing code. No SSH, no relay.

import 'dart:async';
import 'dart:math';

import 'package:dsh_client/dsh_client.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../l10n/l10n.dart';
import '../../remote/http/direct_http_config.dart';
import '../../remote/http/pairing_client.dart';
import '../../state/hosts_state.dart';
import '../settings/settings_widgets.dart';

enum _AuthMode { token, pairing }

class DirectHttpFormPage extends ConsumerStatefulWidget {
  const DirectHttpFormPage({super.key, this.existing});

  final DirectHttpHostConfig? existing;

  @override
  ConsumerState<DirectHttpFormPage> createState() => _DirectHttpFormState();
}

class _DirectHttpFormState extends ConsumerState<DirectHttpFormPage> {
  late final _url = TextEditingController(text: widget.existing?.url ?? '');
  late final _token = TextEditingController();
  _AuthMode _mode = _AuthMode.token;
  bool _busy = false;
  String? _pairCode;
  String? _error;

  @override
  void dispose() {
    _url.dispose();
    _token.dispose();
    super.dispose();
  }

  Future<void> _saveWithToken() async {
    final url = _url.text.trim();
    final token = _token.text.trim();
    if (url.isEmpty || token.isEmpty) return;
    setState(() { _busy = true; _error = null; });
    try {
      final base = Uri.parse(token.contains('?token=') ? token.substring(0, token.indexOf('?')) : url);
      final connection = DshConnection(base);
      final cookie = await connection.login(token.contains('?token=') ? token.split('?token=').last : token);
      await _persist(cookie.header);
    } catch (e) {
      setState(() => _error = '$e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _saveWithPairing() async {
    final url = _url.text.trim();
    if (url.isEmpty) return;
    setState(() { _busy = true; _error = null; _pairCode = null; });
    try {
      final client = PairingClient(url);
      final session = await client.request();
      setState(() => _pairCode = session.code);
      // Poll until completed / denied / expired.
      final deadline = DateTime.now().add(const Duration(minutes: 5));
      String? cookie;
      while (DateTime.now().isBefore(deadline)) {
        await Future<void>.delayed(session.pollInterval);
        final result = await client.poll(session.id, session.secret);
        if (result.status == PairingStatus.completed) {
          cookie = result.cookie;
          break;
        }
        if (result.status == PairingStatus.denied || result.status == PairingStatus.expired) {
          setState(() => _error = result.status == PairingStatus.denied ? 'denied' : 'expired');
          break;
        }
      }
      if (cookie == null) {
        setState(() => _error ??= 'pairing timed out');
        return;
      }
      await _persist(cookie);
    } catch (e) {
      setState(() => _error = '$e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _persist(String cookie) async {
    final id = widget.existing?.id ?? '${DateTime.now().microsecondsSinceEpoch}-${Random.secure().nextInt(1 << 32)}';
    final name = widget.existing?.name ?? _url.text.trim();
    final config = DirectHttpHostConfig(id: id, name: name, url: _url.text.trim());
    await ref.read(hostsProvider.notifier).saveHttp(config, cookie: cookie);
    if (mounted) Navigator.of(context).pop();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return Scaffold(
      appBar: AppBar(title: Text(widget.existing == null ? l10n.remoteAddDirectHttpHost : l10n.remoteDirectHttpHosts)),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          TextField(
            controller: _url,
            decoration: InputDecoration(labelText: l10n.remoteDirectHttpUrl, hintText: 'https://dsh.example.top'),
            autocorrect: false,
          ),
          const SizedBox(height: 12),
          SegmentedButton<_AuthMode>(
            segments: [
              ButtonSegment(value: _AuthMode.token, label: Text('Token')),
              ButtonSegment(value: _AuthMode.pairing, label: Text(l10n.remoteDirectHttpPair)),
            ],
            selected: {_mode},
            onSelectionChanged: (s) => setState(() => _mode = s.first),
          ),
          const SizedBox(height: 12),
          if (_mode == _AuthMode.token)
            TextField(
              controller: _token,
              decoration: InputDecoration(labelText: l10n.remoteDirectHttpToken, hintText: 'https://…/?token=xxx'),
              autocorrect: false,
            )
          else
            Text(l10n.remoteDirectHttpPairHint),
          if (_pairCode != null)
            Padding(
              padding: const EdgeInsets.only(top: 12),
              child: Text(_pairCode!, style: Theme.of(context).textTheme.headlineMedium),
            ),
          if (_error != null)
            Padding(padding: const EdgeInsets.only(top: 12), child: Text(_error!, style: TextStyle(color: Theme.of(context).colorScheme.error))),
          const SizedBox(height: 16),
          FilledButton(
            onPressed: _busy ? null : (_mode == _AuthMode.token ? _saveWithToken : _saveWithPairing),
            child: Text(_busy ? '…' : l10n.commonSave ?? 'Save'),
          ),
        ],
      ),
    );
  }
}
