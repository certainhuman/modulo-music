/// Whether talking to the server at [url] would send passwords and tokens
/// across networks other people may watch, unencrypted.
///
/// Plain `http://` is fine on this device and on a home or office network,
/// and over Tailscale, which encrypts by itself. Anywhere else it is not.
bool sendsInTheClear(Uri url) {
  if (url.scheme != 'http') return false;
  final host = url.host.toLowerCase();
  if (host.isEmpty || host == 'localhost' || host.endsWith('.localhost')) {
    return false;
  }
  // Names that only mean something nearby: "nas", "server.local",
  // "music.lan", "pc.home.arpa".
  if (!host.contains('.') && !host.contains(':')) return false;
  for (final suffix in ['.local', '.lan', '.home', '.internal', '.home.arpa']) {
    if (host.endsWith(suffix)) return false;
  }
  if (host.endsWith('.ts.net')) return false;

  final bytes = _addressBytes(host);
  if (bytes == null) return true;
  if (bytes.length == 4) {
    final [a, b, ..._] = bytes;
    return !(a == 127 ||
        a == 10 ||
        (a == 172 && b >= 16 && b < 32) ||
        (a == 192 && b == 168) ||
        // Link-local.
        (a == 169 && b == 254) ||
        // Shared address space, which Tailscale uses.
        (a == 100 && b >= 64 && b < 128));
  }
  // Loopback, ::1.
  if (bytes.take(15).every((byte) => byte == 0) && bytes[15] == 1) {
    return false;
  }
  // Link-local, fe80::/10.
  if (bytes[0] == 0xfe && (bytes[1] & 0xc0) == 0x80) return false;
  // Unique local addresses, fc00::/7.
  return (bytes[0] & 0xfe) != 0xfc;
}

/// The bytes of [host] if it is an IP address, four of them or sixteen.
/// Parsed by hand rather than by `dart:io`, which a web browser lacks.
List<int>? _addressBytes(String host) {
  try {
    return Uri.parseIPv4Address(host);
  } on FormatException {
    // Not IPv4; perhaps IPv6.
  }
  try {
    return Uri.parseIPv6Address(host);
  } on FormatException {
    return null;
  }
}
