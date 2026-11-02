/// Test doubles for `package:link_haptics`.
///
/// Kept out of the main library so the production surface stays the API an
/// app actually calls. Import it only from tests:
///
/// ```dart
/// import 'package:link_haptics/link_haptics.dart';
/// import 'package:link_haptics/testing.dart';
///
/// setUp(() => LinkHapticsPlatform.instance = FakeHapticsPlatform());
/// tearDown(LinkHapticsPlatform.reset);
/// ```
library;

export 'src/testing/fake_haptics_platform.dart';
