import 'haptic_event.dart';
import 'haptic_param.dart';
import 'haptic_pattern.dart';

/// Whether [pattern] has nothing in it to feel: no events, or none that
/// rises above zero intensity. Internal.
///
/// A rumble with an empty curve does not count as silent. It is malformed,
/// and the platform says so.
bool isSilentPattern(HapticPattern pattern) => pattern.events.every(
  (event) => switch (event) {
    TransientEvent(:final intensity) => intensity <= 0,
    ContinuousEvent(:final intensity) => switch (intensity.toControlPoints()) {
      [] => false,
      final points => points.every((point) => point['value']! <= 0),
    },
  },
);

/// Checks what a `const` constructor cannot: negative delays, rumbles with
/// no length, and curves out of range or out of order. Internal.
///
/// Called inside an `assert`, so it costs nothing in release. Returns true,
/// or throws an [AssertionError] naming the event and what is wrong with it.
///
/// Without this the native side quietly fixes such a pattern up — clamping
/// a delay to zero, sorting a curve, dropping a rumble — so a typo only
/// feels wrong, and nothing says why.
bool debugCheckPattern(HapticPattern pattern) {
  for (final (index, event) in pattern.events.indexed) {
    String fail(String problem) =>
        'link_haptics: event $index of the pattern $problem';

    if (event.start.isNegative) {
      throw AssertionError(
        fail(
          'starts at ${event.start.inMicroseconds / 1000} ms. Delays count '
          'from the start of the pattern and cannot be negative.',
        ),
      );
    }

    if (event is ContinuousEvent) {
      if (event.duration <= Duration.zero) {
        throw AssertionError(
          fail('is a rumble with no length, which plays nothing.'),
        );
      }
      for (final (name, param) in [
        ('intensity', event.intensity),
        ('sharpness', event.sharpness),
      ]) {
        final problem = _curveProblem(param);
        if (problem != null) throw AssertionError(fail('has a $name $problem'));
      }
    }
  }
  return true;
}

String? _curveProblem(HapticParam param) {
  if (param is! CurveParam) return null; // checked by their constructors
  final points = param.points;
  if (points.isEmpty) return 'curve with no points, which plays nothing.';

  var previous = 0.0;
  for (final (time, value) in points) {
    if (!(time >= 0.0 && time <= 1.0)) {
      return 'curve point at time $time; times run from 0.0 to 1.0 across '
          'the event.';
    }
    if (!(value >= 0.0 && value <= 1.0)) {
      return 'curve point with value $value; values run from 0.0 to 1.0.';
    }
    if (time < previous) {
      return 'curve whose points are out of order ($time comes after '
          '$previous).';
    }
    previous = time;
  }
  return null;
}
