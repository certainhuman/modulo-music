import 'package:material_ui/material_ui.dart';

/// Top-level sections of the app, shared by the desktop and mobile shells.
enum Destination {
  library('Library', Icons.library_music_outlined, Icons.library_music),
  search('Search', Icons.search_outlined, Icons.search),
  settings('Settings', Icons.settings_outlined, Icons.settings);

  const Destination(this.label, this.icon, this.selectedIcon);

  final String label;
  final IconData icon;
  final IconData selectedIcon;
}
