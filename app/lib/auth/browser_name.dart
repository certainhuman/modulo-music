/// A web browser as a person would name it, from its user agent string:
/// `Chrome on Windows`, `Safari on iOS`. Only for showing; nothing depends
/// on it being right.
String browserName(String userAgent) {
  // Edge and Opera say they are Chrome too, and Chrome says it is Safari,
  // so the order matters.
  final browser = switch (userAgent) {
    _ when userAgent.contains('Edg/') => 'Edge',
    _ when userAgent.contains('OPR/') => 'Opera',
    _ when userAgent.contains('Firefox/') => 'Firefox',
    _ when userAgent.contains('Chrome/') || userAgent.contains('CriOS/') =>
      'Chrome',
    _ when userAgent.contains('Safari/') => 'Safari',
    _ => 'A web browser',
  };
  // Android says it is Linux, and iPads may say they are Macs.
  final system = switch (userAgent) {
    _ when userAgent.contains('Android') => 'Android',
    _ when userAgent.contains('iPhone') || userAgent.contains('iPad') => 'iOS',
    _ when userAgent.contains('Windows') => 'Windows',
    _ when userAgent.contains('CrOS') => 'ChromeOS',
    _ when userAgent.contains('Mac OS X') => 'macOS',
    _ when userAgent.contains('Linux') => 'Linux',
    _ => null,
  };
  return system == null ? browser : '$browser on $system';
}
