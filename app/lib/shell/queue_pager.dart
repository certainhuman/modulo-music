import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:modulo/playback/playback_controller.dart';
import 'package:modulo/theme/tokens.dart';

/// The queue as pages side by side, with the track that is playing on
/// screen. Swiping to the one after it, or before, plays that one, and
/// when the player moves on by itself the pages follow.
///
/// The pages are pictures and names, for the eye: the buttons for next and
/// previous are what assistive technology is told about.
class QueuePager extends ConsumerStatefulWidget {
  const QueuePager({super.key, required this.page});

  /// What stands for [item]. [current] is whether it is the one playing.
  final Widget Function(BuildContext context, QueueItem item, bool current)
  page;

  @override
  ConsumerState<QueuePager> createState() => _QueuePagerState();
}

class _QueuePagerState extends ConsumerState<QueuePager> {
  late final _pages = PageController(
    initialPage: ref.read(playbackProvider).index,
  );

  /// Whether a finger set the pages moving, so that where they come to rest
  /// is the track to play. Otherwise they are on their way to the one that
  /// is playing, or were stopped on the way.
  bool _swiped = false;

  @override
  void dispose() {
    _pages.dispose();
    super.dispose();
  }

  /// Shows the track now playing, as when the one before it ended.
  void _follow(int index) {
    if (!_pages.hasClients) return;
    final at = _pages.page?.round();
    if (at == index) return;
    // The player has moved on, whatever a finger was doing: the pages stop
    // where they were, which is no choice of track, and go to its new one.
    // Out of sight, as under the full player or with the screen off, they
    // cannot move, so where they stop can be any track before it.
    _swiped = false;
    if (at != null && (at - index).abs() == 1 && !Motion.reduced(context)) {
      _pages.animateToPage(index, duration: Motion.slide, curve: Motion.enter);
    } else {
      _pages.jumpToPage(index);
    }
  }

  bool _moved(ScrollNotification notification) {
    // Only these pages, not anything scrolling on one of them.
    if (notification.depth != 0) return false;
    if (notification is ScrollStartNotification &&
        notification.dragDetails != null) {
      _swiped = true;
    } else if (notification is ScrollEndNotification && _swiped) {
      _swiped = false;
      _play();
    }
    return false;
  }

  /// Plays the track whose page a swipe came to rest on.
  void _play() {
    if (!_pages.hasClients) return;
    final page = _pages.page?.round();
    final playback = ref.read(playbackProvider);
    if (page == null || page == playback.index) return;
    final controller = ref.read(playbackProvider.notifier);
    if (page == playback.index + 1) {
      controller.next();
    } else if (page == playback.index - 1) {
      controller.stepBack();
    } else {
      controller.jumpTo(page);
    }
  }

  @override
  Widget build(BuildContext context) {
    ref.listen(
      playbackProvider.select((state) => state.index),
      (_, index) => _follow(index),
    );
    final queue = ref.watch(playbackProvider.select((state) => state.queue));
    final index = ref.watch(playbackProvider.select((state) => state.index));
    return ExcludeSemantics(
      child: NotificationListener<ScrollNotification>(
        onNotification: _moved,
        // By a finger only: a mouse drags nothing here.
        child: ScrollConfiguration(
          behavior: ScrollConfiguration.of(context)
              .copyWith(dragDevices: touchOnly, scrollbars: false),
          child: PageView.builder(
            controller: _pages,
            itemCount: queue.length,
            itemBuilder: (context, at) =>
                widget.page(context, queue[at], at == index),
          ),
        ),
      ),
    );
  }
}
