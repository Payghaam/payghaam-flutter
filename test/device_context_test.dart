import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:payghaam_flutter/src/device_context.dart';

/// The language a user picks with `user.setLanguage` has to survive every
/// profile sync. Those syncs send this context, and when it carried the
/// phone's locale the server went back to it a second after the choice.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('payghaam/methods');

  setUp(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'getDeviceContext') {
        return {'language': 'en', 'country': 'US', 'os': 'iOS'};
      }
      return null;
    });
  });

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null);
  });

  test('the chosen language wins over the native device locale', () async {
    final ctx = await DeviceContext.collect(languageOverride: 'ar');
    expect(ctx.language, 'ar');
    expect(ctx.toJson()['language'], 'ar');
  });

  test('the device locale is sent when nothing was chosen', () async {
    final ctx = await DeviceContext.collect();
    expect(ctx.language, 'en');
  });

  test('an empty override falls back to the device locale', () async {
    final ctx = await DeviceContext.collect(languageOverride: '');
    expect(ctx.language, 'en');
  });
}
