import 'package:clock/clock.dart';
import 'package:flutter/foundation.dart';
import 'package:link_haptics/link_haptics.dart';
import 'package:link_haptics/testing.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  late FakeHapticsPlatform haptics;

  void install(FakeHapticsPlatform fake) {
    haptics = fake;
    LinkHapticsPlatform.instance = fake;
  }

  setUp(() {
    install(FakeHapticsPlatform());
    // Unit tests report defaultTargetPlatform as android, so AndroidHaptic
    // values are on-platform here and IOSHaptic values are not.
    LinkHaptics.onFailure = HapticFailureMode.silent;
  });

  tearDown(() {
    LinkHaptics.enabled = true;
    LinkHaptics.onFailure = HapticFailureMode.silent;
    LinkHaptics.onFailureReport = null;
    LinkHaptics.debugResetSupportCache();
    LinkHaptics.debugResetFailureLog();
    LinkHapticsPlatform.reset();
  });

  group('play', () {
    test('renders a pattern and says so', () async {
      expect(
        await LinkHaptics.play(HapticPatterns.success),
        HapticRoute.pattern,
      );
      expect(haptics.played, [HapticPatterns.success]);
    });

    test('an empty pattern never reaches the platform', () async {
      expect(await LinkHaptics.play(HapticPattern.empty), HapticRoute.none);
      expect(haptics.played, isEmpty);
    });

    test('a pattern scaled to nothing is silent, and not a failure', () async {
      // Android's composition primitives have no silent setting, so a tap at
      // zero was sent on and felt.
      final failures = <HapticFailure>[];
      LinkHaptics.onFailureReport = failures.add;

      for (final pattern in [
        HapticPatterns.success.scaled(0),
        HapticPatterns.explosion.scaled(0),
        HapticPatterns.impactDecay.scaled(0),
      ]) {
        expect(await LinkHaptics.play(pattern), HapticRoute.none);

        final handle = LinkHaptics.register(pattern);
        await handle.ready;
        expect(await handle.play(), HapticRoute.none);
      }

      expect(haptics.played, isEmpty);
      expect(haptics.registrations, isEmpty);
      expect(failures, isEmpty);
    });

    test('one event above zero is enough to play', () async {
      final pattern = HapticPatterns.heavyTap.scaled(0) | HapticPatterns.buzz;

      expect(await LinkHaptics.play(pattern), HapticRoute.pattern);
      expect(haptics.played, [pattern]);
    });
  });

  group('playSystem', () {
    test('plays a value belonging to this platform', () async {
      expect(
        await LinkHaptics.playSystem(AndroidHaptic.toggleOn),
        HapticRoute.system,
      );
      expect(haptics.systemHaptics, [AndroidHaptic.toggleOn]);
    });

    test('never reaches the platform with another platform\'s value', () async {
      expect(
        await LinkHaptics.playSystem(IOSHaptic.impactRigid),
        HapticRoute.none,
      );
      expect(haptics.systemHaptics, isEmpty);
    });

    test('never falls back to a pattern', () async {
      install(FakeHapticsPlatform(playsSystemHaptics: false));

      expect(
        await LinkHaptics.playSystem(AndroidHaptic.confirm),
        HapticRoute.none,
      );
      expect(haptics.systemHaptics, [AndroidHaptic.confirm]);
      expect(haptics.played, isEmpty, reason: 'playSystem has no recovery');
    });

    test('does not ask the device to be second-guessed', () async {
      // The vendor implements these constants for this hardware. playSystem
      // was asked for this exact one, so it hands the request over rather
      // than refusing it on a heuristic.
      await LinkHaptics.playSystem(AndroidHaptic.clockTick);

      expect(haptics.requiredPerceptible, [false]);
    });

    test('every value carries its platform and minimum version', () {
      for (final haptic in AndroidHaptic.values) {
        expect(haptic.platform, TargetPlatform.android);
        expect(haptic.minimumVersion, greaterThan(0));
      }
      for (final haptic in IOSHaptic.values) {
        expect(haptic.platform, TargetPlatform.iOS);
        expect(haptic.minimumVersion, greaterThan(0));
      }
      expect(AndroidHaptic.values, hasLength(20));
      expect(IOSHaptic.values, hasLength(9));
    });

    test('NO_HAPTICS is not among them', () {
      expect(
        AndroidHaptic.values.map((h) => h.name),
        isNot(anyElement(contains('noHaptics'))),
      );
    });
  });

  group('perform', () {
    const saved = HapticIntent(
      ios: HapticArm.native(IOSHaptic.notificationSuccess),
      android: HapticArm.native(AndroidHaptic.confirm),
      pattern: HapticPatterns.success,
    );

    test('takes the native route when the device can', () async {
      expect(await LinkHaptics.perform(saved), HapticRoute.system);
      expect(haptics.systemHaptics, [AndroidHaptic.confirm]);
      expect(haptics.played, isEmpty);
    });

    test('does ask the device to be second-guessed', () async {
      // Unlike playSystem: this verb carries a pattern it knows works, so a
      // route that might be accepted without being felt is not good enough.
      await LinkHaptics.perform(saved);

      expect(haptics.requiredPerceptible, [true]);
    });

    test('recovers with the pattern when it cannot', () async {
      install(FakeHapticsPlatform(playsSystemHaptics: false));

      expect(await LinkHaptics.perform(saved), HapticRoute.pattern);
      expect(haptics.systemHaptics, [AndroidHaptic.confirm]);
      expect(haptics.lastPlayed, HapticPatterns.success);
    });

    test('a silent arm plays nothing, and never the pattern', () async {
      const silentHere = HapticIntent(
        ios: HapticArm.native(IOSHaptic.notificationWarning),
        android: HapticArm.silent(),
        pattern: HapticPatterns.warning,
      );

      expect(await LinkHaptics.perform(silentHere), HapticRoute.none);
      expect(haptics.systemHaptics, isEmpty, reason: 'nothing was asked for');
      expect(haptics.played, isEmpty, reason: 'silence is not a fallback');
    });

    test(
      'a pattern arm plays the pattern without asking the platform',
      () async {
        const patternHere = HapticIntent(
          ios: HapticArm.native(IOSHaptic.notificationWarning),
          android: HapticArm.pattern(),
          pattern: HapticPatterns.warning,
        );

        expect(await LinkHaptics.perform(patternHere), HapticRoute.pattern);
        expect(haptics.systemHaptics, isEmpty, reason: 'chosen, not recovered');
        expect(haptics.lastPlayed, HapticPatterns.warning);
      },
    );

    test(
      'a chosen pattern and a recovered one differ in the intent only',
      () async {
        install(FakeHapticsPlatform(playsSystemHaptics: false));

        const chosen = HapticIntent(
          ios: HapticArm.pattern(),
          android: HapticArm.pattern(),
          pattern: HapticPatterns.warning,
        );
        const recovered = HapticIntent(
          ios: HapticArm.native(IOSHaptic.notificationWarning),
          android: HapticArm.native(AndroidHaptic.confirm),
          pattern: HapticPatterns.warning,
        );

        expect(await LinkHaptics.perform(chosen), HapticRoute.pattern);
        expect(haptics.systemHaptics, isEmpty);

        expect(await LinkHaptics.perform(recovered), HapticRoute.pattern);
        expect(haptics.systemHaptics, [
          AndroidHaptic.confirm,
        ], reason: 'the recovery asked first');
      },
    );

    group('on a platform with no implementation', () {
      const intent = HapticIntent(
        ios: HapticArm.native(IOSHaptic.selection),
        android: HapticArm.pattern(),
        pattern: HapticPatterns.success,
      );

      setUp(() => debugDefaultTargetPlatformOverride = TargetPlatform.macOS);
      tearDown(() => debugDefaultTargetPlatformOverride = null);

      test('plays nothing and reports it, as play does', () async {
        final failures = <HapticFailure>[];
        LinkHaptics.onFailureReport = failures.add;

        expect(await LinkHaptics.perform(intent), HapticRoute.none);

        expect(failures.single.reason, contains('no haptics implementation'));
        expect(failures.single.pattern, HapticPatterns.success);
        expect(haptics.played, isEmpty);
        expect(haptics.intents, [intent]);
      });

      test('reports two intents that share a pattern separately', () async {
        const other = HapticIntent(
          ios: HapticArm.native(IOSHaptic.notificationSuccess),
          android: HapticArm.pattern(),
          pattern: HapticPatterns.success,
        );
        final failures = <HapticFailure>[];
        LinkHaptics.onFailureReport = failures.add;

        for (final asked in [intent, other, intent]) {
          await LinkHaptics.perform(asked);
        }

        expect(failures.map((f) => f.request), [
          'perform($intent)',
          'perform($other)',
        ]);
      });

      test('throws where failures are thrown', () async {
        LinkHaptics.onFailure = HapticFailureMode.throwException;

        await expectLater(
          LinkHaptics.perform(intent),
          throwsA(isA<HapticFailure>()),
        );
      });

      test('says nothing while haptics are switched off', () async {
        LinkHaptics.enabled = false;
        LinkHaptics.onFailure = HapticFailureMode.throwException;

        expect(await LinkHaptics.perform(intent), HapticRoute.none);
      });
    });

    test('armFor picks the arm for the platform', () {
      expect(
        saved.armFor(TargetPlatform.android),
        const HapticArm<AndroidHaptic>.native(AndroidHaptic.confirm),
      );
      expect(
        saved.armFor(TargetPlatform.iOS),
        const HapticArm<IOSHaptic>.native(IOSHaptic.notificationSuccess),
      );
      expect(saved.armFor(TargetPlatform.macOS), isNull);
    });
  });

  group("the user's Touch feedback switch", () {
    const saved = HapticIntent(
      ios: HapticArm.native(IOSHaptic.notificationSuccess),
      android: HapticArm.native(AndroidHaptic.confirm),
      pattern: HapticPatterns.success,
    );

    setUp(() {
      haptics.touchFeedbackOff = true;
      // Throwing is never deduplicated, so any report at all would surface.
      LinkHaptics.onFailure = HapticFailureMode.throwException;
    });

    test('silences play without reporting a failure', () async {
      expect(await LinkHaptics.play(HapticPatterns.success), HapticRoute.none);
    });

    test('silences playSystem without reporting a failure', () async {
      expect(
        await LinkHaptics.playSystem(AndroidHaptic.confirm),
        HapticRoute.none,
      );
    });

    test('keeps perform from playing its pattern through it', () async {
      expect(await LinkHaptics.perform(saved), HapticRoute.none);
      expect(haptics.systemHaptics, [AndroidHaptic.confirm]);
      expect(haptics.played, isEmpty);
    });

    test('silences a handle without resending the pattern', () async {
      final handle = LinkHaptics.register(
        HapticPatterns.selection,
        minInterval: Duration.zero,
      );

      expect(await handle.play(), HapticRoute.none);
      expect(haptics.replays, [1]);
      expect(haptics.played, isEmpty);
      expect(handle.isPrepared, isTrue, reason: 'nothing was lost');
    });
  });

  group('the app-wide switch', () {
    test('silences every verb', () async {
      LinkHaptics.enabled = false;

      expect(await LinkHaptics.play(HapticPatterns.success), HapticRoute.none);
      expect(
        await LinkHaptics.playSystem(AndroidHaptic.confirm),
        HapticRoute.none,
      );
      expect(
        await LinkHaptics.perform(
          const HapticIntent(
            ios: HapticArm.native(IOSHaptic.notificationSuccess),
            android: HapticArm.native(AndroidHaptic.confirm),
            pattern: HapticPatterns.success,
          ),
        ),
        HapticRoute.none,
      );

      expect(haptics.played, isEmpty);
      expect(haptics.systemHaptics, isEmpty);
    });

    test('stop is exempt', () async {
      LinkHaptics.enabled = false;
      await LinkHaptics.stop();
      expect(haptics.stopCount, 1);
    });

    test('being switched off is never a failure', () async {
      LinkHaptics.onFailure = HapticFailureMode.throwException;
      LinkHaptics.enabled = false;

      // None of these may throw: the app asked for silence and got it.
      await LinkHaptics.play(HapticPatterns.success);
      await LinkHaptics.playSystem(AndroidHaptic.confirm);
    });
  });

  group('arms', () {
    test('equality does not depend on which side the general type is on', () {
      const specific = HapticArm<IOSHaptic>.pattern();
      const general = HapticArm<SystemHaptic>.pattern();

      expect(specific == general, general == specific);
      expect(specific, general);
      expect(specific.hashCode, general.hashCode);

      const silentSpecific = HapticArm<AndroidHaptic>.silent();
      const silentGeneral = HapticArm<SystemHaptic>.silent();
      expect(silentSpecific == silentGeneral, silentGeneral == silentSpecific);
      expect(silentSpecific.hashCode, silentGeneral.hashCode);

      const nativeSpecific = HapticArm<AndroidHaptic>.native(
        AndroidHaptic.confirm,
      );
      const nativeGeneral = HapticArm<SystemHaptic>.native(
        AndroidHaptic.confirm,
      );
      expect(nativeSpecific == nativeGeneral, nativeGeneral == nativeSpecific);
      expect(nativeSpecific.hashCode, nativeGeneral.hashCode);
    });

    test('the three arms are distinct, and natives differ by haptic', () {
      expect(
        const HapticArm<AndroidHaptic>.pattern(),
        isNot(const HapticArm<AndroidHaptic>.silent()),
      );
      expect(
        const HapticArm.native(AndroidHaptic.confirm),
        isNot(const HapticArm.native(AndroidHaptic.reject)),
      );
    });
  });

  group('the failure policy', () {
    test('keeps the log of reported failures bounded', () async {
      install(FakeHapticsPlatform(support: HapticSupport.unsupported));
      final reported = <HapticFailure>[];
      LinkHaptics.onFailureReport = reported.add;

      // A distinct pattern on every call, the way a slider scrubbing a
      // pattern editor makes them, on a device where none can play.
      for (var i = 0; i < 300; i++) {
        await LinkHaptics.play(
          HapticPattern([TransientEvent(intensity: (i + 1) / 300)]),
        );
      }
      // The first pattern has been forgotten, so it is reported again.
      await LinkHaptics.play(
        const HapticPattern([TransientEvent(intensity: 1 / 300)]),
      );

      expect(reported, hasLength(301));
    });

    test(
      'throws only where a haptic was asked for and not delivered',
      () async {
        install(
          FakeHapticsPlatform(
            playsSystemHaptics: false,
            declineReason: 'requires API 34, this device is 31',
          ),
        );
        LinkHaptics.onFailure = HapticFailureMode.throwException;

        await expectLater(
          LinkHaptics.playSystem(AndroidHaptic.toggleOn),
          throwsA(
            isA<HapticFailure>()
                .having((e) => e.request, 'request', 'playSystem(toggleOn)')
                .having((e) => e.reason, 'reason', contains('API 34')),
          ),
        );
      },
    );

    test('an off-platform value explains itself', () async {
      LinkHaptics.onFailure = HapticFailureMode.throwException;

      await expectLater(
        LinkHaptics.playSystem(IOSHaptic.selection),
        throwsA(
          isA<HapticFailure>().having(
            (e) => e.reason,
            'reason',
            contains('belongs to iOS'),
          ),
        ),
      );
    });

    test('an intent that recovers is not a failure', () async {
      install(FakeHapticsPlatform(playsSystemHaptics: false));
      LinkHaptics.onFailure = HapticFailureMode.throwException;

      // The native route declined, but the intent did what it promised.
      expect(
        await LinkHaptics.perform(
          const HapticIntent(
            ios: HapticArm.native(IOSHaptic.impactHeavy),
            android: HapticArm.native(AndroidHaptic.toggleOn),
            pattern: HapticPatterns.mediumTap,
          ),
        ),
        HapticRoute.pattern,
      );
    });

    test('silent mode stays quiet', () async {
      LinkHaptics.onFailure = HapticFailureMode.silent;
      expect(
        await LinkHaptics.playSystem(IOSHaptic.selection),
        HapticRoute.none,
      );
    });

    test('a reporter sees each distinct failure once', () async {
      install(
        FakeHapticsPlatform(
          playsSystemHaptics: false,
          declineReason: 'requires API 34, this device is 31',
        ),
      );
      final seen = <HapticFailure>[];
      LinkHaptics.onFailureReport = seen.add;

      await LinkHaptics.playSystem(AndroidHaptic.toggleOn);
      await LinkHaptics.playSystem(AndroidHaptic.toggleOn);
      await LinkHaptics.playSystem(AndroidHaptic.toggleOff);

      expect(seen, hasLength(2), reason: 'the repeat said nothing new');
      expect(seen.first.request, 'playSystem(toggleOn)');
      expect(seen.last.request, 'playSystem(toggleOff)');
      expect(seen.first.reason, contains('API 34'));
    });

    test('two patterns that read the same are reported separately', () async {
      install(FakeHapticsPlatform(support: HapticSupport.unsupported));
      final seen = <HapticFailure>[];
      LinkHaptics.onFailureReport = seen.add;

      // Same event count, same duration — so the same sentence describes
      // both, which is exactly why the sentence cannot be the key.
      const quiet = HapticPattern([
        TransientEvent(intensity: 0.2, sharpness: 0.5),
      ]);
      const loud = HapticPattern([
        TransientEvent(intensity: 0.9, sharpness: 0.5),
      ]);

      await LinkHaptics.play(quiet);
      await LinkHaptics.play(loud);
      await LinkHaptics.play(quiet);

      expect(seen, hasLength(2), reason: 'the repeat of quiet was dropped');
      expect(
        seen.map((f) => f.request).toSet(),
        hasLength(1),
        reason: 'both describe themselves identically',
      );
      expect(seen.map((f) => f.pattern), [quiet, loud]);
    });

    test('a failure names the constant that did not play', () async {
      install(FakeHapticsPlatform(playsSystemHaptics: false));
      final seen = <HapticFailure>[];
      LinkHaptics.onFailureReport = seen.add;

      await LinkHaptics.playSystem(AndroidHaptic.toggleOn);

      expect(seen.single.haptic, AndroidHaptic.toggleOn);
      expect(seen.single.pattern, isNull);
    });

    test('a reporter replaces the mode rather than adding to it', () async {
      LinkHaptics.onFailure = HapticFailureMode.throwException;
      final seen = <HapticFailure>[];
      LinkHaptics.onFailureReport = seen.add;

      // Would throw without the reporter.
      expect(
        await LinkHaptics.playSystem(IOSHaptic.selection),
        HapticRoute.none,
      );
      expect(seen, hasLength(1));
    });

    test('throwing is never deduplicated', () async {
      LinkHaptics.onFailure = HapticFailureMode.throwException;

      for (var i = 0; i < 2; i++) {
        await expectLater(
          LinkHaptics.playSystem(IOSHaptic.selection),
          throwsA(isA<HapticFailure>()),
          reason: 'a swallowed second throw would be the real surprise',
        );
      }
    });
  });

  group('the fake device', () {
    test('a weak actuator declines a perceptible request', () async {
      install(
        FakeHapticsPlatform(
          support: const HapticSupport(
            fidelity: HapticFidelity.rhythm,
            supportsContinuous: true,
          ),
        ),
      );

      // perform asks for perceptibility, so it recovers with the pattern.
      expect(
        await LinkHaptics.perform(
          const HapticIntent(
            ios: HapticArm.native(IOSHaptic.notificationSuccess),
            android: HapticArm.native(AndroidHaptic.confirm),
            pattern: HapticPatterns.success,
          ),
        ),
        HapticRoute.pattern,
      );
      expect(haptics.lastPlayed, HapticPatterns.success);

      // playSystem does not, so the same device takes it.
      expect(
        await LinkHaptics.playSystem(AndroidHaptic.confirm),
        HapticRoute.system,
      );
    });

    test('clear() keeps live registrations alive', () async {
      final handle = LinkHaptics.register(
        HapticPatterns.selection,
        minInterval: Duration.zero,
      );
      await handle.ready;

      haptics.clear();

      expect(await handle.play(), HapticRoute.pattern);
      expect(haptics.replays, [1], reason: 'it replayed, not resent');
      expect(haptics.played, isEmpty);
    });

    test('a released registration stops replaying', () async {
      final handle = LinkHaptics.register(
        HapticPatterns.selection,
        minInterval: Duration.zero,
      );
      await handle.ready;
      await handle.dispose();

      // A second handle on the same fake gets a fresh id; the released one
      // must not still answer.
      expect(haptics.releases, [1]);
      expect(
        await LinkHapticsPlatform.instance.playRegistered(1),
        isA<NativeResult>().having((r) => r.played, 'played', isFalse),
      );
    });

    test('an intent is recorded even while haptics are off', () async {
      const saved = HapticIntent(
        ios: HapticArm.native(IOSHaptic.notificationSuccess),
        android: HapticArm.native(AndroidHaptic.confirm),
        pattern: HapticPatterns.success,
      );
      LinkHaptics.enabled = false;

      expect(await LinkHaptics.perform(saved), HapticRoute.none);

      expect(haptics.intents, [saved], reason: 'the app still asked');
      expect(haptics.systemHaptics, isEmpty, reason: 'but nothing was tried');
    });

    test('a device with no hardware plays nothing', () async {
      install(FakeHapticsPlatform(support: HapticSupport.unsupported));

      expect(await LinkHaptics.play(HapticPatterns.success), HapticRoute.none);
      expect(haptics.played, [
        HapticPatterns.success,
      ], reason: 'it still records what was asked for');
    });

    test('a device with no hardware plays no constant either', () async {
      install(FakeHapticsPlatform(support: HapticSupport.unsupported));

      expect(
        await LinkHaptics.playSystem(AndroidHaptic.confirm),
        HapticRoute.none,
      );
      expect(haptics.systemHaptics, [
        AndroidHaptic.confirm,
      ], reason: 'it still records what was asked for');
    });

    test('a taps-only device refuses a pattern with no taps', () async {
      install(
        FakeHapticsPlatform(
          support: const HapticSupport(
            fidelity: HapticFidelity.intensity,
            supportsContinuous: false,
          ),
        ),
      );

      // What iPhone 7 does: a rumble has nothing to sustain it.
      expect(await LinkHaptics.play(HapticPatterns.buzz), HapticRoute.none);
      expect(
        await LinkHaptics.play(HapticPatterns.success),
        HapticRoute.pattern,
      );
    });

    test('records the intent, not just what it resolved to', () async {
      const saved = HapticIntent(
        ios: HapticArm.native(IOSHaptic.notificationSuccess),
        android: HapticArm.pattern(),
        pattern: HapticPatterns.success,
      );

      await LinkHaptics.perform(saved);

      expect(haptics.intents, [saved]);
      expect(haptics.lastIntent, saved);
      expect(haptics.systemHaptics, isEmpty);
    });
  });

  group('handles', () {
    test('replay uses the registration rather than resending', () async {
      final handle = LinkHaptics.register(
        HapticPatterns.selection,
        minInterval: Duration.zero,
      );

      expect(await handle.play(), HapticRoute.pattern);
      await handle.play();

      expect(handle.isPrepared, isTrue);
      expect(haptics.replays, [1, 1]);
      expect(haptics.played, isEmpty);
    });

    test('a platform that cannot register still plays', () async {
      install(FakeHapticsPlatform(canRegister: false));

      final handle = LinkHaptics.register(
        HapticPatterns.selection,
        minInterval: Duration.zero,
      );
      expect(await handle.play(), HapticRoute.pattern);

      expect(handle.isPrepared, isFalse);
      expect(haptics.played, [HapticPatterns.selection]);
    });

    test('a device with no haptics neither registers nor plays', () async {
      install(FakeHapticsPlatform(support: HapticSupport.unsupported));

      final handle = LinkHaptics.register(
        HapticPatterns.selection,
        minInterval: Duration.zero,
      );
      await handle.ready;

      expect(handle.isPrepared, isFalse);
      expect(haptics.registrations, isEmpty);
      expect(await handle.play(), HapticRoute.none);
      expect(
        await LinkHaptics.play(HapticPatterns.selection),
        HapticRoute.none,
      );
    });

    test('a taps-only device registers no pattern without taps', () async {
      install(
        FakeHapticsPlatform(
          support: const HapticSupport(
            fidelity: HapticFidelity.intensity,
            supportsContinuous: false,
          ),
        ),
      );

      // What iPhone 7 does: with nothing to sustain a rumble, a handle
      // must not replay one "successfully" where play reports nothing.
      final rumble = LinkHaptics.register(
        HapticPatterns.buzz,
        minInterval: Duration.zero,
      );
      final taps = LinkHaptics.register(
        HapticPatterns.success,
        minInterval: Duration.zero,
      );
      await Future.wait([rumble.ready, taps.ready]);

      expect(rumble.isPrepared, isFalse);
      expect(await rumble.play(), HapticRoute.none);
      expect(taps.isPrepared, isTrue);
      expect(await taps.play(), HapticRoute.pattern);
    });

    test('dispose releases it and silences play', () async {
      final handle = LinkHaptics.register(HapticPatterns.selection);
      await handle.ready;
      await handle.dispose();

      expect(haptics.releases, [1]);
      expect(await handle.play(), HapticRoute.none);
    });

    test('ready settles the registration and the interval', () async {
      install(
        FakeHapticsPlatform(
          support: const HapticSupport(
            fidelity: HapticFidelity.rhythm,
            supportsContinuous: true,
          ),
        ),
      );

      final handle = LinkHaptics.register(HapticPatterns.selection);
      expect(handle.isPrepared, isFalse, reason: 'nothing has answered yet');
      expect(handle.minInterval, const Duration(milliseconds: 40));

      await handle.ready;

      expect(handle.isPrepared, isTrue);
      expect(handle.minInterval, const Duration(milliseconds: 60));
    });

    test('a play that beats registration waits for it', () async {
      final handle = LinkHaptics.register(
        HapticPatterns.selection,
        minInterval: Duration.zero,
      );

      // No `await ready` — this is the first frame.
      expect(await handle.play(), HapticRoute.pattern);
      expect(haptics.replays, [1]);
      expect(haptics.played, isEmpty, reason: 'it did not resend the pattern');
    });
  });

  group('support', () {
    test('a read with no answer yet is asked again', () async {
      final platform = _NotYetPlatform(failures: 1);
      install(platform);

      expect(await LinkHaptics.support, HapticSupport.unsupported);
      expect(
        (await LinkHaptics.support).fidelity,
        HapticFidelity.rhythm,
        reason: 'the failed read was not cached',
      );
      expect(await LinkHaptics.support, isNot(HapticSupport.unsupported));
      expect(platform.queries, 2, reason: 'the answer, once given, was cached');
    });

    test(
      'a platform that throws before returning is also asked again',
      () async {
        final platform = _NotYetPlatform(failures: 1, synchronously: true);
        install(platform);

        expect(await LinkHaptics.support, HapticSupport.unsupported);
        expect((await LinkHaptics.support).fidelity, HapticFidelity.rhythm);
      },
    );

    test('an answer of unsupported is kept, so it is asked for once', () async {
      final platform = _NotYetPlatform(
        failures: 0,
        support: HapticSupport.unsupported,
      );
      install(platform);

      await LinkHaptics.support;
      await LinkHaptics.support;
      await LinkHaptics.isSupported;

      expect(platform.queries, 1);
    });
  });

  group('swapping the platform', () {
    // Deliberately no debugReset* calls: the documented test setup only
    // assigns `instance` and calls `reset`.
    test('asks the new one what it supports', () async {
      install(FakeHapticsPlatform(support: HapticSupport.unsupported));
      expect((await LinkHaptics.support).isSupported, isFalse);

      install(FakeHapticsPlatform());
      expect((await LinkHaptics.support).isSupported, isTrue);
    });

    test(
      'a handle never replays its id on a platform that did not issue it',
      () async {
        final first = haptics;
        final handle = LinkHaptics.register(
          HapticPatterns.selection,
          minInterval: Duration.zero,
        );
        await handle.ready;

        install(FakeHapticsPlatform());
        expect(await handle.play(), HapticRoute.pattern);
        expect(haptics.replays, isEmpty);
        expect(haptics.played, [HapticPatterns.selection]);
        expect(first.replays, isEmpty);

        await handle.dispose();
        expect(first.releases, [1], reason: 'released where it was registered');
        expect(haptics.releases, isEmpty);
      },
    );

    test('reports a failure already reported on the old one', () async {
      final reports = <HapticFailure>[];
      LinkHaptics.onFailureReport = reports.add;

      install(FakeHapticsPlatform(playsSystemHaptics: false));
      await LinkHaptics.playSystem(AndroidHaptic.confirm);
      install(FakeHapticsPlatform(playsSystemHaptics: false));
      await LinkHaptics.playSystem(AndroidHaptic.confirm);

      expect(reports, hasLength(2));
    });
  });

  group('pacing', () {
    test('the default floor comes from the device, not the platform', () async {
      for (final (fidelity, expected) in [
        (HapticFidelity.full, 25),
        (HapticFidelity.intensity, 35),
        (HapticFidelity.rhythm, 60),
      ]) {
        install(
          FakeHapticsPlatform(
            support: HapticSupport(
              fidelity: fidelity,
              supportsContinuous: true,
            ),
          ),
        );
        LinkHaptics.debugResetSupportCache();

        final handle = LinkHaptics.register(HapticPatterns.selection);
        await handle.ready;

        expect(
          handle.minInterval,
          Duration(milliseconds: expected),
          reason: '$fidelity',
        );
      }
    });

    test('a second play inside the floor is dropped', () async {
      final handle = LinkHaptics.register(
        HapticPatterns.selection,
        minInterval: const Duration(milliseconds: 50),
      );
      await handle.ready;

      await withClock(Clock.fixed(DateTime(2026)), () async {
        expect(await handle.play(), HapticRoute.pattern);
        expect(await handle.play(), HapticRoute.none, reason: 'no time passed');
      });

      expect(haptics.replays, hasLength(1));
    });

    test('a play after the floor is let through', () async {
      final handle = LinkHaptics.register(
        HapticPatterns.selection,
        minInterval: const Duration(milliseconds: 50),
      );
      await handle.ready;

      var now = DateTime(2026);
      await withClock(Clock(() => now), () async {
        expect(await handle.play(), HapticRoute.pattern);
        now = now.add(const Duration(milliseconds: 51));
        expect(await handle.play(), HapticRoute.pattern);
      });

      expect(haptics.replays, [1, 1]);
    });

    test('a clock that jumps backwards does not mute the handle', () async {
      final handle = LinkHaptics.register(
        HapticPatterns.selection,
        minInterval: const Duration(milliseconds: 50),
      );
      await handle.ready;

      var now = DateTime(2026);
      await withClock(Clock(() => now), () async {
        expect(await handle.play(), HapticRoute.pattern);
        // An NTP correction, or someone changing the clock by hand.
        now = now.subtract(const Duration(hours: 1));
        expect(
          await handle.play(),
          HapticRoute.pattern,
          reason: 'otherwise the handle is silent for an hour',
        );
      });
    });

    test('zero fires every call', () async {
      final handle = LinkHaptics.register(
        HapticPatterns.selection,
        minInterval: Duration.zero,
      );
      await handle.ready;

      await withClock(Clock.fixed(DateTime(2026)), () async {
        for (var i = 0; i < 3; i++) {
          expect(await handle.play(), HapticRoute.pattern);
        }
      });

      expect(haptics.replays, [1, 1, 1]);
    });
  });

  group('a handle that loses its registration', () {
    test('falls back, forgets the id, and stops paying for it', () async {
      final handle = LinkHaptics.register(
        HapticPatterns.selection,
        minInterval: Duration.zero,
      );
      await handle.ready;
      expect(await handle.play(), HapticRoute.pattern);

      // What Android does when the plugin detaches from its engine.
      haptics.debugLoseRegistrations();

      expect(await handle.play(), HapticRoute.pattern);
      expect(haptics.played, [HapticPatterns.selection]);
      expect(handle.isPrepared, isFalse, reason: 'it stopped claiming it');

      expect(await handle.play(), HapticRoute.pattern);
      expect(
        haptics.replays,
        hasLength(2),
        reason: 'the third play did not retry the dead id',
      );
      expect(haptics.played, hasLength(2));
    });

    test('a refusal that is not a loss keeps the registration', () async {
      final handle = LinkHaptics.register(
        HapticPatterns.selection,
        minInterval: Duration.zero,
      );
      await handle.ready;
      expect(await handle.play(), HapticRoute.pattern);

      // The engine will not play, but it still holds the pattern.
      haptics.refuseReplays = true;
      expect(await handle.play(), HapticRoute.pattern);
      expect(haptics.played, [
        HapticPatterns.selection,
      ], reason: 'it fell back to sending the pattern');
      expect(
        handle.isPrepared,
        isTrue,
        reason: 'one bad moment must not cost it the registration',
      );

      haptics.refuseReplays = false;
      expect(await handle.play(), HapticRoute.pattern);
      expect(haptics.replays, hasLength(3));
      expect(haptics.played, hasLength(1), reason: 'back to replaying');
    });

    test(
      'a dispose during registration silences the play waiting on it',
      () async {
        final handle = LinkHaptics.register(
          HapticPatterns.selection,
          minInterval: Duration.zero,
        );

        // Both start before either resolves.
        final play = handle.play();
        final dispose = handle.dispose();
        await Future.wait([play, dispose]);

        expect(await play, HapticRoute.none);
        expect(haptics.played, isEmpty, reason: 'nothing plays after dispose');
      },
    );
  });

  group('malformed patterns', () {
    // Values come through variables: written as literals these would be
    // const, and an out-of-range const pattern does not even compile.
    final tooLoud = 1.7;
    final negative = -0.1;

    test('an out-of-range value fails as the event is built', () {
      expect(() => TransientEvent(intensity: tooLoud), throwsAssertionError);
      expect(
        () => TransientEvent(intensity: 0.5, sharpness: negative),
        throwsAssertionError,
      );
      expect(
        () => ContinuousEvent(intensity: tooLoud, duration: _ms(100)),
        throwsAssertionError,
      );
      expect(() => ConstantParam(double.nan), throwsAssertionError);
      expect(() => LinearParam(from: negative, to: 1.0), throwsAssertionError);
    });

    final malformed = {
      'a negative delay': HapticPattern([
        TransientEvent(intensity: 0.5, delay: _ms(-5)),
      ]),
      'a rumble with no length': HapticPattern([
        ContinuousEvent(intensity: 0.5, duration: Duration.zero),
      ]),
      'a curve with no points': HapticPattern([
        ContinuousEvent.curved(intensity: CurveParam([]), duration: _ms(100)),
      ]),
      'a curve out of order': HapticPattern([
        ContinuousEvent.curved(
          intensity: CurveParam([(0.0, 0.2), (0.8, 1.0), (0.4, 0.5)]),
          duration: _ms(100),
        ),
      ]),
      'a curve point past the end': HapticPattern([
        ContinuousEvent.curved(
          intensity: CurveParam([(0.0, 0.2), (1.5, 1.0)]),
          duration: _ms(100),
        ),
      ]),
      'a curve value out of range': HapticPattern([
        ContinuousEvent.curved(
          sharpness: CurveParam([(0.0, 0.2), (1.0, tooLoud)]),
          intensity: HapticParam.fadeIn,
          duration: _ms(100),
        ),
      ]),
    };

    for (final MapEntry(key: name, value: pattern) in malformed.entries) {
      test('$name fails when played or registered', () {
        expect(() => LinkHaptics.play(pattern), throwsAssertionError);
        expect(() => LinkHaptics.register(pattern), throwsAssertionError);
        expect(haptics.played, isEmpty);
        expect(haptics.registrations, isEmpty);
      });
    }

    test('is caught while haptics are switched off, too', () {
      LinkHaptics.enabled = false;
      expect(
        () => LinkHaptics.play(malformed['a negative delay']!),
        throwsAssertionError,
      );
    });

    test('every built-in pattern passes', () async {
      for (final pattern in _builtIns) {
        expect(await LinkHaptics.play(pattern), HapticRoute.pattern);
      }
    });
  });

  group('the seam', () {
    test('defaults to the channel-backed implementation', () {
      LinkHapticsPlatform.reset();
      expect(LinkHapticsPlatform.instance, isA<MethodChannelHaptics>());
    });

    test('support is queried once and cached', () async {
      install(
        FakeHapticsPlatform(
          support: const HapticSupport(
            fidelity: HapticFidelity.rhythm,
            supportsContinuous: true,
          ),
        ),
      );

      expect((await LinkHaptics.support).fidelity, HapticFidelity.rhythm);
      expect(await LinkHaptics.isSupported, isTrue);
    });
  });
}

