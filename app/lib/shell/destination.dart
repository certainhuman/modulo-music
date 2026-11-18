import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:modulo/auth/session.dart';

/// Top-level sections of the app, shared by the desktop and mobile shells.
/// Settings is not one: it opens over whichever is on screen.
enum Destination {
  home('Home', Icons.home_outlined, Icons.home),
  search('Search', Icons.search_outlined, Icons.search),
  library('Library', Icons.library_music_outlined, Icons.library_music);

  const Destination(this.label, this.icon, this.selectedIcon);

  final String label;
  final IconData icon;
  final IconData selectedIcon;
}

/// The section on screen.
///
/// Held in a provider rather than in the shell so that one section can send
/// the person to another: search opens the albums it finds in the library.
class SelectedDestination extends Notifier<Destination> {
  @override
  Destination build() {
    // Whoever signs in next starts at the start, not where the last
    // person left off.
    ref.watch(sessionProvider.select((session) => session.value?.identity));
    return ref.read(startingDestinationProvider);
  }

  void select(Destination destination) => state = destination;
}

/// The section the app opens on.
final startingDestinationProvider = Provider<Destination>(
  (ref) => Destination.home,
);

final selectedDestinationProvider =
    NotifierProvider<SelectedDestination, Destination>(SelectedDestination.new);
