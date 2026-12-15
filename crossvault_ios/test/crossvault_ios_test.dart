import 'package:crossvault_ios/crossvault_ios.dart';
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
    CrossvaultIos.registerWith();
    expect(CrossvaultPlatform.instance, isA<CrossvaultIos>());
  });

  test('sends IOSOptions defaults when no options are given', () async {
    await CrossvaultIos().getValue('k');
    expect(calls.single.arguments, {
      'key': 'k',
      ...const IOSOptions().toChannelArguments(),
    });
    expect((calls.single.arguments as Map).containsKey('service'), isTrue);
  });

  test('ignores options of another platform', () async {
    await CrossvaultIos().deleteAll(options: const _Other());
    expect(calls.single.arguments, {
      'keyPrefix': null,
      ...const IOSOptions().toChannelArguments(),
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
