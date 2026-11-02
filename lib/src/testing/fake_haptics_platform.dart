import '../haptic_event.dart';
import '../haptic_intent.dart';
import '../haptic_pattern.dart';
import '../haptic_support.dart';
import '../platform.dart';
import '../system_haptic.dart';

/// A [LinkHapticsPlatform] that plays nothing and records everything.
///
/// Install it and every haptic your widgets ask for becomes an assertion:
///
/// ```dart
/// import 'package:link_haptics/testing.dart';
///
/// late FakeHapticsPlatform haptics;
///
/// setUp(() {
///   haptics = FakeHapticsPlatform();
///   LinkHapticsPlatform.instance = haptics;
/// });
/// tearDown(LinkHapticsPlatform.reset);
///
/// testWidgets('saving confirms', (tester) async {
///   await tester.tap(find.byType(SaveButton));
///   await tester.pump();
///
///   expect(haptics.systemHaptics, [AndroidHaptic.confirm]);
///   expect(haptics.played, isEmpty);          // it did not need the pattern
/// });
/// ```
///
/// The constructor arguments stand in for a device less capable than the one
/// running the test, which is the case most worth covering and the hardest to
/// reach otherwise. [support] drives behaviour as well as the answer to
/// [LinkHaptics.support]: a device reporting [HapticFidelity.none] plays
/// nothing at all, and one that cannot sustain a rumble refuses a pattern
/// made only of continuous events, exactly as iOS does.
///
/// Extend it to change one behaviour and keep the rest. Methods added to
/// [LinkHapticsPlatform] in later releases are recorded here too, so a
/// subclass keeps working — see "Extending it" there.
class FakeHapticsPlatform extends LinkHapticsPlatform {
  FakeHapticsPlatform({
    this.support = const HapticSupport(
      fidelity: HapticFidelity.full,
      supportsContinuous: true,
    ),
    this.playsSystemHaptics = true,
    this.canRegister = true,
    this.declineReason = 'this fake declines system haptics',
  });

  /// What [LinkHaptics.support] will report.
  final HapticSupport support;

  /// Whether this pretend platform can play its own constants.
  ///
  /// `false` stands in for a device that cannot — an OS below the constant's
  /// minimum, for instance — so a [HapticIntent] falls to its pattern and
  /// [LinkHaptics.playSystem] reports that nothing played.
  ///
  /// [support] declines constants on its own where the real platforms would,
  /// so leave this `true` to test a weak actuator rather than a missing API.
  final bool playsSystemHaptics;

  /// Whether [LinkHaptics.register] can prepare a pattern here.
  ///
  /// [support] refuses registration on its own where the real platforms do,
  /// whatever this says: on a device with no haptics at all, and on one that
  /// plays taps only, for a pattern with no taps in it.
  final bool canRegister;

  /// The reason returned when [playsSystemHaptics] is false.
  final String declineReason;

  /// Patterns sent through the synthesiser, in order.
  final List<HapticPattern> played = [];

  /// System constants requested, whether or not this fake played them.
  final List<SystemHaptic> systemHaptics = [];

  /// Intents handed to [LinkHaptics.perform], in order.
  ///
  /// Recorded before the arm is resolved, so this is the meaning the app
  /// asked for rather than what the device made of it:
  ///
  /// ```dart
  /// expect(haptics.intents, [AppHaptics.saved]);   // it asked to confirm
  /// expect(haptics.lastPlayed, AppHaptics.saved.pattern);  // and recovered
  /// ```
  final List<HapticIntent> intents = [];

  /// Ids handed out by [register], in order.
  ///
  /// A record, not a ledger: [clear] empties it and [unregister] does not,
  /// so whether a replay succeeds is tracked separately.
  final List<int> registrations = [];

  /// Registration ids replayed, in order. Repeats are expected.
  final List<int> replays = [];

  /// Registration ids released.
  final List<int> releases = [];

  /// How many times the engine was asked to warm up.
  int prepareCount = 0;

  /// How many times playback was stopped.
  int stopCount = 0;

  int _nextId = 1;

  /// Ids the pretend platform is still holding a pattern for.
  ///
  /// Kept apart from [registrations] so that recording and behaviour cannot
  /// interfere: clearing the record must not make a live handle look lost,
  /// and releasing a handle must stop it replaying.
  final Set<int> _live = <int>{};

  /// The most recent pattern sent through the synthesiser, if any.
  ///
  /// Patterns compare by value, so an intent's recovery can be asserted by
  /// name: `expect(haptics.lastPlayed, AppHaptics.saved.pattern)`.
  HapticPattern? get lastPlayed => played.isEmpty ? null : played.last;

