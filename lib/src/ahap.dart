import 'dart:convert';

import 'package:flutter/foundation.dart' show mergeSort;
import 'package:flutter/services.dart' show AssetBundle, rootBundle;

import 'haptic_event.dart';
import 'haptic_param.dart';
import 'haptic_pattern.dart';

/// Reads and writes AHAP — Apple Haptic and Audio Pattern — the JSON format
/// Core Haptics loads with `CHHapticPattern(contentsOf:)`.
///
/// AHAP is what haptic design tools export, so this is the door into that
/// ecosystem: author a pattern in a designer, ship the `.ahap` as an asset,
/// and play it through the whole Android ladder rather than only on iOS.
///
/// ```dart
/// final pattern = await Ahap.loadAsset('assets/haptics/explosion.ahap');
/// await LinkHaptics.play(pattern);
/// ```
///
/// It also doubles as pattern serialisation — [encode] of a pattern this
/// package built is a valid `.ahap`.
///
/// ## What crosses over
///
/// Transient and continuous haptic events, with their intensity and sharpness
/// parameter curves. A standalone `Parameter` entry is read as a curve with
/// one point. Audio events (`AudioCustom`, `AudioContinuous`) are
/// **dropped**: this plugin plays haptics only, and never attaches to the
/// app's audio session.
///
/// ## Two details the format gets counter-intuitively
///
/// Both are handled here, and both are easy to get wrong by reading the
/// Core Haptics API instead of the file format:
///
/// - **Control point times are relative to the curve's own `Time`**, the
///   same as the `CHHapticParameterCurve` API. Apple's own authored files
///   show it plainly: a curve at `"Time": 1.207` carries control points
///   starting at `0.0`. A curve that starts at zero reads identically under
///   either convention, which is how the opposite belief survives so easily.
/// - **Curves modulate, they do not replace.** `HapticIntensityControl` is a
///   multiplier over the event's `HapticIntensity` (neutral 1.0), and
///   `HapticSharpnessControl` is an offset added to `HapticSharpness`
///   (neutral 0.0). Decoding folds the two together; encoding writes a
///   neutral event parameter whenever a curve carries the shape.
abstract final class Ahap {
  /// The `Version` written into encoded files.
  static const version = 1;

  /// Core Haptics silently ignores control points past the sixteenth in any
  /// one curve, so [encode] refuses to write a curve longer than this rather
  /// than emit a file that plays differently from the pattern it came from.
  static const maxControlPoints = 16;

  /// What each control does nothing at: intensity multiplies, sharpness adds.
  static const _neutral = {
    'HapticIntensityControl': 1.0,
    'HapticSharpnessControl': 0.0,
  };

  /// How long a sudden change of level takes once decoded, in seconds.
  ///
  /// A curve that starts at another level than the one before it changes the
  /// control at once. Android's envelope hardware may need 20 ms between two
  /// points, and that tier drops the second of any closer pair, which would
  /// lose the change altogether. This leaves room for rounding to whole
  /// milliseconds.
  static const _jump = 0.025;

  // ─────────────────────────────────────────────────────────────────
  // Decoding
  // ─────────────────────────────────────────────────────────────────

  /// Parses AHAP JSON into a pattern.
  ///
  /// Throws [FormatException] if the document is not valid AHAP. Unlike
  /// playback, which fails silently, a malformed asset is a mistake worth
  /// surfacing while you are building.
  static HapticPattern decode(String source) {
    final Object? json;
    try {
      json = jsonDecode(source);
    } on FormatException catch (error) {
      throw FormatException('Not valid JSON: ${error.message}');
    }
    if (json is! Map<String, Object?>) {
      throw const FormatException('AHAP root must be a JSON object.');
    }
    return decodeMap(json);
  }

  /// Loads an AHAP file from the asset bundle and parses it.
  static Future<HapticPattern> loadAsset(
    String key, {
    AssetBundle? bundle,
  }) async => decode(await (bundle ?? rootBundle).loadString(key));

