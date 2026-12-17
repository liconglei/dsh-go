import 'dart:io';

String? _deviceDirectoryModel;

/// Overrides the model reported to the Host's device directory (e.g. the phone
/// model). Mobile entry points read it from the platform and set it once at
/// startup. Null keeps the platform default.
void setDeviceDirectoryModel(String? value) => _deviceDirectoryModel = value;

/// Client-hint headers that name this app device for the Host's device
/// directory. The Host infers device display fields from User-Agent and Client
/// Hints; a bare `DSH-Go/<ver> (<platform>)` UA carries no browser token, so
/// without these hints the Host labels the device "unknown device" (未知设备).
/// The Host trusts only quoted hint values and honours the model when the
/// reported platform matches the credential's platform.
///
/// Returns an empty map on platforms the Host's platform set does not
/// recognise (e.g. HarmonyOS), where hints cannot improve the label.
Map<String, String> deviceDirectoryHintHeaders() {
  final os = Platform.operatingSystem;
  final platform = _platformName(os);
  if (platform == null) return const <String, String>{};
  return <String, String>{
    'Sec-CH-UA-Platform': '"$platform"',
    'Sec-CH-UA-Model': '"${_modelName(os, platform)}"',
  };
}

String? _platformName(String os) => switch (os) {
  'windows' => 'Windows',
  'android' => 'Android',
  'ios' => 'iOS',
  _ => null,
};

/// The device label shown in the Host's directory: `<device> on <platform>`,
/// e.g. `DESKTOP-ABC627D on Windows`. The device is the Windows computer name
/// or the phone model set by the app; without one it falls back to `DSH Go`,
/// so the directory never shows "未知设备". The model is displayed verbatim
/// (it is a device identifier, not host-localised UI text), so the platform is
/// joined in-language-independent.
String _modelName(String os, String platform) {
  final device = _deviceName(os);
  return device == null ? 'DSH Go' : '$device on $platform';
}

String? _deviceName(String os) {
  if (os == 'windows') {
    try {
      final name = Platform.localHostname.trim();
      return name.isEmpty ? null : name;
    } catch (_) {
      // localHostname can fail on misconfigured hosts; fall back to generic.
      return null;
    }
  }
  final override = _deviceDirectoryModel;
  return (override != null && override.trim().isNotEmpty) ? override.trim() : null;
}