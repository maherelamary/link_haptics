// Runs in a browser only: flutter test --platform chrome test/web_test.dart
@TestOn('browser')
library;

import 'package:flutter/services.dart';
import 'package:link_haptics/link_haptics.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const channel = MethodChannel('link_haptics');
  final log = <String>[];

  // Mocked because, under `flutter test --platform chrome`, a channel call
  // nothing answers never completes. A real web app gets a
  // MissingPluginException instead.
  setUp(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
          log.add(call.method);
          return call.method == 'register' ? 7 : null;
        });
  });

  tearDown(() {
    log.clear();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null);
  });

  test('register skips the stale release rather than throwing', () async {
    // RootIsolateToken.instance throws on the web, so asking it would break
    // the seam's promise that register never throws.
    final id = await MethodChannelHaptics().register(HapticPatterns.lightTap);

    expect(id, 7);
    expect(log, ['register']);
  });
}