  /// Parses an already-decoded AHAP document.
  static HapticPattern decodeMap(Map<String, Object?> map) {
    final raw = map['Pattern'];
    if (raw is! List) {
      throw const FormatException('AHAP is missing its "Pattern" array.');
    }

    // Curves are collected first: a continuous event needs the curves that
    // point at it before it can be built.
    final curves = <_Curve>[];
    final events = <Map<String, Object?>>[];

    for (final entry in raw) {
      if (entry is! Map) continue;
      // An entry can hold an event and its curve together, and Apple's reader
      // takes both.
      final event = entry['Event'];
      if (event is Map) events.add(event.cast<String, Object?>());

      final curve = entry['ParameterCurve'];
      final parameter = entry['Parameter'];
      final parsed = curve is Map
          ? _Curve.parse(curve.cast<String, Object?>())
          : parameter is Map
          ? _Curve.parseParameter(parameter.cast<String, Object?>())
          : null;
      if (parsed != null) curves.add(parsed);
    }

    // In order, so each event can read them front to back. A stable sort:
    // where two share an instant, the first written still comes first.
    mergeSort(curves, compare: (a, b) => a.time.compareTo(b.time));

    // Only rumbles that will be decoded: one with no length is skipped, and
    // must not keep a curve from the rumble it shapes.
    final rumbles = <(double, double)>[];
    for (final event in events) {
      if (event['EventType'] != 'HapticContinuous') continue;
      final start = _seconds(event['Time']) ?? 0;
      final duration = _seconds(event['EventDuration']) ?? 0;
      if (duration > 0) rumbles.add((start, start + duration));
    }

    final decoded = <HapticEvent>[];
    for (final event in events) {
      final built = _decodeEvent(event, curves, rumbles);
      if (built != null) decoded.add(built);
    }

    return HapticPattern(List.unmodifiable(decoded));
  }

  static HapticEvent? _decodeEvent(
    Map<String, Object?> event,
    List<_Curve> curves,
    List<(double start, double end)> rumbles,
  ) {
    final time = _seconds(event['Time']) ?? 0;
    // A pattern cannot start before itself. Clamped, like every value read
    // here, so a third-party file never trips the checks a hand-written
    // pattern gets. Curves are still matched against the time as written.
    final delay = _duration(time < 0 ? 0 : time);
    final parameters = _eventParameters(event['EventParameters']);

    switch (event['EventType']) {
      case 'HapticTransient':
        return TransientEvent(
          intensity: _resolveTap(
            curves: curves,
            rumbles: rumbles,
            parameterId: 'HapticIntensityControl',
            at: time,
            base: parameters['HapticIntensity'] ?? 1,
            combine: (base, value) => base * value,
          ),
          sharpness: _resolveTap(
            curves: curves,
            rumbles: rumbles,
            parameterId: 'HapticSharpnessControl',
            at: time,
            base: parameters['HapticSharpness'] ?? 0.5,
            combine: (base, value) => base + value,
          ),
          delay: delay,
        );

      case 'HapticContinuous':
        final durationSeconds = _seconds(event['EventDuration']);
        if (durationSeconds == null || durationSeconds <= 0) return null;

        final baseIntensity = parameters['HapticIntensity'] ?? 1;
        final baseSharpness = parameters['HapticSharpness'] ?? 0.5;

        return ContinuousEvent.curved(
          intensity: _resolve(
            curves: curves,
            rumbles: rumbles,
            parameterId: 'HapticIntensityControl',
            start: time,
            duration: durationSeconds,
            base: baseIntensity,
            // Intensity control multiplies the event's own intensity.
            combine: (base, value) => base * value,
          ),
          sharpness: _resolve(
            curves: curves,
            rumbles: rumbles,
            parameterId: 'HapticSharpnessControl',
            start: time,
            duration: durationSeconds,
            base: baseSharpness,
            // Sharpness control shifts the event's own sharpness.
            combine: (base, value) => base + value,
          ),
          duration: _duration(durationSeconds),
          delay: delay,
        );

      // Audio events are intentionally dropped — see the class docs.
      default:
        return null;
    }
  }

