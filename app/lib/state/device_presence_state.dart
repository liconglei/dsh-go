// Device presence keep-alive. The Host marks a device online ONLY while the
// client holds an open `deviceHub/presence` stream (see the engine's
// packages/host/device-hub: row.connected is set when the presence stream
// opens). The direct-HTTP link never opened it, so a paired device stayed
// "waiting for connection" in the Host's device directory even while chat
// worked. Opening the stream is the keep-alive; the presence updates
// themselves are not consumed here.

import 'package:dsh_client/dsh_client.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'connection_state.dart';

/// Holds the `deviceHub/presence` stream open for the active connection so the
/// Host keeps this device listed as online. Rebuilt whenever the active
/// connection changes; a Host without the device hub errors on the stream,
/// which is swallowed so the shell is unaffected.
final devicePresenceKeepAliveProvider = Provider.autoDispose<void>((ref) {
  final connection = ref.watch(activeConnectionProvider).value;
  if (connection == null) return;
  final sub = connection.client.watchDevicePresence().listen(
    (_) {}, // opening the stream is what marks us live; updates are not needed
    onError: (_) {}, // a Host without the device hub just errors; stay quiet
  );
  ref.onDispose(sub.cancel);
});