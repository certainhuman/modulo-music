import 'package:flutter/gestures.dart';
import 'package:flutter/rendering.dart';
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

/// Who else is credited beside those [theirs] picks out, as on their own
/// page: "ft. B", "ft. B & C" or "ft. B, C & D", each who has a page linking
/// to it. Empty when nobody else is.
List<LinkPart> featuredParts(
  List<ArtistCredit> credits,
  bool Function(ArtistCredit credit) theirs,
) {
  final others = <ArtistCredit>[];
  for (final credit in credits) {
    if (theirs(credit) || others.any((other) => other.name == credit.name)) {
      continue;
    }
    others.add(credit);
  }
  return [
    if (others.isNotEmpty) const LinkPart('ft. '),
    for (final (index, credit) in others.indexed) ...[
      if (index > 0) LinkPart(index == others.length - 1 ? ' & ' : ', '),
      LinkPart(credit.name, ArtistPlace.of(credit)),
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

/// Makes the [LinkedText]s under it plain words, whose names open nothing:
/// in a row on a phone, where a finger meant to play the row would land on
/// a name and open its page instead. Its menu goes there.
class PlainNames extends InheritedWidget {
  const PlainNames({super.key, this.plain = true, required super.child});

  final bool plain;

  /// Whether names around [context] are plain words.
  static bool of(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<PlainNames>()?.plain ?? false;

  @override
  bool updateShouldNotify(PlainNames oldWidget) => plain != oldWidget.plain;
}

/// One run of text, such as a track's artists and album, in which names
/// that have a page open it when tapped, in the section on screen. Tapping
/// elsewhere on the text does whatever tapping its row does. Pointed at, a
/// name is underlined and brightened, as a link is. Under [PlainNames], it
/// is all plain words.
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

  /// Which of the parts the pointer is over, if a link.
  int? _hovered;

  final _text = GlobalKey();

  /// Notes which link is at [local], in the text, if any. Worked out from
  /// where each link is laid out rather than told by the links themselves:
  /// each redraw makes them anew, and a pointer over one would seem to
  /// leave the old and enter the new, over and over.
  void _pointAt(Offset? local) {
    final over = local == null ? null : _linkAt(local);
    if (over != _hovered) setState(() => _hovered = over);
  }

  int? _linkAt(Offset local) {
    final paragraph = _text.currentContext?.findRenderObject();
    if (paragraph is! RenderParagraph) return null;
    var start = 0;
    for (final (index, part) in widget.parts.indexed) {
      final end = start + part.text.length;
      if (part.place != null &&
          paragraph
              .getBoxesForSelection(
                TextSelection(baseOffset: start, extentOffset: end),
              )
              .any((box) => box.toRect().contains(local))) {
        return index;
      }
      start = end;
    }
    return null;
  }

  @override
  void didUpdateWidget(LinkedText oldWidget) {
    super.didUpdateWidget(oldWidget);
    // Other words, other places: the pointer has to move again.
    if (_hovered != null && widget.parts.length != oldWidget.parts.length) {
      _hovered = null;
    }
  }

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
    final plain = PlainNames.of(context);
    final hovered = TextStyle(
      color: Theme.of(context).colorScheme.onSurface,
      decoration: TextDecoration.underline,
    );
    final text = Text.rich(
      key: _text,
      TextSpan(
        children: [
          for (final (index, part) in widget.parts.indexed)
            switch (part.place) {
              final place? when !plain => TextSpan(
                text: part.text,
                recognizer: _recognizer(place),
                mouseCursor: SystemMouseCursors.click,
                style: _hovered == index ? hovered : null,
              ),
              _ => TextSpan(text: part.text),
            },
        ],
      ),
      style: widget.style,
      textAlign: widget.textAlign,
      maxLines: widget.maxLines,
      overflow: TextOverflow.ellipsis,
    );
    // Only where something links: plain words have nothing to point at.
    if (plain || !widget.parts.any((part) => part.place != null)) return text;
    return MouseRegion(
      opaque: false,
      hitTestBehavior: HitTestBehavior.deferToChild,
      onHover: (event) => _pointAt(event.localPosition),
      onExit: (_) => _pointAt(null),
      child: text,
    );
  }
}