  /// The most recent constant requested, if any.
  SystemHaptic? get lastSystemHaptic =>
      systemHaptics.isEmpty ? null : systemHaptics.last;

  /// The most recent intent performed, if any.
  HapticIntent? get lastIntent => intents.isEmpty ? null : intents.last;

  /// Forgets everything recorded, keeping the configured behaviour — and
  /// leaving any live registrations alone, so a handle arranged before the
  /// call still replays after it.
  void clear() {
    played.clear();
    systemHaptics.clear();
    intents.clear();
    requiredPerceptible.clear();
    registrations.clear();
    replays.clear();
    releases.clear();
    prepareCount = 0;
    stopCount = 0;
  }

  /// Drops every live registration without telling the handles that hold
  /// them, which is what Android does when the plugin detaches from its
  /// engine. The next replay fails and the handle falls back to `play`.
  void debugLoseRegistrations() => _live.clear();

  /// Makes replays fail while *keeping* the registrations, which stands in
  /// for an engine that will not play right now. A handle should ride this
  /// out rather than giving up its registration over it.
  bool refuseReplays = false;

  /// Stands in for a user who switched Touch feedback off on a release
  /// where the plugin honours it itself (Android 12 and older). Every
  /// request is still recorded, and answers [NativeResult.silenced].
  bool touchFeedbackOff = false;

  static const _silenced = NativeResult.silenced(
    'Touch feedback is switched off on this fake',
  );

  @override
  Future<HapticSupport> querySupport() async => support;

  @override
  Future<NativeResult> play(HapticPattern pattern) async {
    played.add(pattern);

    // Recorded either way: `played` is what the app asked to render, and the
    // return value is what this pretend device made of it.
    if (!support.isSupported) {
      return const NativeResult.failed('this fake has no haptic hardware');
    }
    if (touchFeedbackOff) return _silenced;

    if (_cannotSustain(pattern)) {
      return const NativeResult.failed(
        'this device plays taps only, and the pattern has none',
      );
    }

    return const NativeResult.played();
  }

  /// Whether [pattern] is all rumble on a device whose feedback generators
  /// play taps only, so that nothing in it can play. iOS refuses such a
  /// pattern to `play` and `register` alike.
  bool _cannotSustain(HapticPattern pattern) =>
      !support.supportsContinuous &&
      !pattern.events.any((event) => event is TransientEvent);

  /// Whether each recorded request asked the device to be second-guessed.
  /// `perform` sets it; `playSystem` does not.
  final List<bool> requiredPerceptible = [];

  @override
  void noteIntent(HapticIntent intent) => intents.add(intent);

  @override
  Future<NativeResult> playSystem(
    SystemHaptic haptic, {
    required bool requirePerceptible,
  }) async {
    systemHaptics.add(haptic);
    requiredPerceptible.add(requirePerceptible);

    if (!support.isSupported) {
      return const NativeResult.failed('this fake has no haptic hardware');
    }
    if (!playsSystemHaptics) return NativeResult.failed(declineReason);
    if (touchFeedbackOff) return _silenced;

    // The same gate the real platforms apply: an actuator with no amplitude
    // control may accept a constant and render nothing, so `perform` — which
    // has a pattern to fall back on — is refused where `playSystem` is not.
    if (requirePerceptible && !support.supportsIntensity) {
      return NativeResult.failed(
        'a ${support.fidelity.name}-tier actuator may accept '
        '${haptic.name} without rendering it',
      );
    }

    return const NativeResult.played();
  }

  @override
  Future<int?> register(HapticPattern pattern) async {
    // The real platforms refuse to register what they could never play:
    // Android finds no vibrator, iOS refuses on an iPad, and iOS's taps-only
    // renderer refuses a pattern with no taps. Holding one here would let it
    // replay "successfully" where `play` reports that nothing played.
    if (!canRegister || !support.isSupported || _cannotSustain(pattern)) {
      return null;
    }
    final id = _nextId++;
    registrations.add(id);
    _live.add(id);
    return id;
  }

  @override
  Future<NativeResult> playRegistered(int id) async {
    replays.add(id);
    // An id this fake is not holding stands in for a lost registration —
    // one never issued, or one already released.
    if (!_live.contains(id)) {
      return const NativeResult.failed(
        'no such registration on this fake',
        registrationLost: true,
      );
    }
    if (refuseReplays) {
      return const NativeResult.failed('this fake will not replay right now');
    }
    if (touchFeedbackOff) return _silenced;
    return const NativeResult.played();
  }

  @override
  Future<void> unregister(int id) async {
    releases.add(id);
    _live.remove(id);
  }

  @override
  Future<void> prepare() async => prepareCount++;

  @override
  Future<void> stop() async => stopCount++;
}
