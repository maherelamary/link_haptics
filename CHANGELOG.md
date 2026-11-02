## 1.0.0

First release.

### Three verbs

- `play(HapticPattern)` — a waveform you compose, rendered as well as the
  device allows. Returns `HapticRoute.pattern` or `none`.
- `playSystem(SystemHaptic)` — one platform's own constant, on that platform
  only. The argument's type carries the platform, so there is no `ios:`/
  `android:` pair and no way to pass the wrong one. Never falls back.
- `perform(HapticIntent)` — a meaning: the arm you declared for this
  platform, with your pattern where a native constant could not be delivered.

None of them throws by default. Each returns a `HapticRoute` — `system`,
`pattern` or `none` — which you are free to ignore.

### Both platform vocabularies, unflattened

`IOSHaptic` names the nine kinds UIKit's impact, notification and selection
generators play. `AndroidHaptic` names the twenty playable
`HapticFeedbackConstants`, twelve of which iOS has no concept for. Almost
none of the names correspond, and this package does not invent a third
vocabulary to hide that. Every value carries the OS version its constant
arrived in, checked for you, so no caller writes a version check.

`HapticIntent` is how you pair them, in your own words. Each arm is a
statement — a native constant, a pattern chosen on purpose, or silence:

```dart
static const saved = HapticIntent(
  ios: HapticArm.native(IOSHaptic.notificationSuccess),
  android: HapticArm.native(AndroidHaptic.confirm),  // needs API 30
  pattern: HapticPatterns.success,                    // recovery below that
);

static const caution = HapticIntent(
  ios: HapticArm.native(IOSHaptic.notificationWarning),
  android: HapticArm.pattern(),   // Android names no warning
  pattern: HapticPatterns.warning,
);
```

The pattern is a **recovery, not a substitute**: it covers a constant you
asked for and did not get, and `HapticArm.silent()` means that platform plays
nothing on purpose.

### Patterns

- `HapticPattern` from transient and continuous events, with intensity and
  sharpness that may follow curves over the life of an event.
- `HapticPatternBuilder` for building one fluently, and `HapticPatterns` for
  nineteen ready-made ones.
- Composition with `then`, `overlay`, `repeat`, `scaled` and the `+` and `|`
  operators.
- Values are checked rather than quietly clamped. An intensity or sharpness
  outside 0.0–1.0 in a `const` pattern does not compile, and one computed at
  runtime — `0.9 * 1.4`, say — fails an assert in debug builds, so clamp
  computed values yourself. Negative delays, rumbles with no length and
  empty or out-of-order curves fail an assert when played or registered.
  `.ahap` files are clamped as they are read, so they never trip these.
- `Ahap.decode` / `encode` / `loadAsset` read and write Apple's `.ahap`
  format, so patterns can be authored in design tools — and `encode` doubles
  as pattern serialisation.

### Registered handles

`register(pattern)` returns a `HapticHandle` synchronously, so it can be a
field initialiser. The platform holds the pattern ready, for anything replayed
often: a picker tick, a scrub bar, a game loop. A handle will not replay
faster than `minInterval`, which defaults to what the device's actuator can
separate, and falls back to `play` if the platform loses its registration.

### Knowing what happened

- `support` reports what the device can actually reproduce, in one vocabulary
  both platforms answer in: `HapticFidelity.full`, `intensity`, `rhythm` or
  `none`, plus `supportsContinuous`.
- `enabled` is an app-wide switch, so a "Haptics" setting needs no guard at
  any call site.
- `onFailure` decides what happens when a haptic could not be delivered:
  `silent`, `log` or `throwException`. Defaults to logging while debugging
  and silence in release. `onFailureReport` sends failures to a logger or
  crash reporter of your own instead. Each distinct failure is reported once.
- `package:link_haptics/testing.dart` ships `FakeHapticsPlatform`, which
  plays nothing and records everything — patterns, constants, intents,
  registrations — so an app can assert on its own haptics without a method
  channel, including on devices less capable than the one running the test.

### What may change in minor releases

- `IOSHaptic` and `AndroidHaptic` gain new constants as the platforms add
  them, so a switch over their values needs a wildcard. `SystemHaptic` is
  sealed, so a switch over the platform stays exhaustive.
- `LinkHapticsPlatform` may gain methods, each with a default built on
  the existing ones; existing signatures do not change. Extend it, or
  `FakeHapticsPlatform`, rather than implementing it.
- The value types — `HapticPattern`, `HapticIntent`, `HapticPatternBuilder`,
  `HapticFailure`, `NativeResult` — are `final`. Add builder steps with an
  extension.

### Rendering

Android walks a capability ladder, picking the best rendering the hardware can
actually play: intensity/sharpness envelopes on API 36 hardware, vendor-tuned
composition primitives on API 30+, a sampled amplitude waveform on API 26+,
and an on/off waveform or the legacy call below that. Transients are widened
on the on/off path, where a rotating mass needs tens of milliseconds to spin
up at all.
The user's Touch feedback switch is honoured on every release: Android 13 and
later apply it themselves, and on Android 12 and older the plugin checks it,
returning `none` without reporting a failure or falling back to a pattern.

iOS renders through Core Haptics, falling back to UIKit feedback generators on
devices without it. Intensity, sharpness and parameter curves all survive the
Core Haptics path.

### Requirements

iOS 15, Android 7 (API 24) — the floors Flutter itself uses, so depending on
this package raises neither. Flutter 3.47 or later.
