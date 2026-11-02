import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import 'haptic_intent.dart';
import 'haptic_pattern.dart';
import 'haptic_support.dart';
import 'system_haptic.dart';

/// What the platform did with one request.
///
/// Carries the reason rather than an error, because "this device cannot do
/// that" is an answer, not a fault. [LinkHaptics.onFailure] decides whether
/// the reason is ignored, logged or thrown.
@immutable
final class NativeResult {
  const NativeResult.played()
    : played = true,
      reason = '',
      registrationLost = false,
      silenced = false;

  const NativeResult.failed(this.reason, {this.registrationLost = false})
    : played = false,
      silenced = false;

  /// Nothing played because the user switched haptics off on the device.
  const NativeResult.silenced(this.reason)
    : played = false,
      registrationLost = false,
      silenced = true;

  /// Whether a haptic actually reached the actuator.
  final bool played;

  /// Why it did not, in the platform's own terms — `requires API 34, device
  /// is 31`, `no vibrator on this device`. Empty when [played].
  final String reason;

  /// Whether the platform no longer holds the registration that was asked
  /// for, as opposed to holding it and failing to play it.
  ///
  /// Only ever set by [LinkHapticsPlatform.playRegistered]. The difference
  /// matters to a [HapticHandle]: a registration that is gone should be
  /// forgotten, while an engine that would not play this time should be tried
  /// again rather than costing the handle its registration for the rest of
  /// the session.
  final bool registrationLost;

  /// Whether the user's own setting kept this from playing — Android's
  /// Touch feedback switch, on releases that leave honouring it to the app.
  ///
  /// Not a failure: like [LinkHaptics.enabled], it is someone getting
  /// exactly what they asked for. So it is never reported, and an intent
  /// does not reach for its pattern, which would play through the setting.
  final bool silenced;
}

/// The seam between [LinkHaptics] and the device.
///
/// [LinkHaptics] is a thin facade: it holds the policy — the app-wide
/// switch, empty patterns, intent resolution, the failure mode — and hands
/// everything else to [instance]. Swapping the instance makes every haptic
/// call an app makes observable without going near a method channel:
///
/// ```dart
/// import 'package:link_haptics/testing.dart';
///
/// final haptics = FakeHapticsPlatform();
///
/// setUp(() => LinkHapticsPlatform.instance = haptics);
/// tearDown(LinkHapticsPlatform.reset);
/// ```
///
/// This is deliberately *not* a federated `plugin_platform_interface`. There
/// are two platforms and one implementation of each; a package split would
/// cost a lockstep release every time and buy nothing this seam does not.
///
/// Nothing here throws, with one exception: [querySupport] may, while it has
/// no answer yet. A device that cannot do something says so in a
/// [NativeResult], which is what lets the public API stay predictable.
///
/// ## Extending it
///
/// **Extend this class, or [FakeHapticsPlatform] — don't implement it.**
/// The seam will grow as the package does, and it grows by these rules:
///
/// - A minor release may **add** a method, always with a default
///   implementation built on the methods already here. A class that
///   extends keeps compiling and keeps working.
/// - A minor release never changes the signature of a method that exists.
///   Doing so would break every override, so it waits for a major release.
///
/// Two consequences worth knowing:
///
/// - A class that `implements` this one — a mocktail or mockito mock, say —
///   has no defaults to inherit, so an added method will stop it compiling.
///   Prefer [FakeHapticsPlatform], which records everything already.
/// - A wrapper that forwards to another platform, such as a tracer, inherits
///   the default for an added method rather than forwarding it. That still
///   works, but bypasses the wrapped platform; override the new method to
///   forward it. The changelog names every method added.
abstract class LinkHapticsPlatform {
  LinkHapticsPlatform();

  /// The implementation every [LinkHaptics] call goes through.
  ///
  /// Assign a substitute in a test, and call [reset] afterwards.
  static LinkHapticsPlatform instance = MethodChannelHaptics();

  /// Restores the real, channel-backed implementation.
  static void reset() => instance = MethodChannelHaptics();

  /// What this device can reproduce.
  ///
  /// Report [HapticSupport.unsupported] for a device or platform that cannot
  /// play — that is an answer, and [LinkHaptics.support] caches it. Throw
  /// only when there is no answer *yet*, such as before the Flutter binding
  /// exists: [LinkHaptics.support] then reports unsupported for that read
  /// and asks again on the next.
  Future<HapticSupport> querySupport();

  /// Render a pattern through the synthesiser.
  Future<NativeResult> play(HapticPattern pattern);

  /// Play one of the platform's own constants.
  ///
  /// The caller has already checked that [haptic] belongs to this platform;
  /// the version check happens natively, where the answer is.
  ///
  /// [requirePerceptible] decides whether a device that may accept the
  /// constant without actually rendering it should be refused. `perform` sets
  /// it, because it carries a pattern that is known to work. `playSystem`
  /// does not: it was asked for this exact constant, and the vendor tuned it
  /// for this hardware.
  Future<NativeResult> playSystem(
    SystemHaptic haptic, {
    required bool requirePerceptible,
  });

  /// Prepare a pattern for replay, returning its id, or null when this
  /// platform cannot hold one.
  Future<int?> register(HapticPattern pattern);

  /// Replay a pattern prepared by [register].
  ///
  /// Reports a lost registration — a rebuilt engine, a detached plugin —
  /// rather than succeeding silently, which is what lets [HapticHandle] fall
  /// back to sending the pattern the long way.
  Future<NativeResult> playRegistered(int id);