  /// Folds the level a control has at a tap into the tap's own [base].
  ///
  /// The last curve to begin decides, even one that is over by then, and never
  /// an older one.
  ///
  /// There is one exception, for files [encode] wrote. It cannot keep a
  /// rumble's curve off a tap that plays during it, so the tap is left alone
  /// here instead, and comes back unchanged. Such a file is known by what
  /// [encode] does where a rumble with a curve of its own ends: it puts the
  /// control back to neutral, unless another such rumble still plays then.
  static double _resolveTap({
    required List<_Curve> curves,
    required List<(double start, double end)> rumbles,
    required String parameterId,
    required double at,
    required double base,
    required double Function(double base, double value) combine,
  }) {
    final controls = curves.where((c) => c.parameterId == parameterId);
    // Compared in whole microseconds, as [encode] writes them, so that a tap
    // one of them away from a rumble's edge still falls on the right side.
    final moment = _duration(at);

    _Curve? last;
    for (final curve in controls) {
      if (_duration(curve.absolutePoints.first.$1) > moment) continue;

      // Of two at one instant, the one a rumble would take.
      if (last == null ||
          last.isNeutral ||
          _duration(last.time) != _duration(curve.time)) {
        last = curve;
      }
    }
    if (last == null) return base.clamp(0.0, 1.0);

    bool startsWith((double, double) rumble, _Curve curve) =>
        _duration(rumble.$1) == _duration(curve.time);
    // The rumbles playing at [time] with a curve of their own, which a lone
    // reset is not.
    Iterable<(double, double)> curvedAt(Duration time) => rumbles.where(
      (rumble) =>
          _duration(rumble.$1) <= time &&
          time < _duration(rumble.$2) &&
          controls.any((c) => !c.isReset && startsWith(rumble, c)),
    );
    bool endsAsEncoded((double, double) rumble) {
      final end = _duration(rumble.$2);
      return controls.any((c) => c.isNeutral && _duration(c.time) == end) ||
          curvedAt(end).isNotEmpty;
    }

    if (rumbles.any((rumble) => startsWith(rumble, last!)) &&
        curvedAt(moment).any(endsAsEncoded)) {
      return base.clamp(0.0, 1.0);
    }

    final (_, level) = _from(last.absolutePoints, at).first;
    return _round(combine(base, level).clamp(0.0, 1.0));
  }

  /// Folds the curves that apply to this event into a [HapticParam].
  ///
  /// A curve sets a control for the whole pattern, not for one event. So an
  /// event is shaped by the curve already running when it starts as well as by
  /// those that start while it plays. There is one exception.
  ///
  /// Where rumbles overlap, a curve that starts with one of them is left to
  /// it. It was most likely written for that rumble, as [encode] does, though
  /// Core Haptics would apply it to both. A reset belongs to neither, and
  /// counts for both.
  static HapticParam _resolve({
    required List<_Curve> curves,
    required List<(double start, double end)> rumbles,
    required String parameterId,
    required double start,
    required double duration,
    required double base,
    required double Function(double base, double value) combine,
  }) {
    final end = start + duration;
    final controls = curves.where((c) => c.parameterId == parameterId);

    // Whether this event starts while a rumble with a curve of its own plays.
    final overlapped = rumbles.any(
      (rumble) =>
          _before(rumble.$1, start) &&
          _before(start, rumble.$2) &&
          controls.any((c) => _near(c.time, rumble.$1)),
    );

    final claimed = <_Curve>[];
    for (final curve in controls) {
      if (!_before(curve.time, end)) break;
      if (!curve.isReset &&
          !_near(curve.time, start) &&
          (overlapped || curve.time > start) &&
          rumbles.any((r) => _near(curve.time, r.$1))) {
        continue;
      }

      // Two at one instant have no defined winner. The first is kept, except
      // that a reset never hides a shape.
      if (claimed.isEmpty || !_near(claimed.last.time, curve.time)) {
        claimed.add(curve);
      } else if (claimed.last.isNeutral) {
        claimed.last = curve;
      }
    }

    final points = [
      for (final (at, value) in _join(
        claimed,
        start: start,
        end: end,
        neutral: _neutral[parameterId]!,
      ))
        // Normalised onto the event's span. Rounded because the subtract-
        // then-divide leaves float noise that would otherwise show up as a
        // control point at 0.9999999999999999.
        (
          _round(((at - start) / duration).clamp(0.0, 1.0)),
          _round(combine(base, value).clamp(0.0, 1.0)),
        ),
    ];
    if (points.isEmpty) return ConstantParam(base.clamp(0.0, 1.0));

    final collapsed = points.map((p) => p.$2).toSet();
    if (collapsed.length == 1) return ConstantParam(collapsed.first);

    return CurveParam(List.unmodifiable(points));
  }

