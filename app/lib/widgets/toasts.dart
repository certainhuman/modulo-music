import 'package:material_ui/material_ui.dart';

/// How long a toast with something to do in it stays: longer than one
/// without, which goes in four seconds, so that there is time to do it.
const actionToastTime = Duration(seconds: 6);

/// A toast saying [message], with a button that does [onPressed], as one
/// that undoes what it says was done. Like any other it goes after a
/// while, or when swiped away: one that waited for its button would sit
/// over the page for good.
SnackBar actionToast(
  String message, {
  required String label,
  required VoidCallback onPressed,
  VoidCallback? onVisible,
}) => SnackBar(
  content: Text(message),
  persist: false,
  duration: actionToastTime,
  onVisible: onVisible,
  action: SnackBarAction(label: label, onPressed: onPressed),
);
