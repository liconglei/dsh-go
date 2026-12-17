// A directly-reached DSH host: the app talks to the Host's `dsh web` over
// HTTP(S) with the official launch-token / device-pairing session cookie. No
// SSH tunnel, no relay.

/// One saved direct-HTTP host. The session cookie lives in the [SecretStore]
/// (keyed by [id]), never here: configs go to SharedPreferences in clear.
class DirectHttpHostConfig {
  const DirectHttpHostConfig({required this.id, required this.name, required this.url});

  final String id;
  final String name;

  /// Origin of the Host's `dsh web`, e.g. `https://dsh.example.top`.
  final String url;

  Map<String, Object?> toJson() => {'id': id, 'name': name, 'url': url};

  static DirectHttpHostConfig? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final id = raw['id'];
    final name = raw['name'];
    final url = raw['url'];
    if (id is! String || id.isEmpty || url is! String || url.isEmpty) return null;
    return DirectHttpHostConfig(
      id: id,
      name: name is String && name.isNotEmpty ? name : url,
      url: url,
    );
  }
}