  /// The level a control passes through between [start] and [end], as one run
  /// of (seconds from the pattern's start, value) points.
  ///
  /// The control sits at [neutral] until the first curve's first point, holds
  /// a curve's last value once it is over, and is taken over by the next curve
  /// wherever that one begins. [curves] are in order of time, and may begin
  /// before [start].
  static List<(double, double)> _join(
    List<_Curve> curves, {
    required double start,
    required double end,
    required double neutral,
  }) {
    final joined = <(double, double)>[];

    for (final (index, curve) in curves.indexed) {
      final points = _from(curve.absolutePoints, start);
      final (at, value) = points.first;
      final next = index + 1 < curves.length
          ? curves[index + 1].absolutePoints.first.$1
          : end;
      final limit = next < end ? next : end;
      // Nothing of it falls inside the event: it begins too late, or another
      // curve has taken over by then.
      if (!_before(at, limit)) continue;

      // Where the level changes at once, hold the old one until just before.
      final hold = at - _jump;
      if (_near(_levelAt(joined, at, neutral), value)) {
        joined.removeWhere((p) => p.$1 >= at || _near(p.$1, at));
      } else if (hold > start) {
        final held = _levelAt(joined, hold, neutral);
        joined
          ..removeWhere((p) => p.$1 >= hold)
          ..add((hold, held));
      } else {
        joined.clear();
      }
      joined.add((at, value));

      for (var i = 1; i < points.length; i++) {
        final (time, level) = points[i];
        if (time <= limit || _near(time, limit)) {
          joined.add((time, level));
          continue;
        }
        // Cut where the event ends or the next curve takes over, at the level
        // it has reached by then rather than the one it was heading for.
        final (lastTime, lastLevel) = points[i - 1];
        if (!_near(lastTime, limit)) {
          final along = (limit - lastTime) / (time - lastTime);
          joined.add((limit, lastLevel + (level - lastLevel) * along));
        }
        break;
      }
    }
    return joined;
  }

  /// [points] from [start] on, beginning with the level reached by then.
  static List<(double, double)> _from(
    List<(double, double)> points,
    double start,
  ) {
    final next = points.indexWhere((p) => _before(start, p.$1));
    if (next == 0) return points;
    final (lastTime, lastLevel) = next < 0 ? points.last : points[next - 1];
    if (next < 0) return [(start, lastLevel)];

    final (time, level) = points[next];
    final along = (start - lastTime) / (time - lastTime);
    return [
      (start, lastLevel + (level - lastLevel) * along),
      ...points.skip(next),
    ];
  }

  /// The level [points] reach at time [at], or [neutral] where there are none.
  static double _levelAt(
    List<(double, double)> points,
    double at,
    double neutral,
  ) {
    if (points.isEmpty) return neutral;
    if (at <= points.first.$1) return points.first.$2;
    for (var i = 1; i < points.length; i++) {
      final (time, level) = points[i];
      if (at > time) continue;
      final (lastTime, lastLevel) = points[i - 1];
      if (time <= lastTime) return level;
      return lastLevel +
          (level - lastLevel) * (at - lastTime) / (time - lastTime);
    }
    return points.last.$2;
  }

  // ─────────────────────────────────────────────────────────────────
  // Encoding
  // ─────────────────────────────────────────────────────────────────

