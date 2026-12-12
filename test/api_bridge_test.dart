import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:payghaam_flutter/src/api_bridge.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('payghaam/methods');

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null);
  });

  test('clearIdentity hands native the anonymousId Dart rotated to', () async {
    // Both native plugins read this exact key. If it is missing, native mints
    // its own id and the push token moves to a guest no later login names.
    final calls = <MethodCall>[];
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      return null;
    });

    await ApiBridge().clearIdentity(anonymousId: 'anon-after-logout');

    expect(calls, hasLength(1));
    expect(calls.single.method, 'apiClearIdentity');
    expect(calls.single.arguments, {'anonymousId': 'anon-after-logout'});
  });

  test('clearIdentity is a no-op where there is no native plugin', () async {
    await ApiBridge().clearIdentity(anonymousId: 'anon');
  });
}
