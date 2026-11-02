import 'package:flutter/foundation.dart';

import 'haptic_failure.dart';
import 'haptic_handle.dart';
import 'haptic_intent.dart';
import 'haptic_pattern.dart';
import 'haptic_route.dart';
import 'haptic_support.dart';
import 'pattern_check.dart';
import 'platform.dart';
import 'system_haptic.dart';

/// Haptic feedback, in three verbs.
///
/// - [play] renders a [HapticPattern] you wrote. Every platform, every device,
///   degrading down whatever the hardware can do.
/// - [playSystem] plays one of a platform's *own* constants. Only on that
///   platform; the argument's type says which.
/// - [perform] plays a [HapticIntent] — a native route per platform with a
///   pattern to fall back on.
///
/// None of them throws by default, and each returns a [HapticRoute] saying
/// what actually happened. Where a haptic was asked for and could not be
/// delivered, [onFailure] decides whether that is ignored, logged or thrown.
///
/// ```dart
/// await LinkHaptics.play(HapticPatterns.success);
/// await LinkHaptics.playSystem(AndroidHaptic.toggleOn);
/// await LinkHaptics.perform(AppHaptics.saved);
/// ```
abstract final class LinkHaptics {
  /// App-wide haptics switch.
  ///
  /// Set to `false` and every verb becomes a no-op returning
  /// [HapticRoute.none], so an app's "Haptics" setting is honoured without
  /// guarding every call site. [stop] keeps working, so turning haptics off
  /// mid-pattern silences it.
  ///
  /// Switching off is never reported through [onFailure]: it is the app
  /// getting exactly what it asked for.
  ///
  /// Not persisted — store the user's choice yourself and set this on startup.
  static bool enabled = true;

  /// What happens when a haptic was asked for and could not be delivered.
  ///
  /// Defaults to [HapticFailureMode.log] while debugging and
  /// [HapticFailureMode.silent] in a release build, so a haptic that quietly
  /// does nothing shows up while you are building it rather than on someone
  /// else's phone.
  ///
  /// Each distinct `(request, reason)` is reported once per run. A haptic
  /// firing on every frame of a drag would otherwise bury the console in one
  /// repeated line, and the repeat says nothing new — the device's
  /// limitations do not change mid-session.
  /// [HapticFailureMode.throwException] is never deduplicated: it always
  /// throws.
  static HapticFailureMode onFailure = kDebugMode
      ? HapticFailureMode.log
      : HapticFailureMode.silent;

  /// Send failures somewhere of your own instead of the console.
  ///
  /// When set this replaces [onFailure] entirely — nothing is printed and
  /// nothing is thrown, whatever the mode says — so a release build can
  /// record what is not being felt in the field:
  ///
  /// ```dart
  /// LinkHaptics.onFailureReport = (failure) {
  ///   FirebaseCrashlytics.instance.log('$failure');
  /// };
  /// ```
  ///
  /// Called once per distinct `(request, reason)`, on the same deduplication
  /// as the log, so a reporter cannot be flooded either.
  static HapticFailureReporter? onFailureReport;

  static Future<HapticSupport>? _support;

  /// The platform [_support] and [_reported] were filled from.
  static LinkHapticsPlatform? _cachedFor;

  /// Both caches describe one platform. A swapped one — a test's fake, or
  /// [LinkHapticsPlatform.reset] afterwards — starts from nothing, so one
  /// test's device cannot answer for the next.
  static void _forgetOtherPlatforms() {
    final current = LinkHapticsPlatform.instance;
    if (identical(current, _cachedFor)) return;
    _cachedFor = current;
    _support = null;
    _reported.clear();
  }

  /// What this device can actually reproduce.
  ///
  /// Queried from the platform once and cached: haptic hardware does not
  /// change while the app is running. Never throws — a platform with no
  /// implementation reports [HapticSupport.unsupported].
  ///
  /// Only an answer is cached. Read before the Flutter binding exists — at
  /// the top of `main()`, say — there is no answer yet: that read reports
  /// [HapticSupport.unsupported] and the next one asks again, rather than
  /// the whole session believing the device has no haptics.
  static Future<HapticSupport> get support {
    _forgetOtherPlatforms();
    final cached = _support;
    if (cached != null) return cached;

    late final Future<HapticSupport> query;
    query = Future.sync(LinkHapticsPlatform.instance.querySupport)
        .catchError((Object _) {
          // Not an answer about the device. Forgotten, unless something has
          // replaced it since, so the next read asks again.
          if (identical(_support, query)) _support = null;
          return HapticSupport.unsupported;
        });
    return _support = query;
  }

