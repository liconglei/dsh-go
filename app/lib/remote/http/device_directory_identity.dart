import 'dart:io';

import 'package:dsh_client/dsh_client.dart' show setDeviceDirectoryModel;

import '../../diagnostics/diagnostics_channel.dart';

/// Resolves this device's display name and caches it for the device-directory
/// Client-Hint headers. Mobile reads the phone model from the platform;
/// Windows keeps its computer-name default inside dsh_client, so only mobile
/// needs this. The result is read on every pairing/connection request, so it
/// must be resolved before the first remote exchange.
Future<void> resolveDeviceDirectoryModel() async {
  switch (Platform.operatingSystem) {
    case 'android':
    case 'ios':
      try {
        final info = await const DiagnosticsChannel().info();
        final model = info.device['model'];
        if (model is String && model.trim().isNotEmpty) {
          setDeviceDirectoryModel(model.trim());
        }
      } catch (_) {
        // No native side (tests, older builds): keep the generic default.
      }
  }
}