import 'dart:convert';

import 'package:link_haptics/link_haptics.dart';
import 'package:link_haptics/testing.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('Ahap.decode', () {
    test('reads a transient event', () {
      final pattern = Ahap.decode('''
      {
        "Version": 1,
        "Pattern": [
          { "Event": {
              "Time": 0.25,
              "EventType": "HapticTransient",
              "EventParameters": [
                { "ParameterID": "HapticIntensity", "ParameterValue": 0.8 },
                { "ParameterID": "HapticSharpness", "ParameterValue": 0.3 }
              ] } }
        ]
      }''');

      final event = pattern.events.single as TransientEvent;
      expect(event.delay, const Duration(milliseconds: 250));
      expect(event.intensity, 0.8);
      expect(event.sharpness, 0.3);
    });

    test(
      'a file out of range decodes to a pattern that passes the checks',
      () async {
        // Negative times, loud values and a curve past its event: every value
        // is clamped on the way in, so a third-party file never trips the
        // asserts a hand-written pattern gets.
        final pattern = Ahap.decode('''
      {
        "Pattern": [
          { "Event": {
              "Time": -0.1,
              "EventType": "HapticTransient",
              "EventParameters": [
                { "ParameterID": "HapticIntensity", "ParameterValue": 1.7 },
                { "ParameterID": "HapticSharpness", "ParameterValue": -2 }
              ] } },
          { "Event": {
              "Time": -0.05,
              "EventType": "HapticContinuous",
              "EventDuration": 0.2,
              "EventParameters": [
                { "ParameterID": "HapticIntensity", "ParameterValue": 3 }
              ] } },
          { "ParameterCurve": {
              "ParameterID": "HapticIntensityControl",
              "Time": -0.05,
              "ParameterCurveControlPoints": [
                { "Time": 0.4, "ParameterValue": 2 },
                { "Time": 0, "ParameterValue": 0.5 }
              ] } }
        ]
      }''');

        final [tap as TransientEvent, rumble as ContinuousEvent] =
            pattern.events;
        expect(tap.delay, Duration.zero);
        expect(tap.intensity, 1.0);
        expect(tap.sharpness, 0.0);
        expect(rumble.delay, Duration.zero);

        // play() runs its checks before anything else; switched off, it then
        // stops without reaching the platform.
        LinkHaptics.enabled = false;
        addTearDown(() => LinkHaptics.enabled = true);
        expect(await LinkHaptics.play(pattern), HapticRoute.none);
      },
    );

    test('reads a continuous event with no curve as a constant', () {
      final pattern = Ahap.decode('''
      {
        "Pattern": [
          { "Event": {
              "Time": 0,
              "EventType": "HapticContinuous",
              "EventDuration": 0.5,
              "EventParameters": [
                { "ParameterID": "HapticIntensity", "ParameterValue": 0.6 },
                { "ParameterID": "HapticSharpness", "ParameterValue": 0.4 }
              ] } }
        ]
      }''');

      final event = pattern.events.single as ContinuousEvent;
      expect(event.duration, const Duration(milliseconds: 500));
      expect(event.intensity, const ConstantParam(0.6));
      expect(event.sharpness, const ConstantParam(0.4));
    });

    test(
      'control point times are relative to the curve, as Apple writes them',
      () {
        // Apple's own authored AHAP does exactly this: a curve at Time 1.207
        // carrying control points that start at 0.0. Read as absolute, these
        // points land before the event and collapse to a single value.
        final pattern = Ahap.decode('''
      {
        "Pattern": [
          { "Event": {
              "Time": 2.0,
              "EventType": "HapticContinuous",
              "EventDuration": 1.0,
              "EventParameters": [
                { "ParameterID": "HapticIntensity", "ParameterValue": 1.0 }
              ] } },
          { "ParameterCurve": {
              "ParameterID": "HapticIntensityControl",
              "Time": 2.0,
              "ParameterCurveControlPoints": [
                { "Time": 0.0, "ParameterValue": 0.2 },
                { "Time": 0.5, "ParameterValue": 0.9 },
                { "Time": 1.0, "ParameterValue": 0.0 }
              ] } }
        ]
      }''');

        final event = pattern.events.single as ContinuousEvent;
        final points = event.intensity.toControlPoints();

        expect(points.map((p) => p['time']), [0.0, 0.5, 1.0]);
        expect(points.map((p) => p['value']), [0.2, 0.9, 0.0]);
      },
    );

    test('a curve claimed by an already-running event keeps its offset', () {
      // The curve starts half a second into a two-second rumble, so its
      // points land in the second half of the event rather than across it.
      final pattern = Ahap.decode('''
      {
        "Pattern": [
          { "Event": {
              "Time": 0.0,
              "EventType": "HapticContinuous",
              "EventDuration": 2.0,
              "EventParameters": [
                { "ParameterID": "HapticIntensity", "ParameterValue": 1.0 }
              ] } },
          { "ParameterCurve": {
              "ParameterID": "HapticIntensityControl",
              "Time": 1.0,
              "ParameterCurveControlPoints": [
                { "Time": 0.0, "ParameterValue": 1.0 },
                { "Time": 1.0, "ParameterValue": 0.0 }
              ] } }
        ]
      }''');

      final event = pattern.events.single as ContinuousEvent;
      expect(event.intensity.toControlPoints().map((p) => p['time']), [
        0.5,
        1.0,
      ]);
    });

    test('a curve starting where an event ends is not claimed by it', () {
      // 0.1 + 0.2 is 0.30000000000000004, so a curve at 0.3 sits a hair
      // inside the event by arithmetic. It still starts on the event's end.
      final pattern = Ahap.decode('''
      {
        "Pattern": [
          { "Event": {
              "Time": 0.1,
              "EventType": "HapticContinuous",
              "EventDuration": 0.2,
              "EventParameters": [
                { "ParameterID": "HapticIntensity", "ParameterValue": 0.6 },
                { "ParameterID": "HapticSharpness", "ParameterValue": 0.4 }
              ] } },
          { "ParameterCurve": {
              "ParameterID": "HapticIntensityControl",
              "Time": 0.3,
              "ParameterCurveControlPoints": [
                { "Time": 0.0, "ParameterValue": 0.5 },
                { "Time": 0.3, "ParameterValue": 0.0 }
              ] } },
          { "ParameterCurve": {
              "ParameterID": "HapticSharpnessControl",
              "Time": 0.3,
              "ParameterCurveControlPoints": [
                { "Time": 0.0, "ParameterValue": 0.2 },
                { "Time": 0.3, "ParameterValue": 0.5 }
              ] } }
        ]
      }''');

      final event = pattern.events.single as ContinuousEvent;
      expect(event.intensity, const ConstantParam(0.6));
      expect(event.sharpness, const ConstantParam(0.4));
    });

    test('a curve with no Time starts at zero, not at its first point', () {
      // A missing key takes its default, and Time defaults to 0. Falling
      // back to the first point's time is the absolute reading.
      final pattern = Ahap.decode('''
      {
        "Pattern": [
          { "Event": {
              "Time": 0.0,
              "EventType": "HapticContinuous",
              "EventDuration": 2.0,
              "EventParameters": [
                { "ParameterID": "HapticIntensity", "ParameterValue": 1.0 }
              ] } },
          { "ParameterCurve": {
              "ParameterID": "HapticIntensityControl",
              "ParameterCurveControlPoints": [
                { "Time": 1.0, "ParameterValue": 1.0 },
                { "Time": 2.0, "ParameterValue": 0.0 }
              ] } }
        ]
      }''');

      final event = pattern.events.single as ContinuousEvent;
      expect(event.intensity.toControlPoints().map((p) => p['time']), [
        0.5,
        1.0,
      ]);
    });

    test('numbers written as strings are read, not skipped', () {
      // Exported AHAP in the wild quotes numbers. Casting threw a TypeError,
      // which a caller catching FormatException never saw — and merely not
      // throwing would have dropped the values instead.
      final pattern = Ahap.decode('''
      {
        "Pattern": [
          { "Event": {
              "Time": "0.5",
              "EventType": "HapticContinuous",
              "EventDuration": "1.0",
              "EventParameters": [
                { "ParameterID": "HapticIntensity", "ParameterValue": "1.0" }
              ] } },
          { "ParameterCurve": {
              "ParameterID": "HapticIntensityControl",
              "Time": "0.5",
              "ParameterCurveControlPoints": [
                { "Time": "0.0", "ParameterValue": "0.2" },
                { "Time": "1.0", "ParameterValue": "1.0" }
              ] } }
        ]
      }''');

      final event = pattern.events.single as ContinuousEvent;
      expect(event.delay, const Duration(milliseconds: 500));
      expect(event.duration, const Duration(seconds: 1));
      expect(event.intensity.toControlPoints().map((p) => p['value']), [
        0.2,
        1.0,
      ]);
    });

    test('NaN and the infinities are read as absent, not carried', () {
      // Each of these parses to a double that throws UnsupportedError out of
      // Duration's .round() — invisible to a caller catching
      // FormatException. `1e400` is a legal JSON number literal, so this is
      // not only about quoted values.
      for (final time in ['"NaN"', '"Infinity"', '1e400', '"1e400"']) {
        HapticPattern decode() => Ahap.decode('''
        {
          "Pattern": [
            { "Event": {
                "Time": $time,
                "EventType": "HapticTransient",
                "EventParameters": [
                  { "ParameterID": "HapticIntensity", "ParameterValue": 1.0 }
                ] } }
          ]
        }''');

        expect(decode, returnsNormally, reason: 'Time was $time');
        // Unreadable means absent, so the event lands at AHAP's own default.
        final event = decode().events.single as TransientEvent;
        expect(event.delay, Duration.zero, reason: time);
      }
    });

    test('a continuous event with a non-finite duration is skipped', () {
      final pattern = Ahap.decode('''
      {
        "Pattern": [
          { "Event": {
              "Time": 0,
              "EventType": "HapticContinuous",
              "EventDuration": "Infinity",
              "EventParameters": [
                { "ParameterID": "HapticIntensity", "ParameterValue": 1.0 }
              ] } }
        ]
      }''');

      expect(pattern.events, isEmpty);
    });

    test('a curve whose Time is unreadable starts at zero', () {
      final pattern = Ahap.decode('''
      {
        "Pattern": [
          { "Event": {
              "Time": 0,
              "EventType": "HapticContinuous",
              "EventDuration": 1.0,
              "EventParameters": [
                { "ParameterID": "HapticIntensity", "ParameterValue": 1.0 }
              ] } },
          { "ParameterCurve": {
              "ParameterID": "HapticIntensityControl",
              "Time": "not a number",
              "ParameterCurveControlPoints": [
                { "Time": 0.0, "ParameterValue": 0.2 },
                { "Time": 1.0, "ParameterValue": 1.0 }
              ] } }
        ]
      }''');

      final event = pattern.events.single as ContinuousEvent;
      expect(event.intensity.toControlPoints().map((p) => p['value']), [
        0.2,
        1.0,
      ]);
    });

    test('intensity control multiplies the event intensity', () {
      // Event intensity 0.5, curve peaking at 1.0 -> effective peak 0.5.
      final pattern = Ahap.decode('''
      {
        "Pattern": [
          { "Event": {
              "Time": 0, "EventType": "HapticContinuous", "EventDuration": 1.0,
              "EventParameters": [
                { "ParameterID": "HapticIntensity", "ParameterValue": 0.5 }
              ] } },
          { "ParameterCurve": {
              "ParameterID": "HapticIntensityControl", "Time": 0,
              "ParameterCurveControlPoints": [
                { "Time": 0.0, "ParameterValue": 0.0 },
                { "Time": 1.0, "ParameterValue": 1.0 }
              ] } }
        ]
      }''');

      final event = pattern.events.single as ContinuousEvent;
      expect(event.intensity.toControlPoints().map((p) => p['value']), [
        0.0,
        0.5,
      ]);
    });

    test('sharpness control offsets the event sharpness', () {
      // Event sharpness 0.5 with an offset curve of -0.5 -> 0.5 gives 0.0 -> 1.0.
      final pattern = Ahap.decode('''
      {
        "Pattern": [
          { "Event": {
              "Time": 0, "EventType": "HapticContinuous", "EventDuration": 1.0,
              "EventParameters": [
                { "ParameterID": "HapticSharpness", "ParameterValue": 0.5 }
              ] } },
          { "ParameterCurve": {
              "ParameterID": "HapticSharpnessControl", "Time": 0,
              "ParameterCurveControlPoints": [
                { "Time": 0.0, "ParameterValue": -0.5 },
                { "Time": 1.0, "ParameterValue": 0.5 }
              ] } }
        ]
      }''');

      final event = pattern.events.single as ContinuousEvent;
      expect(event.sharpness.toControlPoints().map((p) => p['value']), [
        0.0,
        1.0,
      ]);
    });

    test('a neutral curve is a reset, and is not claimed by an event', () {
      // How a writer with only pattern-wide parameters undoes an earlier
      // curve. Read as a shape, it would mask the event's own curve.
      final pattern = Ahap.decode('''
      {
        "Pattern": [
          { "Event": {
              "Time": 1.0,
              "EventType": "HapticContinuous",
              "EventDuration": 1.0,
              "EventParameters": [
                { "ParameterID": "HapticIntensity", "ParameterValue": 0.4 }
              ] } },
          { "ParameterCurve": {
              "ParameterID": "HapticIntensityControl",
              "Time": 1.0,
              "ParameterCurveControlPoints": [
                { "Time": 0.0, "ParameterValue": 1.0 },
                { "Time": 1.0, "ParameterValue": 1.0 }
              ] } }
        ]
      }''');

      final event = pattern.events.single as ContinuousEvent;
      expect(
        event.intensity,
        const ConstantParam(0.4),
        reason: 'the event keeps its own intensity',
      );
    });

    group('a rumble takes the whole shape written for it:', () {
      Map<String, Object?> rumble(double time, double duration) => {
        'Event': {
          'Time': time,
          'EventType': 'HapticContinuous',
          'EventDuration': duration,
          'EventParameters': [
            {'ParameterID': 'HapticIntensity', 'ParameterValue': 1.0},
          ],
        },
      };
      Map<String, Object?> curve(double time, List<(double, double)> points) =>
          {
            'ParameterCurve': {
              'ParameterID': 'HapticIntensityControl',
              'Time': time,
              'ParameterCurveControlPoints': [
                for (final (at, value) in points)
                  {'Time': at, 'ParameterValue': value},
              ],
            },
          };
      List<HapticParam> intensities(List<Map<String, Object?>> entries) => [
        for (final event in Ahap.decodeMap({'Pattern': entries}).events)
          (event as ContinuousEvent).intensity,
      ];

      test('curves in a row are joined', () {
        // Keeping only the first left the rumble at full strength for its
        // second half, where the file fades it out.
        expect(
          intensities([
            rumble(0, 2),
            curve(0, [(0, 0), (1, 1)]),
            curve(1, [(0, 1), (1, 0)]),
          ]).single,
          const CurveParam([(0.0, 0.0), (0.5, 1.0), (1.0, 0.0)]),
        );
      });

      test('the order they are written in does not matter', () {
        expect(
          intensities([
            curve(1, [(0, 1), (1, 0)]),
            curve(0, [(0, 0), (1, 1)]),
            rumble(0, 2),
          ]).single,
          const CurveParam([(0.0, 0.0), (0.5, 1.0), (1.0, 0.0)]),
        );
      });

      test('a curve longer than the rumble is cut, not squeezed', () {
        // Halfway through its fade when the rumble ends.
        expect(
          intensities([
            rumble(0, 1),
            curve(0, [(0, 1), (2, 0)]),
          ]).single,
          const CurveParam([(0.0, 1.0), (1.0, 0.5)]),
        );
      });

      test('a curve starting inside it leaves what came before alone', () {
        // Full strength until the curve begins, then straight down to 0.2.
        expect(
          intensities([
            rumble(0, 1),
            curve(0.5, [(0, 0.2), (0.5, 1)]),
          ]).single,
          const CurveParam([(0.475, 1.0), (0.5, 0.2), (1.0, 1.0)]),
        );
      });

      test('a curve cut short by the next one stops there', () {
        // The fade has reached 0.525 at 475 ms, where the jump up begins.
        expect(
          intensities([
            rumble(0, 1),
            curve(0, [(0, 1), (1, 0)]),
            curve(0.5, [(0, 1), (0.5, 1)]),
          ]).single,
          const CurveParam([
            (0.0, 1.0),
            (0.475, 0.525),
            (0.5, 1.0),
            (1.0, 1.0),
          ]),
          reason: 'a flat second curve resets the first, it is not ignored',
        );
      });

      test('a curve starting where another rumble does stays with it', () {
        expect(
          intensities([
            rumble(0, 1),
            rumble(0.5, 1),
            curve(0.5, [(0, 1), (1, 0)]),
          ]),
          const [
            ConstantParam(1),
            CurveParam([(0.0, 1.0), (1.0, 0.0)]),
          ],
        );
      });

      test('a rumble with no length takes no curve from another', () {
        expect(
          intensities([
            rumble(0, 1),
            rumble(0.5, 0),
            curve(0.5, [(0, 1), (0.5, 0)]),
          ]).single,
          const CurveParam([(0.5, 1.0), (1.0, 0.0)]),
        );
      });

      test('a rumble starts at the level an earlier curve left', () {
        // One steady 0.3 over two rumbles. Only the last curve starts during
        // the second, which used to play at full strength until it did.
        expect(
          intensities([
            rumble(0, 1),
            rumble(1, 1),
            curve(0, [(0, 0.3)]),
            curve(0.8, [(0, 0.3)]),
            curve(1.4, [(0, 0.3)]),
          ]),
          const [ConstantParam(0.3), ConstantParam(0.3)],
        );
      });

      test('one curve runs on across several rumbles', () {
        expect(
          intensities([
            rumble(0, 1),
            rumble(1.5, 0.5),
            curve(0, [(0, 1), (2, 0.2)]),
          ]),
          const [
            CurveParam([(0.0, 1.0), (1.0, 0.6)]),
            CurveParam([(0.0, 0.4), (1.0, 0.2)]),
          ],
        );
      });

      test('a finished fade silences a rumble after a gap too', () {
        // An iPhone 17 Pro plays this as one fading buzz, as it does without
        // the gap: the level stays at zero until something changes it.
        expect(
          intensities([
            rumble(0, 0.3),
            curve(0, [(0, 1), (0.25, 0)]),
            rumble(0.4, 0.3),
          ]),
          const [
            CurveParam([(0.0, 1.0), (0.833333, 0.0)]),
            ConstantParam(0),
          ],
        );
      });

      test('a standalone parameter sets the level like a curve', () {
        Map<String, Object?> parameter(double time, double value) => {
          'Parameter': {
            'ParameterID': 'HapticIntensityControl',
            'Time': time,
            'ParameterValue': value,
          },
        };

        expect(
          intensities([
            rumble(0, 1),
            rumble(1, 1),
            rumble(2, 1),
            curve(0, [(0, 0.3)]),
            parameter(1, 1),
            parameter(2.5, 0.5),
          ]),
          const [
            ConstantParam(0.3),
            ConstantParam(1),
            CurveParam([(0.0, 1.0), (0.475, 1.0), (0.5, 0.5)]),
          ],
          reason: 'the reset at 1 s ends the curve, for the third rumble too',
        );
      });

      test('a reset where another rumble starts still counts', () {
        const reset = {
          'Parameter': {
            'ParameterID': 'HapticIntensityControl',
            'Time': 0.5,
            'ParameterValue': 1.0,
          },
        };
        final fade = curve(0.1, [(0, 1), (0.1, 0)]);

        expect(
          intensities([fade, reset, rumble(0.5, 1), rumble(0.7, 0.2)]),
          const [ConstantParam(1), ConstantParam(1)],
          reason: 'the second starts while the first plays',
        );
        expect(
          intensities([rumble(0, 1), fade, reset, rumble(0.5, 0.2)]),
          const [
            CurveParam([(0.1, 1.0), (0.2, 0.0), (0.475, 0.0), (0.5, 1.0)]),
            ConstantParam(1),
          ],
          reason: 'the first plays on through the reset',
        );
      });

      test('a reset on the same instant does not hide the curve', () {
        expect(
          intensities([
            rumble(0, 1),
            curve(0, [(0, 1), (1, 1)]),
            curve(0, [(0, 1), (1, 0)]),
          ]).single,
          const CurveParam([(0.0, 1.0), (1.0, 0.0)]),
        );
      });

      test('what it reads passes the checks a pattern gets', () async {
        final pattern = Ahap.decodeMap({
          'Pattern': [
            rumble(0, 1),
            curve(0.01, [(0, 0.2), (0.3, 1)]),
            curve(0.5, [(0, 0.1), (3, 1)]),
          ],
        });
        LinkHapticsPlatform.instance = FakeHapticsPlatform();
        addTearDown(LinkHapticsPlatform.reset);

        expect(await LinkHaptics.play(pattern), HapticRoute.pattern);
      });
    });

    group('a tap takes the level its controls have at that moment:', () {
      Map<String, Object?> tap(double time) => {
        'Event': {
          'Time': time,
          'EventType': 'HapticTransient',
          'EventParameters': [
            {'ParameterID': 'HapticIntensity', 'ParameterValue': 0.8},
            {'ParameterID': 'HapticSharpness', 'ParameterValue': 0.3},
          ],
        },
      };
      Map<String, Object?> curve(String id, List<(double, double)> points) => {
        'ParameterCurve': {
          'ParameterID': id,
          'Time': 0.1,
          'ParameterCurveControlPoints': [
            for (final (at, value) in points)
              {'Time': at, 'ParameterValue': value},
          ],
        },
      };
      final fade = curve('HapticIntensityControl', [(0, 1), (0.4, 0)]);
      List<(double, double)> taps(List<Map<String, Object?>> entries) => [
        for (final event in Ahap.decodeMap({'Pattern': entries}).events)
          if (event is TransientEvent) (event.intensity, event.sharpness),
      ];

      test('during a fade', () {
        expect(taps([fade, tap(0), tap(0.1), tap(0.2), tap(0.4)]), [
          (0.8, 0.3),
          (0.8, 0.3),
          (0.6, 0.3),
          (0.2, 0.3),
        ], reason: 'full until the fade begins, then weaker and weaker');
      });

      test('after a fade to zero', () {
        expect(taps([fade, tap(0.5), tap(2)]), [(0.0, 0.3), (0.0, 0.3)]);
      });

      test('after a reset', () {
        const reset = {
          'Parameter': {
            'ParameterID': 'HapticIntensityControl',
            'Time': 0.6,
            'ParameterValue': 1.0,
          },
        };
        const rumble = {
          'Event': {
            'Time': 0.6,
            'EventType': 'HapticContinuous',
            'EventDuration': 0.5,
          },
        };

        expect(taps([fade, reset, tap(0.5), tap(0.6), tap(0.8)]), [
          (0.0, 0.3),
          (0.8, 0.3),
          (0.8, 0.3),
        ]);
        expect(taps([fade, reset, rumble, tap(0.6), tap(0.8)]), [
          (0.8, 0.3),
          (0.8, 0.3),
        ], reason: 'a reset written where a rumble starts is still a reset');
      });

      test('from the last curve to begin, never an older one', () {
        // Nothing puts the control back where the second rumble ends, so this
        // is not a file encode wrote and the tap follows the rumble's curve.
        // It used to skip that curve and fall back to the finished fade.
        expect(
          Ahap.decode('''
          {
            "Pattern": [
              { "Event": { "Time": 0, "EventType": "HapticContinuous",
                  "EventDuration": 0.5 } },
              { "ParameterCurve": {
                  "ParameterID": "HapticIntensityControl", "Time": 0,
                  "ParameterCurveControlPoints": [
                    { "Time": 0, "ParameterValue": 1.0 },
                    { "Time": 0.25, "ParameterValue": 0.5 } ] } },
              { "ParameterCurve": {
                  "ParameterID": "HapticIntensityControl", "Time": 0.25,
                  "ParameterCurveControlPoints": [
                    { "Time": 0, "ParameterValue": 0.5 },
                    { "Time": 0.25, "ParameterValue": 0.0 } ] } },
              { "Event": { "Time": 1, "EventType": "HapticContinuous",
                  "EventDuration": 1 } },
              { "ParameterCurve": {
                  "ParameterID": "HapticIntensityControl", "Time": 1,
                  "ParameterCurveControlPoints": [
                    { "Time": 0, "ParameterValue": 1.0 },
                    { "Time": 1, "ParameterValue": 0.5 } ] } },
              { "Event": { "Time": 1.5, "EventType": "HapticTransient",
                  "EventParameters": [
                    { "ParameterID": "HapticIntensity",
                      "ParameterValue": 1.0 } ] } }
            ]
          }''').events.last,
          const TransientEvent(
            intensity: 0.75,
            sharpness: 0.5,
            delay: Duration(milliseconds: 1500),
          ),
        );
      });

      test('under a sharpness curve', () {
        expect(
          taps([
            curve('HapticSharpnessControl', [(0, 0), (0.4, 0.4), (0.8, -0.4)]),
            tap(0.3),
            tap(0.5),
            tap(0.9),
          ]),
          [(0.8, 0.5), (0.8, 0.7), (0.8, 0.0)],
          reason: 'shifted, and never below zero',
        );
      });
    });

    test('an entry can hold an event and its curve together', () {
      final pattern = Ahap.decode('''
      {
        "Pattern": [
          { "Event": {
              "Time": 0,
              "EventType": "HapticContinuous",
              "EventDuration": 0.4,
              "EventParameters": [
                { "ParameterID": "HapticIntensity", "ParameterValue": 0.5 }
              ] },
            "ParameterCurve": {
              "ParameterID": "HapticIntensityControl",
              "Time": 0,
              "ParameterCurveControlPoints": [
                { "Time": 0, "ParameterValue": 1.0 },
                { "Time": 0.4, "ParameterValue": 0.0 }
              ] } }
        ]
      }''');

      expect(
        (pattern.events.single as ContinuousEvent).intensity,
        const CurveParam([(0.0, 0.5), (1.0, 0.0)]),
      );
    });

    test('audio events and standalone parameters are dropped', () {
      final pattern = Ahap.decode('''
      {
        "Pattern": [
          { "Event": { "Time": 0, "EventType": "AudioContinuous", "EventDuration": 1.0 } },
          { "Parameter": { "ParameterID": "HapticIntensityControl", "Time": 0, "ParameterValue": 0.5 } },
          { "Event": { "Time": 0, "EventType": "HapticTransient",
              "EventParameters": [ { "ParameterID": "HapticIntensity", "ParameterValue": 1.0 } ] } }
        ]
      }''');

      expect(pattern.events, hasLength(1));
      expect(pattern.events.single, isA<TransientEvent>());
    });

    test('a continuous event with no duration is skipped', () {
      final pattern = Ahap.decode(
        '{"Pattern": [{"Event": {"Time": 0, "EventType": "HapticContinuous"}}]}',
      );
      expect(pattern.events, isEmpty);
    });

    test('rejects documents that are not AHAP', () {
      expect(() => Ahap.decode('not json'), throwsFormatException);
      expect(() => Ahap.decode('[1,2,3]'), throwsFormatException);
      expect(() => Ahap.decode('{"Version": 1}'), throwsFormatException);
    });
  });

  group('Ahap.encode', () {
    test('leaves out a rumble with an empty curve, as both platforms do', () {
      final json = Ahap.encodeMap(
        HapticPattern([
          const ContinuousEvent.curved(
            intensity: CurveParam([]),
            duration: Duration(milliseconds: 100),
          ),
          const TransientEvent(intensity: 1),
        ]),
      );

      final entries = (json['Pattern'] as List).cast<Map>();
      expect(entries, hasLength(1));
      expect((entries.single['Event'] as Map)['EventType'], 'HapticTransient');
    });

    test('leaves out a rumble with no length, as both platforms do', () {
      // Its curve would outlast it, and silence the tap.
      const tap = TransientEvent(
        intensity: 1,
        delay: Duration(milliseconds: 300),
      );
      final json = Ahap.encodeMap(
        const HapticPattern([
          ContinuousEvent.curved(
            intensity: HapticParam.fadeOut,
            duration: Duration.zero,
          ),
          tap,
        ]),
      );

      expect(json['Pattern'], hasLength(1));
      expect(Ahap.decodeMap(json).events, [tap]);
    });

    test('writes a transient event', () {
      final json = Ahap.encodeMap(
        const HapticPattern([
          TransientEvent(
            intensity: 0.8,
            sharpness: 0.3,
            delay: Duration(milliseconds: 250),
          ),
        ]),
      );

      final event = (json['Pattern'] as List).single as Map;
      expect(json['Version'], 1);
      expect((event['Event'] as Map)['Time'], 0.25);
      expect((event['Event'] as Map)['EventType'], 'HapticTransient');
    });

    test('a curved event gets neutral event parameters plus curves', () {
      final json = Ahap.encodeMap(HapticPatterns.explosion);
      final entries = (json['Pattern'] as List).cast<Map>();

      final event = entries.first['Event'] as Map;
      final parameters = (event['EventParameters'] as List).cast<Map>();
      final intensity = parameters.firstWhere(
        (p) => p['ParameterID'] == 'HapticIntensity',
      )['ParameterValue'];

      // Intensity control multiplies, so the event parameter must be 1.0 or
      // the curve would be applied twice.
      expect(intensity, 1.0);
      expect(entries.any((e) => e.containsKey('ParameterCurve')), isTrue);
    });

    test('a constant parameter is written on the event, with no curve', () {
      final json = Ahap.encodeMap(
        HapticPattern([
          ContinuousEvent(
            intensity: 0.6,
            sharpness: 0.4,
            duration: const Duration(milliseconds: 200),
          ),
        ]),
      );

      final entries = (json['Pattern'] as List).cast<Map>();
      expect(entries, hasLength(1));
      expect(entries.single.containsKey('ParameterCurve'), isFalse);

      final parameters =
          ((entries.single['Event'] as Map)['EventParameters'] as List)
              .cast<Map>();
      expect(
        parameters.firstWhere(
          (p) => p['ParameterID'] == 'HapticIntensity',
        )['ParameterValue'],
        0.6,
      );
    });

    test('curve control point times are relative to the curve', () {
      final json = Ahap.encodeMap(
        HapticPattern([
          ContinuousEvent.curved(
            intensity: HapticParam.fadeOut,
            duration: const Duration(seconds: 1),
            delay: const Duration(seconds: 2),
          ),
        ]),
      );

      final curve =
          (json['Pattern'] as List).cast<Map>().firstWhere(
                (e) => e.containsKey('ParameterCurve'),
              )['ParameterCurve']
              as Map;

      // The curve sits at 2.0s; its points run 0.0 -> 1.0 from there, not
      // 2.0 -> 3.0. Writing them absolute double-offsets the curve in any
      // Core Haptics player.
      expect(curve['Time'], 2.0);
      expect(
        (curve['ParameterCurveControlPoints'] as List).cast<Map>().map(
          (p) => p['Time'],
        ),
        [0.0, 1.0],
      );
    });

    test('holds a late curve at its first value from the event start', () {
      // Without the hold, Core Haptics plays the neutral control — full
      // strength — until the curve's first point at 0.5.
      final json = Ahap.encodeMap(
        const HapticPattern([
          ContinuousEvent.curved(
            intensity: CurveParam([(0.5, 0.2), (1.0, 0.8)]),
            duration: Duration(seconds: 1),
          ),
        ]),
      );

      final curve = (json['Pattern'] as List).cast<Map>().singleWhere(
        (e) => e.containsKey('ParameterCurve'),
      )['ParameterCurve'];
      final points = ((curve as Map)['ParameterCurveControlPoints'] as List)
          .cast<Map>()
          .map((p) => (p['Time'], p['ParameterValue']))
          .toList();

      expect(points, [(0.0, 0.2), (0.5, 0.2), (1.0, 0.8)]);
    });

    test('refuses a curve Core Haptics would silently truncate', () {
      final tooMany = CurveParam([
        for (var i = 0; i <= Ahap.maxControlPoints; i++)
          (i / Ahap.maxControlPoints, i.isEven ? 0.2 : 0.9),
      ]);

      expect(
        () => Ahap.encodeMap(
          HapticPattern([
            ContinuousEvent.curved(
              intensity: tooMany,
              duration: const Duration(seconds: 1),
            ),
          ]),
        ),
        throwsStateError,
      );
    });

    test('a curved rumble is followed by a reset to neutral', () {
      final json = Ahap.encodeMap(
        HapticPattern([
          ContinuousEvent.curved(
            intensity: HapticParam.fadeOut,
            sharpness: HapticParam.rampUp,
            duration: const Duration(milliseconds: 400),
          ),
          const TransientEvent(
            intensity: 1,
            sharpness: 1,
            delay: Duration(milliseconds: 600),
          ),
        ]),
      );

      final resets = (json['Pattern'] as List)
          .cast<Map>()
          .where((e) => e.containsKey('Parameter'))
          .map((e) => e['Parameter'] as Map)
          .toList();

      // Without these the tap at 600ms would play at the curve's last
      // value, which fadeOut leaves at zero: silent.
      expect(resets, hasLength(2));
      expect(
        resets.map((r) => (r['ParameterID'], r['ParameterValue'], r['Time'])),
        containsAll([
          ('HapticIntensityControl', 1.0, 0.4),
          ('HapticSharpnessControl', 0.0, 0.4),
        ]),
      );
    });

    test('no reset where another curve starts at that instant', () {
      // Back-to-back rumbles: the second curve takes over exactly where the
      // first ends, and two parameter writes at one moment have no defined
      // winner.
      final json = Ahap.encodeMap(
        HapticPattern([
          ContinuousEvent.curved(
            intensity: HapticParam.fadeOut,
            duration: const Duration(milliseconds: 400),
          ),
          ContinuousEvent.curved(
            intensity: HapticParam.fadeIn,
            duration: const Duration(milliseconds: 400),
            delay: const Duration(milliseconds: 400),
          ),
        ]),
      );

      final resets = (json['Pattern'] as List)
          .cast<Map>()
          .where((e) => e.containsKey('Parameter'))
          .map((e) => e['Parameter'] as Map)
          .toList();

      expect(resets, hasLength(1), reason: 'only the last one needs it');
      expect(resets.single['Time'], 0.8);
    });

    test('no reset while another curve is still running', () {
      // The first rumble ends halfway through the second. A reset there
      // would cut straight through the second rumble's curve, which is the
      // leak it was meant to prevent, pointed the other way.
      final json = Ahap.encodeMap(
        HapticPattern([
          ContinuousEvent.curved(
            intensity: HapticParam.fadeOut,
            duration: const Duration(milliseconds: 400),
          ),
          ContinuousEvent.curved(
            intensity: HapticParam.fadeIn,
            duration: const Duration(milliseconds: 400),
            delay: const Duration(milliseconds: 200),
          ),
        ]),
      );

      final resets = (json['Pattern'] as List)
          .cast<Map>()
          .where((e) => e.containsKey('Parameter'))
          .map((e) => e['Parameter'] as Map)
          .toList();

      expect(resets, hasLength(1), reason: 'only after the last curve ends');
      expect(resets.single['Time'], 0.6);
    });

    test('produces parseable JSON', () {
      final source = Ahap.encode(
        HapticPatterns.success,
        metadata: {'Project': 'demo'},
      );
      final decoded = jsonDecode(source) as Map<String, Object?>;

      expect(decoded['Metadata'], {'Project': 'demo'});
      expect(decoded['Pattern'], isA<List>());
    });
  });

  group('round trip', () {
    /// Compares patterns by what actually reaches the platform, since a
    /// decoded curve is a CurveParam even where the original was a LinearParam.
    void expectSameShape(HapticPattern actual, HapticPattern expected) {
      expect(actual.events.length, expected.events.length);
      for (var i = 0; i < expected.events.length; i++) {
        expect(
          actual.events[i].toMap(),
          expected.events[i].toMap(),
          reason: 'event $i',
        );
      }
    }

    for (final entry in <String, HapticPattern>{
      'success': HapticPatterns.success,
      'heartbeat': HapticPatterns.heartbeat,
      'explosion': HapticPatterns.explosion,
      'engineRev': HapticPatterns.engineRev,
      'pulseWave': HapticPatterns.pulseWave,
      'chargeUp': HapticPatterns.chargeUp,
      'impactDecay': HapticPatterns.impactDecay,
    }.entries) {
      test('${entry.key} survives encode then decode', () {
        expectSameShape(Ahap.decode(Ahap.encode(entry.value)), entry.value);
      });
    }

    test('a composed pattern survives', () {
      final pattern = HapticPatterns.success
          .then(HapticPatterns.explosion)
          .repeat(2, gap: const Duration(milliseconds: 100));

      expectSameShape(Ahap.decode(Ahap.encode(pattern)), pattern);
    });

    test('a flat rumble under a curved one stays flat', () {
      const pattern = HapticPattern([
        ContinuousEvent.curved(
          intensity: ConstantParam(0.6),
          duration: Duration(milliseconds: 400),
        ),
        ContinuousEvent.curved(
          intensity: HapticParam.fadeOut,
          duration: Duration(milliseconds: 400),
          delay: Duration(milliseconds: 200),
        ),
      ]);

      expectSameShape(Ahap.decode(Ahap.encode(pattern)), pattern);
    });

    test('a flat rumble starting during a curved one stays flat', () {
      // The curve in force belongs to a rumble that is still playing.
      const pattern = HapticPattern([
        ContinuousEvent.curved(
          intensity: HapticParam.fadeOut,
          duration: Duration(milliseconds: 1000),
        ),
        ContinuousEvent.curved(
          intensity: HapticParam.fadeIn,
          duration: Duration(milliseconds: 200),
          delay: Duration(milliseconds: 200),
        ),
        ContinuousEvent.curved(
          intensity: ConstantParam(0.6),
          duration: Duration(milliseconds: 100),
          delay: Duration(milliseconds: 500),
        ),
      ]);

      expectSameShape(Ahap.decode(Ahap.encode(pattern)), pattern);
    });

    test('a tap during two curved rumbles that overlap survives', () {
      // No reset is written where the first ends, as the second plays on.
      const pattern = HapticPattern([
        ContinuousEvent.curved(
          intensity: HapticParam.fadeOut,
          duration: Duration(milliseconds: 400),
        ),
        TransientEvent(intensity: 0.9, delay: Duration(milliseconds: 100)),
        ContinuousEvent.curved(
          intensity: HapticParam.fadeIn,
          duration: Duration(milliseconds: 600),
          delay: Duration(milliseconds: 200),
        ),
        TransientEvent(intensity: 0.9, delay: Duration(milliseconds: 300)),
      ]);

      expectSameShape(Ahap.decode(Ahap.encode(pattern)), pattern);
    });

    test('a curve that rounds to neutral is not taken for a reset', () {
      // It is the second rumble's own, so it must not end the first's fade,
      // and it is why no reset is written where the first ends.
      const events = <HapticEvent>[
        ContinuousEvent.curved(
          intensity: HapticParam.fadeOut,
          duration: Duration(milliseconds: 400),
        ),
        TransientEvent(intensity: 0.9, delay: Duration(milliseconds: 50)),
        ContinuousEvent.curved(
          intensity: HapticParam.linear(from: 1, to: 0.99999999),
          duration: Duration(milliseconds: 500),
          delay: Duration(milliseconds: 100),
        ),
      ];

      final decoded = Ahap.decode(Ahap.encode(const HapticPattern(events)));

      expectSameShape(
        HapticPattern(decoded.events.sublist(0, 2)),
        HapticPattern(events.sublist(0, 2)),
      );
    });

    // The fade leaves the control at zero, which must not reach the tap.
    for (final (place, gap) in const [
      ('right at its end', Duration.zero),
      ('after a gap', Duration(milliseconds: 300)),
    ]) {
      test('a rumble that fades to zero leaves a tap $place alone', () {
        final pattern =
            (HapticPatternBuilder()
                  ..rumbleCurved(
                    duration: const Duration(milliseconds: 200),
                    intensity: HapticParam.fadeOut,
                  )
                  ..wait(gap)
                  ..tap(intensity: 1, sharpness: 0.8))
                .build();

        final decoded = Ahap.decode(Ahap.encode(pattern));

        expectSameShape(decoded, pattern);
        expect(
          decoded.events.last,
          TransientEvent(
            intensity: 1,
            sharpness: 0.8,
            delay: const Duration(milliseconds: 200) + gap,
          ),
        );
      });
    }

    test('a tap at the start of a rumble that fades in survives', () {
      const pattern = HapticPattern([
        TransientEvent(
          intensity: 0.9,
          sharpness: 0.8,
          delay: Duration(milliseconds: 100),
        ),
        ContinuousEvent.curved(
          intensity: HapticParam.fadeIn,
          duration: Duration(milliseconds: 400),
          delay: Duration(milliseconds: 100),
        ),
      ]);

      expectSameShape(Ahap.decode(Ahap.encode(pattern)), pattern);
    });

    test('a tap during a curved rumble survives', () {
      const pattern = HapticPattern([
        ContinuousEvent.curved(
          intensity: HapticParam.fadeOut,
          sharpness: HapticParam.linear(from: 0.2, to: 0.9),
          duration: Duration(milliseconds: 400),
        ),
        TransientEvent(
          intensity: 0.9,
          sharpness: 0.8,
          delay: Duration(milliseconds: 300),
        ),
      ]);

      expectSameShape(Ahap.decode(Ahap.encode(pattern)), pattern);
    });

    // Each pair touches: the second rumble starts on the instant the first
    // ends, so the second's curve starts there too. The first must not take
    // it — it has already finished by then.
    const fade = HapticParam.linear(from: 0.5, to: 0);
    const rise = HapticParam.linear(from: 0.2, to: 0.9);
    for (final entry in <String, HapticPattern>{
      'flat then curved intensity':
          (HapticPatternBuilder()
                ..rumble(
                  duration: const Duration(milliseconds: 200),
                  intensity: 0.6,
                  sharpness: 0.4,
                )
                ..rumbleCurved(
                  duration: const Duration(milliseconds: 300),
                  intensity: fade,
                  sharpness: const HapticParam.constant(0.4),
                ))
              .build(),
      'flat then curved sharpness':
          (HapticPatternBuilder()
                ..rumble(
                  duration: const Duration(milliseconds: 200),
                  intensity: 0.6,
                  sharpness: 0.4,
                )
                ..rumbleCurved(
                  duration: const Duration(milliseconds: 300),
                  intensity: const HapticParam.constant(0.6),
                  sharpness: rise,
                ))
              .build(),
      'curved then curved intensity':
          (HapticPatternBuilder()
                ..rumbleCurved(
                  duration: const Duration(milliseconds: 200),
                  intensity: rise,
                  sharpness: const HapticParam.constant(0.4),
                )
                ..rumbleCurved(
                  duration: const Duration(milliseconds: 300),
                  intensity: fade,
                  sharpness: const HapticParam.constant(0.4),
                ))
              .build(),
      'curved then curved sharpness':
          (HapticPatternBuilder()
                ..rumbleCurved(
                  duration: const Duration(milliseconds: 200),
                  intensity: const HapticParam.constant(0.6),
                  sharpness: rise,
                )
                ..rumbleCurved(
                  duration: const Duration(milliseconds: 300),
                  intensity: const HapticParam.constant(0.6),
                  sharpness: fade,
                ))
              .build(),
      // The first rumble's neutral reset lands where the second starts.
      'curved then flat':
          (HapticPatternBuilder()
                ..rumbleCurved(
                  duration: const Duration(milliseconds: 200),
                  intensity: fade,
                  sharpness: rise,
                )
                ..rumble(
                  duration: const Duration(milliseconds: 300),
                  intensity: 0.6,
                  sharpness: 0.4,
                ))
              .build(),
    }.entries) {
      test('back-to-back rumbles keep their own curves: ${entry.key}', () {
        expectSameShape(Ahap.decode(Ahap.encode(entry.value)), entry.value);
      });
    }
  });
}
