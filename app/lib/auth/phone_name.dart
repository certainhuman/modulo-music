/// An Android phone as its owner would name it, from what it says about
/// itself: the name in its settings (`Galaxy S24 Ultra`), or failing that,
/// its maker and model (`Google Pixel 8`). Either says what it is by itself,
/// so no `(android)` goes after it. Only for showing; nothing depends on it.
String phoneName({String? given, String? manufacturer, String? model}) {
  final name = given?.trim() ?? '';
  if (name.isNotEmpty) return name;
  final maker = manufacturer?.trim() ?? '';
  final kind = model?.trim() ?? '';
  if (kind.isEmpty) return fallbackPhoneName;
  // Many models carry their maker's name already, as in `OnePlus 9`.
  if (maker.isEmpty || kind.toLowerCase().startsWith(maker.toLowerCase())) {
    return kind;
  }
  // Some makers give theirs in lower case, as Samsung does.
  return '${maker[0].toUpperCase()}${maker.substring(1)} $kind';
}

/// A phone that has said nothing about itself.
const fallbackPhoneName = 'Android phone';