  /// Serialises a pattern as AHAP JSON.
  ///
  /// The result is a valid `.ahap` that Core Haptics and third-party haptic
  /// tools can open. [metadata] is written verbatim into the file's
  /// `Metadata` object.
  ///
  /// Throws [StateError] if any curve exceeds [maxControlPoints], since Core
  /// Haptics would silently drop the extra points and play something other
  /// than the pattern given.
  static String encode(
    HapticPattern pattern, {
    Map<String, Object?>? metadata,
    bool pretty = true,
  }) {
    final map = encodeMap(pattern, metadata: metadata);
    return pretty
        ? const JsonEncoder.withIndent('  ').convert(map)
        : jsonEncode(map);
  }

  /// Builds the AHAP document for [pattern] without serialising it.
  static Map<String, Object?> encodeMap(
    HapticPattern pattern, {
    Map<String, Object?>? metadata,
  }) {
    // Curves are built first so that a reset can be skipped where another
    // curve for the same parameter begins at the same instant — two of them
    // at one moment have no defined winner.
    // A rumble with an empty curve or no length is dropped by both native
    // renderers, so it is left out here too rather than written as something
    // that plays.
    final events = [
      for (final event in pattern.events)
        if (event is! ContinuousEvent ||
            (event.duration > Duration.zero &&
                event.intensity.toControlPoints().isNotEmpty &&
                event.sharpness.toControlPoints().isNotEmpty))
          event,
    ];

    final curves = <int, Map<String, Map<String, Object?>>>{};
    // Every curve's span per parameter, so a reset can tell whether that
    // parameter is still being driven by something else when it lands.
    final curveSpans = <String, List<({double start, double end})>>{};

    for (var i = 0; i < events.length; i++) {
      final event = events[i];
      if (event is! ContinuousEvent) continue;

      final start = _toSeconds(event.delay);
      final built = <String, Map<String, Object?>>{};

      for (final (id, param) in [
        ('HapticIntensityControl', event.intensity),
        ('HapticSharpnessControl', event.sharpness),
      ]) {
        final curve = _encodeCurve(
          param,
          parameterId: id,
          start: start,
          duration: _toSeconds(event.duration),
        );
        if (curve == null) continue;
        built[id] = curve;
        // `start` arrives rounded from _toSeconds; `end` is a sum of two
        // rounded values, which can bring the noise back, so it rounds
        // again — as the reset time it is compared against does. Without
        // that, an end of 0.6000000000000001 swallows the reset at 0.6 that
        // should have followed it.
        (curveSpans[id] ??= []).add((
          start: start,
          end: _round(start + _toSeconds(event.duration)),
        ));
      }

      if (built.isNotEmpty) curves[i] = built;
    }

    final entries = <Map<String, Object?>>[];

    for (var i = 0; i < events.length; i++) {
      final event = events[i];
      switch (event) {
        case TransientEvent():
          entries.add({
            'Event': {
              'Time': _toSeconds(event.delay),
              'EventType': 'HapticTransient',
              'EventParameters': [
                _parameter('HapticIntensity', event.intensity),
                _parameter('HapticSharpness', event.sharpness),
              ],
            },
          });

        case ContinuousEvent():
          final start = _toSeconds(event.delay);
          final duration = _toSeconds(event.duration);
          final built = curves[i] ?? const {};
          final intensity = built['HapticIntensityControl'];
          final sharpness = built['HapticSharpnessControl'];

          entries.add({
            'Event': {
              'Time': start,
              'EventType': 'HapticContinuous',
              'EventDuration': duration,
              'EventParameters': [
                // Neutral where a curve carries the shape, so the two do not
                // compound — intensity control multiplies, sharpness offsets.
                _parameter(
                  'HapticIntensity',
                  intensity == null ? _constantOf(event.intensity) : 1.0,
                ),
                _parameter(
                  'HapticSharpness',
                  sharpness == null ? _constantOf(event.sharpness) : 0.0,
                ),
              ],
            },
          });
          if (intensity != null) entries.add({'ParameterCurve': intensity});
          if (sharpness != null) entries.add({'ParameterCurve': sharpness});

          // A dynamic parameter is not tied to the event it was written for:
          // it modulates every event in the pattern from the moment it is
          // delivered. Without these resets, a curve that fades to zero
          // silences whatever comes after it, and a tap overlapping a rumble
          // plays at the curve's current value. Putting each parameter back
          // to neutral stops it where the rumble ends. It cannot be
          // stopped *during* the rumble — the format has no per-event
          // curves — so a tap overlapping one is still modulated by it.
          for (final (id, neutral) in [
            if (intensity != null) ('HapticIntensityControl', 1.0),
            if (sharpness != null) ('HapticSharpnessControl', 0.0),
          ]) {
            final at = _round(start + duration);

            // Only written where nothing else is driving this parameter. A
            // curve that begins exactly here would be fighting the reset for
            // one instant with no defined winner, and a curve still running
            // here — an overlapping rumble — would have the reset cut
            // through the middle of it. The event's own curve ends at `at`,
            // so the half-open test does not match it.
            final busy =
                curveSpans[id]?.any(
                  (span) => span.start <= at && at < span.end,
                ) ??
                false;
            if (busy) continue;
            entries.add({
              'Parameter': {
                'ParameterID': id,
                'ParameterValue': neutral,
                'Time': at,
              },
            });
          }
      }
    }

    return {'Version': version, 'Metadata': ?metadata, 'Pattern': entries};
  }

