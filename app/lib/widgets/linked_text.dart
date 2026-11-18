import 'package:flutter/gestures.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:modulo/server/models.dart';
import 'package:modulo/shell/page_stack.dart';

/// A piece of a [LinkedText]: plain, or opening [place] when tapped.
class LinkPart {
  const LinkPart(this.text, [this.place]);

  final String text;
  final Place? place;
}

/// The parts that name who is credited: each artist who has a page links to
/// it. Falls back to [printed], unlinked, where nothing more is known.
List<LinkPart> creditParts(List<ArtistCredit> credits, {String? printed}) {
  if (credits.isEmpty) return [if (printed != null) LinkPart(printed)];
  return [
    for (final credit in credits) ...[
      LinkPart(credit.name, ArtistPlace.of(credit)),
      if (credit.joinPhrase.isNotEmpty) LinkPart(credit.joinPhrase),
    ],
  ];
}

/// [parts] joined by [separator], leaving out empty groups.
List<LinkPart> joinParts(
  Iterable<List<LinkPart>> groups, {
  String separator = ' · ',
}) {
  final joined = <LinkPart>[];
  for (final group in groups) {
    if (group.isEmpty) continue;
    if (joined.isNotEmpty) joined.add(LinkPart(separator));
    joined.addAll(group);
  }
  return joined;
}

/// One run of text, such as a track's artists and album, in which names
/// that have a page open it when tapped, in the section on screen. Tapping
/// elsewhere on the text does whatever tapping its row does.
class LinkedText extends ConsumerStatefulWidget {
  const LinkedText(
    this.parts, {
    super.key,
    this.style,
    this.maxLines = 1,
    this.textAlign,
    this.onOpen,
  });

  final List<LinkPart> parts;
  final TextStyle? style;
  final int maxLines;
  final TextAlign? textAlign;

  /// Called before a link opens its page, as to close a sheet it is in.
  final VoidCallback? onOpen;

  @override
  ConsumerState<LinkedText> createState() => _LinkedTextState();
}

class _LinkedTextState extends ConsumerState<LinkedText> {
  final _recognizers = <TapGestureRecognizer>[];

  @override
  void dispose() {
    _disposeRecognizers();
    super.dispose();
  }

  void _disposeRecognizers() {
    for (final recognizer in _recognizers) {
      recognizer.dispose();
    }
    _recognizers.clear();
  }

  TapGestureRecognizer _recognizer(Place place) {
    final recognizer = TapGestureRecognizer()
      ..onTap = () {
        widget.onOpen?.call();
        openPlace(ref, place);
      };
    _recognizers.add(recognizer);
    return recognizer;
  }

  @override
  Widget build(BuildContext context) {
    _disposeRecognizers();
    return Text.rich(
      TextSpan(
        children: [
          for (final part in widget.parts)
            switch (part.place) {
              final place? => TextSpan(
                text: part.text,
                recognizer: _recognizer(place),
                mouseCursor: SystemMouseCursors.click,
              ),
              null => TextSpan(text: part.text),
            },
        ],
      ),
      style: widget.style,
      textAlign: widget.textAlign,
      maxLines: widget.maxLines,
      overflow: TextOverflow.ellipsis,
    );
  }
}