  /// Release a pattern prepared by [register].
  Future<void> unregister(int id);

  /// Warm the haptic engine.
  Future<void> prepare();

  /// Stop whatever is playing.
  Future<void> stop();

  /// Told about every intent handed to [LinkHaptics.perform], before it
  /// is routed and before [LinkHaptics.enabled] is consulted.
  ///
  /// Nothing on a device needs this — the arm has already been resolved into
  /// a `play` or a `playSystem` by the time anything reaches the actuator.
  /// It exists so a test double can assert on the *meaning* an app asked for
  /// rather than reconstructing it from what the arm happened to resolve to.
  /// See [FakeHapticsPlatform.intents].
  void noteIntent(HapticIntent intent) {}
}

/// The real implementation: one method channel, shared by both platforms.
final class MethodChannelHaptics extends LinkHapticsPlatform {
  /// The channel both the Kotlin and Swift sides listen on.
  static const channel = MethodChannel('link_haptics');

  @override
  Future<HapticSupport> querySupport() async {
    try {
      final raw = await channel.invokeMapMethod<String, Object?>('support');
      return raw == null
          ? HapticSupport.unsupported
          : HapticSupport.fromMap(raw);
    } on MissingPluginException {
      // Web, desktop, a test with no mock: no implementation, and there
      // never will be one in this run. An answer, so it is cached.
      return HapticSupport.unsupported;
    } on PlatformException {
      // The platform answered, with an error. Asking again would get the
      // same, so it is an answer too.
      return HapticSupport.unsupported;
    }
    // Anything else is not an answer about the device — above all a channel
    // used before the binding exists. It propagates so that
    // LinkHaptics.support reads it as "not yet" and asks again.
  }

  @override
  Future<NativeResult> play(HapticPattern pattern) =>
      _ask('play', {'events': pattern.events.map((e) => e.toMap()).toList()});

  @override
  Future<NativeResult> playSystem(
    SystemHaptic haptic, {
    required bool requirePerceptible,
  }) => _ask('playSystem', {
    'name': haptic.name,
    'minimumVersion': haptic.minimumVersion,
    'requirePerceptible': requirePerceptible,
  });

  /// Both renderers answer `{played: bool, reason: String}`, so one helper
  /// covers them. A missing implementation — desktop, web, a test with no
  /// mock — reads as a device that cannot do it, which is accurate.
  Future<NativeResult> _ask(
    String method,
    Map<String, Object?> arguments,
  ) async {
    try {
      final raw = await channel.invokeMapMethod<String, Object?>(
        method,
        arguments,
      );
      if (raw == null) {
        return const NativeResult.failed('the platform gave no answer');
      }
      if (raw['played'] == true) return const NativeResult.played();
      final reason =
          (raw['reason'] as String?) ?? 'the platform did not say why';
      if (raw['silenced'] == true) return NativeResult.silenced(reason);
      return NativeResult.failed(
        reason,
        registrationLost: raw['registrationLost'] == true,
      );
    } on MissingPluginException {
      return const NativeResult.failed(
        'no haptics implementation on this platform',
      );
    } catch (error) {
      return NativeResult.failed('$error');
    }
  }

  /// Completes once the platform has dropped registrations left by an
  /// earlier root isolate. Started by the first [register], once per
  /// instance.
  Future<void>? _staleReleased;

  /// A hot restart replaces the root isolate but not the native plugin, so
  /// every registration the old isolate made is still held there, with no
  /// handle left to release it. Nothing this instance registered can be
  /// among them, since this runs before its first registration. A handle
  /// tied to another instance that loses its registration here falls back
  /// to sending the pattern, as it does for any lost registration.
  ///
  /// Only the root isolate releases. A background isolate shares the
  /// engine, and so the plugin, with a root isolate that is still running,
  /// and clearing from there would take the root's live registrations.
  ///
  /// Tried once and never again, deliberately — even when it fails because
  /// a handle was created before the binding existed. The registration
  /// right behind it can still succeed, if the binding comes up in between
  /// (a handle read just before `runApp`, with no `await` between them).
  /// A retry at the next [register] would then delete that live
  /// registration. Not retrying costs only this: after a hot restart, in
  /// debug, the previous run's patterns stay held natively.
  ///
  /// Skipped on the web, where there is no native side holding anything and
  /// `RootIsolateToken.instance` throws rather than answering.
  Future<void> _releaseStale() async {
    if (kIsWeb || RootIsolateToken.instance == null) return;
    try {
      await channel.invokeMethod<void>('unregisterAll');
    } catch (_) {
      // Registering still works; the old patterns just stay. See above.
    }
  }

  @override
  Future<int?> register(HapticPattern pattern) async {
    await (_staleReleased ??= _releaseStale());
    try {
      return await channel.invokeMethod<int>('register', {
        'events': pattern.events.map((e) => e.toMap()).toList(),
      });
    } catch (_) {
      return null;
    }
  }

  @override
  Future<NativeResult> playRegistered(int id) =>
      _ask('playRegistered', {'id': id});

  @override
  Future<void> unregister(int id) async {
    try {
      await channel.invokeMethod<void>('unregister', {'id': id});
    } catch (_) {
      // Silent fail
    }
  }

  @override
  Future<void> prepare() async {
    try {
      await channel.invokeMethod<void>('prepare');
    } catch (_) {
      // Silent fail
    }
  }

  @override
  Future<void> stop() async {
    try {
      await channel.invokeMethod<void>('stop');
    } catch (_) {
      // Silent fail
    }
  }
}