  /// Returns the curve dictionary, or null when the parameter is constant and
  /// the event parameter alone can carry it.
  static Map<String, Object?>? _encodeCurve(
    HapticParam param, {
    required String parameterId,
    required double start,
    required double duration,
  }) {
    final points = param.toControlPoints();
    final values = points.map((p) => p['value']!).toSet();
    if (values.length <= 1) return null;

    // Until a curve's first point the control sits at its neutral value, and
    // the event parameter is written neutral too — so a curve that starts
    // late would play at full strength until it began. Hold the first value
    // from the event's start instead, as this package's own renderers do.
    final head = points.reduce((a, b) => b['time']! < a['time']! ? b : a);
    if (head['time']! > 0) {
      points.insert(0, {'time': 0.0, 'value': head['value']!});
    }

    if (points.length > maxControlPoints) {
      throw StateError(
        'A $parameterId curve has ${points.length} control points, counting '
        'the one that holds its first value from the event\'s start; Core '
        'Haptics ignores everything past $maxControlPoints. Simplify the '
        'curve before encoding it as AHAP.',
      );
    }

    return {
      'ParameterID': parameterId,
      'Time': start,
      'ParameterCurveControlPoints': [
        for (final point in points)
          {
            // Measured from this curve's own `Time`, which is `start`.
            'Time': _round(point['time']! * duration),
            'ParameterValue': _round(point['value']!),
          },
      ],
    };
  }

  static double _constantOf(HapticParam param) =>
      param.toControlPoints().first['value']!;

  static Map<String, Object?> _parameter(String id, double value) => {
    'ParameterID': id,
    'ParameterValue': _round(value.clamp(0.0, 1.0)),
  };

  // ─────────────────────────────────────────────────────────────────
  // Helpers
  // ─────────────────────────────────────────────────────────────────

  static Map<String, double> _eventParameters(Object? raw) {
    final parameters = <String, double>{};
    if (raw is! List) return parameters;
    for (final entry in raw) {
      if (entry is! Map) continue;
      final id = entry['ParameterID'];
      final value = entry['ParameterValue'];
      final parsed = _asDouble(value);
      if (id is String && parsed != null) parameters[id] = parsed;
    }
    return parameters;
  }

  static double? _seconds(Object? raw) => _asDouble(raw);

