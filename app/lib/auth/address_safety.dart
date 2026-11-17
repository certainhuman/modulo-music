import 'dart:io';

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

  final address = InternetAddress.tryParse(host);
  if (address == null) return true;
  if (address.isLoopback || address.isLinkLocal) return false;
  final bytes = address.rawAddress;
  if (address.type == InternetAddressType.IPv4) {
    final [a, b, ..._] = bytes;
    return !(a == 10 ||
        (a == 172 && b >= 16 && b < 32) ||
        (a == 192 && b == 168) ||
        // Shared address space, which Tailscale uses.
        (a == 100 && b >= 64 && b < 128));
  }
  // IPv6 unique local addresses, fc00::/7.
  return (bytes[0] & 0xfe) != 0xfc;
}