  /// Whether anything at all will play on this device.
  ///
  /// Independent of [enabled], which is the app's own choice rather than a
  /// hardware fact.
  static Future<bool> get isSupported async => (await support).isSupported;

  /// Render a pattern through this package's synthesiser.
  ///
  /// Returns [HapticRoute.pattern] when it played, [HapticRoute.none] when
  /// nothing could. An empty pattern is a no-op and is never a failure, and
  /// neither is one with nothing above zero intensity, such as
  /// `pattern.scaled(0)`.
  static Future<HapticRoute> play(HapticPattern pattern) async {
    // First, so a malformed pattern is caught while haptics are off too.
    assert(debugCheckPattern(pattern));
    if (!enabled || isSilentPattern(pattern)) return HapticRoute.none;

    final result = await LinkHapticsPlatform.instance.play(pattern);
    if (result.played) return HapticRoute.pattern;
    if (result.silenced) return HapticRoute.none;

    _failed(
      'play(${pattern.events.length} events, '
      '${pattern.duration.inMilliseconds}ms)',
      result.reason,
      pattern: pattern,
    );
    return HapticRoute.none;
  }

  /// Play one of a platform's own haptic constants.
  ///
  /// The argument's type carries the platform, so there is no `ios:`/`android:`
  /// pair and no way to pass the wrong one:
  ///
  /// ```dart
  /// await LinkHaptics.playSystem(AndroidHaptic.toggleOn);
  /// await LinkHaptics.playSystem(IOSHaptic.impactRigid);
  /// ```
  ///
  /// **No fallback, ever.** On another platform, or on an OS older than the
  /// constant needs, this returns [HapticRoute.none] and plays nothing. Use
  /// [perform] when you want a pattern to cover those cases.
  ///
  /// Unlike [perform], this does not second-guess the device. These constants
  /// are implemented by the vendor for this hardware, which is the whole
  /// reason they exist, so it hands the request over and reports the answer.
  static Future<HapticRoute> playSystem(SystemHaptic haptic) async {
    if (!enabled) return HapticRoute.none;

    if (haptic.platform != defaultTargetPlatform) {
      _failed(
        'playSystem(${haptic.name})',
        'it belongs to ${haptic.platform.name}, this is '
            '${defaultTargetPlatform.name} — perform() is what crosses platforms',
        haptic: haptic,
      );
      return HapticRoute.none;
    }

    // Not requirePerceptible: the caller asked for this exact constant, and
    // the device vendor tuned it for this hardware. Refusing it on a guess
    // would both overreach and hide whether it works.
    final result = await LinkHapticsPlatform.instance.playSystem(
      haptic,
      requirePerceptible: false,
    );
    if (result.played) return HapticRoute.system;
    if (result.silenced) return HapticRoute.none;

    _failed('playSystem(${haptic.name})', result.reason, haptic: haptic);
    return HapticRoute.none;
  }

  /// Play an intent — what this platform's arm says to do.
  ///
  /// Each arm resolves to exactly one outcome:
  ///
  /// | Arm | Result |
  /// |---|---|
  /// | [HapticArm.native], delivered | [HapticRoute.system] |
  /// | [HapticArm.native], not delivered | [HapticRoute.pattern] — recovered |
  /// | [HapticArm.pattern] | [HapticRoute.pattern] — chosen |
  /// | [HapticArm.silent] | [HapticRoute.none] |
  ///
  /// On a platform this package has no implementation for, such as desktop,
  /// there is no arm to follow. Nothing plays, and [onFailure] hears of it as
  /// it does from [play].
  ///
  /// A chosen pattern and a recovered one both report
  /// [HapticRoute.pattern]; which it was is written in the intent.
  static Future<HapticRoute> perform(HapticIntent intent) async {
    // Noted before the switch, and before `enabled` is consulted: this
    // records what the app asked for, which is a fact about the app and not
    // about the device or the user's settings.
    LinkHapticsPlatform.instance.noteIntent(intent);
    if (!enabled) return HapticRoute.none;

    final arm = intent.armFor(defaultTargetPlatform);

    switch (arm) {
      // No implementation for this platform at all. Something was asked for
      // and could not be delivered, so it is a failure like any other.
      case null:
        _failed(
          'perform($intent)',
          'no haptics implementation on this platform',
          subject: intent,
          pattern: intent.pattern,
        );
        return HapticRoute.none;

      // Nothing is meant to happen here, so nothing does. Not a failure, and
      // the pattern is deliberately not consulted.
      case SilentArm():
        return HapticRoute.none;

      // The pattern is the answer here, not a consolation for missing one.
      case PatternArm():
        return play(intent.pattern);

      case NativeArm(haptic: final haptic):
        // requirePerceptible: this verb is asked to make a *meaning* felt and
        // carries a pattern this package knows works, so where the native
        // route may be accepted without being rendered, the pattern wins.
        final result = await LinkHapticsPlatform.instance.playSystem(
          haptic,
          requirePerceptible: true,
        );
        if (result.played) return HapticRoute.system;
        // The user switched haptics off. The pattern would play straight
        // through that, so it is not a reason to fall back.
        if (result.silenced) return HapticRoute.none;

        // Asked for and not delivered — this is what the pattern is for. The
        // decline is not reported: the intent did what it promised.
        return play(intent.pattern);
    }
  }

