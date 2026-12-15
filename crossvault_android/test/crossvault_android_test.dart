import 'package:crossvault_android/crossvault_android.dart';
import 'package:crossvault_platform_interface/crossvault_platform_interface.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const channel = MethodChannel(CrossvaultChannel.name);
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  final calls = <MethodCall>[];

  setUp(() {
    calls.clear();
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      return null;
    });
  });

  tearDown(() => messenger.setMockMethodCallHandler(channel, null));

  test('registerWith sets the platform instance', () {
    CrossvaultAndroid.registerWith();
    expect(CrossvaultPlatform.instance, isA<CrossvaultAndroid>());
  });

  test('sends AndroidOptions defaults when no options are given', () async {
    await CrossvaultAndroid().getValue('k');
    expect(calls.single.arguments, {
      'key': 'k',
      ...const AndroidOptions().toChannelArguments(),
    });
    expect((calls.single.arguments as Map).containsKey('sharedPreferencesName'),
        isTrue);
  });

  test('ignores options of another platform', () async {
    await CrossvaultAndroid().deleteAll(options: const _Other());
    expect(calls.single.arguments, {
      'keyPrefix': null,
      ...const AndroidOptions().toChannelArguments(),
    });
  });
}

class _Other extends CrossvaultOptions {
  const _Other();

  @override
  CrossvaultOptions merge(CrossvaultOptions? other) => this;

  @override
  Map<String, Object?> toChannelArguments() => {'other': true};
}
