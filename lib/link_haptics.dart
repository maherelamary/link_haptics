/// Haptic feedback for iOS and Android, in three verbs.
///
/// ```dart
/// import 'package:link_haptics/link_haptics.dart';
///
/// // Your own waveform, on every platform.
/// await LinkHaptics.play(HapticPatterns.success);
///
/// // One platform's own constant. The type says which platform.
/// await LinkHaptics.playSystem(AndroidHaptic.toggleOn);
///
/// // A meaning: whatever this platform's arm says, with your pattern to
/// // recover with.
/// await LinkHaptics.perform(AppHaptics.saved);
/// ```
///
/// Nothing throws by default, and each verb returns a [HapticRoute] saying
/// what actually happened.
///
/// ## The two vocabularies
///
/// UIKit's generators name nine kinds of feedback; Android names twenty,
/// twelve of which iOS has no concept for, and almost none of the names
/// correspond. This package does not flatten them into a third, invented
/// taxonomy — it gives you both, and [HapticIntent] is how you pair them
/// for your own app.
///
/// ## Key types
///
/// - [LinkHaptics] — the three verbs, plus [LinkHaptics.support] and
///   the app-wide [LinkHaptics.enabled] switch
/// - [HapticPattern], [HapticEvent], [HapticParam] — a waveform you compose,
///   with intensity and sharpness that may vary over time
/// - [HapticPatterns] — a library of ready-made patterns
/// - [HapticPatternBuilder] — a fluent way to build one
/// - [IOSHaptic], [AndroidHaptic], [SystemHaptic] — each platform's own
///   constants, carrying the OS version they need
/// - [HapticIntent], [HapticArm] — what each platform does for one meaning
///   in your app: its own constant, your pattern, or nothing
/// - [HapticRoute] — what a call did: `system`, `pattern` or `none`
/// - [HapticSupport] — what this device can actually reproduce
/// - [HapticFailureMode] — log, throw or ignore a haptic that could not play
/// - [HapticHandle] — a pattern the platform holds ready, replayed cheaply
///   and no faster than the actuator can separate
/// - [Ahap] — read and write Apple's `.ahap` pattern files
/// - [LinkHapticsPlatform] — the seam to swap in tests; see
///   `package:link_haptics/testing.dart`
library;

export 'src/ahap.dart';
export 'src/haptic_event.dart';
// Each hides a helper the package calls across its own files, which Dart
// cannot make library-private.
export 'src/haptic_failure.dart' hide reportHapticFailure;
export 'src/haptic_intent.dart';
export 'src/haptic_route.dart';
export 'src/haptic_handle.dart' hide createHapticHandle;
export 'src/haptic_param.dart';
export 'src/haptic_pattern.dart';
export 'src/haptic_pattern_builder.dart';
export 'src/haptic_support.dart';
export 'src/patterns.dart';
export 'src/platform.dart';
export 'src/system_haptic.dart';
export 'src/link_haptics.dart';
