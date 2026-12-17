// Add / edit a direct-HTTP host: reach the Host's `dsh web` over HTTP(S) with
// the official launch token or device-pairing code. No SSH, no relay.
//
// Token mode: paste the launch link, Save exchanges token→cookie and stores it.
// Pairing mode: 申请配对 shows the code; an already-signed-in device approves;
// polling yields the cookie and the host is saved automatically.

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
import '../theme/theme.dart';
import 'host_key_dialog.dart';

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
  _AuthMode _mode = _AuthMode.pairing;
  bool _busy = false;
  String? _error;

  // Pairing flow state.
  PairingClient? _pairClient;
  String _pairId = '';
  String _pairSecret = '';
  String? _pairCode;
  bool _pairWaiting = false;
  bool _pairCancelled = false;

  @override
  void dispose() {
    _url.dispose();
    _token.dispose();
    _pairCancelled = true;
    super.dispose();
  }

  Future<void> _saveWithToken() async {
    final link = _token.text.trim();
    if (link.isEmpty) return;
    setState(() { _busy = true; _error = null; });
    try {
      // The link carries both the origin and the token: https://host/?token=xxx
      final q = link.indexOf('?token=');
      final origin = q >= 0 ? link.substring(0, q) : link;
      final tok = q >= 0 ? link.substring(q + '?token='.length) : link;
      final connection = DshConnection(Uri.parse(origin));
      final cookie = await connection.login(tok);
      _url.text = origin;
      await _persist(cookie.header);
    } catch (e) {
      setState(() => _error = '$e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _startPairing() async {
    final url = _url.text.trim();
    if (url.isEmpty) return;
    setState(() { _busy = true; _error = null; _pairCode = null; _pairWaiting = true; _pairCancelled = false; });
    try {
      final client = PairingClient(url);
      final session = await client.request();
      _pairClient = client;
      _pairId = session.id;
      _pairSecret = session.secret;
      setState(() => _pairCode = session.code);
      unawaited(_pollPairing(client, session.pollInterval));
    } catch (e) {
      setState(() { _error = '$e'; _pairWaiting = false; _busy = false; });
    }
  }

  Future<void> _pollPairing(PairingClient client, Duration interval) async {
    final deadline = DateTime.now().add(const Duration(minutes: 5));
    while (!_pairCancelled && DateTime.now().isBefore(deadline)) {
      await Future<void>.delayed(interval);
      if (_pairCancelled || !mounted) return;
      final result = await client.poll(_pairId, _pairSecret);
      if (_pairCancelled || !mounted) return;
      switch (result.status) {
        case PairingStatus.completed:
          await _persist(result.cookie ?? '');
          return;
        case PairingStatus.denied:
          setState(() { _error = 'denied'; _pairWaiting = false; _busy = false; });
          return;
        case PairingStatus.expired:
          setState(() { _error = 'expired'; _pairWaiting = false; _busy = false; });
          return;
        case PairingStatus.pending:
          continue;
        default:
          setState(() { _error = 'unavailable'; _pairWaiting = false; _busy = false; });
          return;
      }
    }
    if (mounted) setState(() { _error = 'timed out'; _pairWaiting = false; _busy = false; });
  }

  Future<void> _persist(String cookie) async {
    final id = widget.existing?.id ?? '${DateTime.now().microsecondsSinceEpoch}-${Random.secure().nextInt(1 << 32)}';
    final name = widget.existing?.name ?? _url.text.trim();
    final config = DirectHttpHostConfig(id: id, name: name, url: _url.text.trim());
    await ref.read(hostsProvider.notifier).saveHttp(config, cookie: cookie);
    if (!mounted) return;
    // Connect right away so the Host sees this device online: pairing done
    // means use it. Mirrors the relay pairing flow's post-pair activation.
    await activateHost(context, ref, HostRef.http(id));
    if (mounted) Navigator.of(context).pop();
  }

  /// Remove the host and its cookie (退出直连). Mirrors the SSH form's delete.
  Future<void> _remove() async {
    final existing = widget.existing;
    if (existing == null) return;
    final ok = await showDialog<bool>(
      context: context,
      builder: (dialog) => AlertDialog(
        title: Text(dialog.l10n.remoteDeleteHostTitle(existing.name)),
        content: Text(existing.name),
        actions: [
          TextButton(onPressed: () => Navigator.pop(dialog, false), child: Text(dialog.l10n.commonCancel)),
          FilledButton(
            style: FilledButton.styleFrom(
              backgroundColor: DshColors.of(dialog).danger,
              foregroundColor: DshColors.of(dialog).onDanger,
            ),
            onPressed: () => Navigator.pop(dialog, true),
            child: Text(dialog.l10n.commonDelete),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    final removed = await ref.read(hostsProvider.notifier).removeHttp(existing.id);
    if (!mounted) return;
    if (!removed) {
      setState(() => _error = 'delete failed');
      return;
    }
    Navigator.of(context).pop();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return Scaffold(
      appBar: AppBar(title: Text(widget.existing == null ? l10n.remoteAddDirectHttpHost : l10n.remoteDirectHttpHosts)),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          SegmentedButton<_AuthMode>(
            segments: [
              ButtonSegment(value: _AuthMode.token, label: Text('Token')),
              ButtonSegment(value: _AuthMode.pairing, label: Text(l10n.remoteDirectHttpPair)),
            ],
            selected: {_mode},
            onSelectionChanged: (s) => setState(() => _mode = s.first),
          ),
          const SizedBox(height: 16),
          if (_mode == _AuthMode.token) ...[
            // One field: the launch link carries origin + token.
            TextField(
              controller: _token,
              decoration: InputDecoration(labelText: l10n.remoteDirectHttpToken, hintText: 'https://dsh.example.top/?token=xxx'),
              autocorrect: false,
            ),
            const SizedBox(height: 16),
            FilledButton(
              onPressed: _busy ? null : _saveWithToken,
              child: Text(_busy ? '…' : l10n.commonSave),
            ),
          ] else if (!_pairWaiting) ...[
            TextField(
              controller: _url,
              decoration: InputDecoration(labelText: l10n.remoteDirectHttpUrl, hintText: 'https://dsh.example.top'),
              autocorrect: false,
            ),
            const SizedBox(height: 12),
            Text(l10n.remoteDirectHttpPairHint),
            const SizedBox(height: 16),
            FilledButton(
              onPressed: _busy ? null : _startPairing,
              child: Text(l10n.remoteDirectHttpPair),
            ),
          ] else ...[
            Center(
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 24),
                child: Text(_pairCode ?? '', style: Theme.of(context).textTheme.displaySmall?.copyWith(letterSpacing: 4)),
              ),
            ),
            Text(l10n.remoteDirectHttpPairHint),
            const SizedBox(height: 16),
            OutlinedButton(
              onPressed: () {
                _pairCancelled = true;
                unawaited(_pairClient?.cancel(_pairId, _pairSecret));
                setState(() { _pairWaiting = false; _pairCode = null; _busy = false; });
              },
              child: const Text('Cancel'),
            ),
          ],
          if (_error != null)
            Padding(
              padding: const EdgeInsets.only(top: 12),
              child: Text(_error!, style: TextStyle(color: Theme.of(context).colorScheme.error)),
            ),
          if (widget.existing != null) ...[
            const SizedBox(height: 24),
            OutlinedButton(
              onPressed: _busy ? null : _remove,
              style: OutlinedButton.styleFrom(foregroundColor: DshColors.of(context).danger),
              child: Text(l10n.commonDelete),
            ),
          ],
        ],
      ),
    );
  }
}