  /// Hand a pattern to the platform once, so it can be replayed cheaply and
  /// no faster than the actuator can separate.
  ///
  /// [play] rebuilds a pattern natively on every call. For anything fired
  /// repeatedly — a picker tick, a step counter, a game loop — register it
  /// instead and play the handle:
  ///
  /// ```dart
  /// final tick = LinkHaptics.register(HapticPatterns.selection);
  /// void onItemChanged() => tick.play();
  /// ...
  /// tick.dispose();
  /// ```
  ///
  /// Returns synchronously so a handle can be built in `initState` or a field
  /// initialiser. Registration runs in the background; a [HapticHandle.play]
  /// that arrives first waits for it.
  ///
  /// [minInterval] is the floor on how often the handle will replay. It
  /// defaults to the device's own fidelity — see [HapticHandle] for the
  /// table — never to which platform it is. Pass [Duration.zero] to fire
  /// every call.
  ///
  /// Always returns a usable handle. Where the platform cannot hold a
  /// prepared pattern it falls back to [play] and reports
  /// `isPrepared == false`, so a caller never needs to branch.
  static HapticHandle register(HapticPattern pattern, {Duration? minInterval}) {
    assert(debugCheckPattern(pattern));
    return createHapticHandle(pattern, minInterval);
  }

  /// Prepare the haptic engine for playback.
  ///
  /// Reduces latency on the first play. No-op on Android, which has no engine
  /// to warm.
  static Future<void> prepare() => LinkHapticsPlatform.instance.prepare();

  /// Stop any currently playing haptic.
  ///
  /// Works regardless of [enabled], so switching haptics off can silence
  /// something already running.
  static Future<void> stop() => LinkHapticsPlatform.instance.stop();

  /// Failures already reported, so a per-frame haptic cannot flood the log.
  ///
  /// A device that cannot play something will not start being able to
  /// halfway through a session, so the second identical report carries no
  /// information. The same call failing for a *new* reason is news, and is
  /// said again.
  ///
  /// Keyed by the thing that failed rather than the sentence describing it:
  /// patterns have no names, and two different ones can read the same.
  /// An intent is its own subject, since two of them can share a pattern.
  /// Records, intents, patterns and system haptics all compare by value, and
  /// a [Set] settles a hash collision with `==`, so two distinct subjects can
  /// never collapse into one report.
  static final Set<(Object subject, String reason)> _reported = {};
  static const _maxReported = 256;

  static void _failed(
    String request,
    String reason, {
    Object? subject,
    HapticPattern? pattern,
    SystemHaptic? haptic,
  }) {
    final reporter = onFailureReport;
    final failure = HapticFailure(
      request: request,
      reason: reason,
      pattern: pattern,
      haptic: haptic,
    );

    // Throwing is never deduplicated: a swallowed second throw would be a
    // worse surprise than a repeated one.
    if (reporter == null && onFailure == HapticFailureMode.throwException) {
      throw failure;
    }

    // Bounded: where every play fails — an iPad, the web, a desktop — an app
    // generating patterns on the fly would otherwise keep one entry per
    // pattern for the life of the process. Forgetting them costs at worst a
    // repeated line.
    _forgetOtherPlatforms();
    if (_reported.length >= _maxReported) _reported.clear();
    subject ??= pattern ?? haptic ?? request;
    if (!_reported.add((subject, reason))) return;

    reportHapticFailure(onFailure, failure: failure, reporter: reporter);
  }

  /// Drops the cached [support] result so the next read queries the platform
  /// again. Only useful in tests.
  @visibleForTesting
  static void debugResetSupportCache() => _support = null;

  /// Forgets which failures have already been reported, so the next one is
  /// said again. Only useful in tests.
  @visibleForTesting
  static void debugResetFailureLog() => _reported.clear();
}
