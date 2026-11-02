import 'package:link_haptics/link_haptics.dart';
import 'package:flutter_test/flutter_test.dart';

/// Kept in a file of its own: the point is a read made before any binding
/// exists, and every other test file creates one first.
void main() {
  test('support read before the binding exists is asked again after', () async {
    // As at the top of main(), before WidgetsFlutterBinding.ensureInitialized.
    expect(await LinkHaptics.support, HapticSupport.unsupported);

    TestWidgetsFlutterBinding.ensureInitialized();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(MethodChannelHaptics.channel, (call) async {
          if (call.method != 'support') return null;
          return {'fidelity': 'full', 'continuous': true};
        });

    expect((await LinkHaptics.support).fidelity, HapticFidelity.full);
  });
}
