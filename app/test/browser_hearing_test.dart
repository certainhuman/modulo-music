import 'package:flutter_test/flutter_test.dart';
import 'package:modulo/playback/browser_hearing.dart';

/// What a browser says, as Chrome was found to: the element 10 s into the
/// song as the context's time is 5 s, and the context's time 4.946 s heard
/// at 1000 ms by the page's clock, which is [now].
BrowserReading _reading({
  double element = 10,
  double context = 5,
  double stampContext = 4.946,
  double stampAt = 1000,
  double now = 1000,
  double rate = 1,
  double? outputLatency = 0.056,
}) => (
  elementSeconds: element,
  contextSeconds: context,
  stampContextSeconds: stampContext,
  stampMilliseconds: stampAt,
  nowMilliseconds: now,
  rate: rate,
  outputLatencySeconds: outputLatency,
);

void _near(Duration heard, double seconds) => expect(
  heard.inMicroseconds,
  closeTo(seconds * 1e6, 1),
  reason: '$heard against ${seconds}s',
);

void main() {
  test(
    'what is heard is the element\'s time as of the context\'s time heard',
    () {
      final hearing = BrowserHearing();
      // The context is 54 ms ahead of what is heard: so is the element.
      _near(hearing.heard(_reading()), 9.946);
      // 4 ms on by the page's clock, with the element and the context where
      // they were, between two renders.
      _near(hearing.heard(_reading(now: 1004)), 9.950);
      // A render on: both moved 10 ms.
      _near(
        hearing.heard(_reading(element: 10.01, context: 5.01, now: 1004)),
        9.950,
      );
    },
  );

  test('played faster, what the context holds took less of the song', () {
    final hearing = BrowserHearing()..rateChanged(1.01, contextSeconds: 4);
    _near(hearing.heard(_reading(rate: 1.01)), 10 - 0.054 * 1.01);
  });

  test('a change of rate counts from when it was made', () {
    final hearing = BrowserHearing();
    expect(hearing.heard(_reading()), isNotNull);
    // Made as the context's time was 4.98 s: what was heard from 4.946 s to
    // then went at 1, the rest at 1.01.
    hearing.rateChanged(1.01, contextSeconds: 4.98);
    _near(hearing.heard(_reading(rate: 1.01)), 10 - (0.034 + 0.02 * 1.01));
    // Set back by the browser, as on loading a song: at 1 from when that
    // is seen, the context's 5.03 s. Heard 30 ms on is 4.976 s.
    _near(
      hearing.heard(_reading(element: 10.03, context: 5.03, now: 1030)),
      10.03 - (0.004 + 0.05 * 1.01),
    );
  });

  test('a timestamp taken at a bad moment doesn\'t count', () {
    final hearing = BrowserHearing();
    for (var i = 0; i < 4; i++) {
      hearing.heard(
        _reading(
          now: 1000.0 + i,
          stampAt: 1000.0 + i,
          stampContext: 4.946 + i / 1000,
          element: 10 + i / 1000,
          context: 5 + i / 1000,
        ),
      );
    }
    // 20 ms late, once.
    _near(
      hearing.heard(
        _reading(
          now: 1004,
          stampAt: 1024,
          stampContext: 4.950,
          element: 10.004,
          context: 5.004,
        ),
      ),
      9.950,
    );
  });

  test('without the output\'s timestamps, by its latency', () {
    final hearing = BrowserHearing();
    // As a browser that doesn't say says 0.
    _near(
      hearing.heard(_reading(stampAt: 0, stampContext: 0, rate: 1.01)),
      10 - 0.056 * 1.01,
    );
    // Nor its latency: the element's own time, the best there is.
    _near(
      hearing.heard(_reading(stampAt: 0, stampContext: 0, outputLatency: null)),
      10,
    );
  });

  test('timestamps grown old, or that make no sense, are not believed', () {
    final hearing = BrowserHearing();
    _near(hearing.heard(_reading()), 9.946);
    // Over 5 s on, with none since: by the latency.
    _near(
      hearing.heard(
        _reading(
          now: 6100,
          stampAt: 0,
          stampContext: 0,
          element: 15.1,
          context: 10.1,
        ),
      ),
      15.1 - 0.056,
    );
    // Heard ahead of what the context has: not so.
    final other = BrowserHearing();
    _near(other.heard(_reading(stampContext: 5.2)), 10 - 0.056);
    // Two seconds behind: not so either.
    _near(other.heard(_reading(stampContext: 3)), 10 - 0.056);
  });
}