  /// Reads a number that may have been written as a string.
  ///
  /// AHAP is JSON, so every number in a hand-written or exported file is
  /// *meant* to be a JSON number — but quoted numbers turn up in the wild,
  /// and a file that is otherwise valid should not lose an event over a pair
  /// of quotes. Anything unreadable is `null`, and the caller decides whether
  /// that means a default or a skipped event.
  ///
  /// NaN and the infinities are unreadable too, from either form. JSON has no
  /// literal for them, but `"NaN"` parses to one and so does `1e400` — even
  /// unquoted, since `jsonDecode` yields `Infinity` for it. A non-finite
  /// number of seconds then throws `UnsupportedError` out of the `.round()`
  /// that builds a [Duration], which a caller catching [FormatException]
  /// would never see: the same class of surprise as the `TypeError` this
  /// helper replaced. Rejected here, such a value is simply absent, and the
  /// field's own default applies.
  static double? _asDouble(Object? raw) {
    final value = switch (raw) {
      final num value => value.toDouble(),
      final String value => double.tryParse(value),
      _ => null,
    };
    return value != null && value.isFinite ? value : null;
  }

  /// AHAP counts in seconds; this package counts in [Duration].
  static Duration _duration(double seconds) => Duration(
    microseconds: (seconds * Duration.microsecondsPerSecond).round(),
  );

  static double _toSeconds(Duration duration) =>
      _round(duration.inMicroseconds / Duration.microsecondsPerSecond);

  /// Keeps the JSON readable and free of float noise like `0.30000000000000004`.
  static double _round(double value) => double.parse(value.toStringAsFixed(6));

  static bool _near(double a, double b) => (a - b).abs() < 1e-6;

  /// Whether [a] comes before [b] by more than float noise.
  static bool _before(double a, double b) => a < b && !_near(a, b);
}

/// One `ParameterCurve` entry. Its control point times are measured from
/// the curve's own [time], the way the format and the API both express them.
class _Curve {
  _Curve({required this.parameterId, required this.time, required this.points});

  final String parameterId;
  final double time;
  final List<(double time, double value)> points;

  /// [points] measured from the start of the pattern rather than the curve.
  late final List<(double time, double value)> absolutePoints = [
    for (final (at, value) in points) (time + at, value),
  ];

  /// Whether this curve leaves its control at neutral all the way through: a
  /// reset, not a shape. It exists to undo an earlier curve, which is how a
  /// writer that has only pattern-wide parameters stops one event's curve
  /// leaking onto the next.
  late final bool isNeutral = switch (Ahap._neutral[parameterId]) {
    final neutral? => points.every((p) => Ahap._near(p.$2, neutral)),
    null => false,
  };

  /// Whether this is only a reset: neutral, and a single level. A curve that
  /// rounds to neutral is still the curve of the rumble it was written for.
  bool get isReset => isNeutral && points.length == 1;

  /// A standalone `Parameter`: one level, set at one moment.
  static _Curve? parseParameter(Map<String, Object?> map) {
    final id = map['ParameterID'];
    final value = Ahap._seconds(map['ParameterValue']);
    if (id is! String || value == null) return null;
    return _Curve(
      parameterId: id,
      time: Ahap._seconds(map['Time']) ?? 0,
      points: [(0, value)],
    );
  }

  static _Curve? parse(Map<String, Object?> map) {
    final id = map['ParameterID'];
    if (id is! String) return null;

    final raw = map['ParameterCurveControlPoints'];
    if (raw is! List) return null;

    final points = <(double, double)>[];
    for (final entry in raw) {
      if (entry is! Map) continue;
      final time = Ahap._asDouble(entry['Time']);
      final value = Ahap._asDouble(entry['ParameterValue']);
      if (time != null && value != null) points.add((time, value));
    }
    if (points.isEmpty) return null;
    points.sort((a, b) => a.$1.compareTo(b.$1));

    // A missing key takes the field's default, and `Time` defaults to zero.
    // Falling back to the first control point's time would have been the
    // absolute reading of it, and points are relative. Read rather than
    // cast: a file with `"Time": "0.5"` used to throw a TypeError, which
    // callers catching FormatException never saw.
    return _Curve(
      parameterId: id,
      time: Ahap._asDouble(map['Time']) ?? 0,
      points: points,
    );
  }
}