/// A platform with no answer for its first [failures] support queries, the
/// way a channel used before the Flutter binding exists has none.
class _NotYetPlatform extends FakeHapticsPlatform {
  _NotYetPlatform({
    required this.failures,
    this.synchronously = false,
    super.support = const HapticSupport(
      fidelity: HapticFidelity.rhythm,
      supportsContinuous: true,
    ),
  });

  final int failures;

  /// Throw before returning a future, rather than from inside one.
  final bool synchronously;

  int queries = 0;

  @override
  Future<HapticSupport> querySupport() {
    queries++;
    if (queries <= failures) {
      final notYet = StateError('the binding has not been initialised');
      if (synchronously) throw notYet;
      return Future.error(notYet);
    }
    return super.querySupport();
  }
}

Duration _ms(int milliseconds) => Duration(milliseconds: milliseconds);

const _builtIns = [
  HapticPatterns.lightTap,
  HapticPatterns.mediumTap,
  HapticPatterns.heavyTap,
  HapticPatterns.soft,
  HapticPatterns.rigid,
  HapticPatterns.selection,
  HapticPatterns.doubleClick,
  HapticPatterns.tripleClick,
  HapticPatterns.success,
  HapticPatterns.warning,
  HapticPatterns.error,
  HapticPatterns.heartbeat,
  HapticPatterns.buzz,
  HapticPatterns.longBuzz,
  HapticPatterns.explosion,
  HapticPatterns.engineRev,
  HapticPatterns.pulseWave,
  HapticPatterns.impactDecay,
  HapticPatterns.chargeUp,
];
