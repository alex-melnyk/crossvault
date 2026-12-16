import 'package:crossvault_platform_interface/crossvault_platform_interface.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

/// Resolves options like a platform package does.
class _IosChannel extends MethodChannelCrossvault {
  @override
  IOSOptions resolveOptions(CrossvaultOptions? options) =>
      options is IOSOptions ? options : const IOSOptions();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const channel = MethodChannel(CrossvaultChannel.name);
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  final calls = <MethodCall>[];
  Object? Function(MethodCall call) respond = (_) => null;

  setUp(() {
    calls.clear();
    respond = (_) => null;
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      return respond(call);
    });
  });

  tearDown(() => messenger.setMockMethodCallHandler(channel, null));

  test('is the default instance', () {
    expect(CrossvaultPlatform.instance, isA<MethodChannelCrossvault>());
  });

  group('payloads', () {
    final platform = _IosChannel();

    test('existsKey', () async {
      respond = (_) => true;
      expect(await platform.existsKey('k'), isTrue);
      expect(calls.single.method, 'existsKey');
      expect(calls.single.arguments, {
        'key': 'k',
        ...const IOSOptions().toChannelArguments(),
      });
    });

    test('existsKey treats null as false', () async {
      expect(await platform.existsKey('k'), isFalse);
    });

    test('getValue', () async {
      respond = (_) => 'v';
      expect(
        await platform.getValue(
          'k',
          options: const IOSOptions(service: 'svc'),
        ),
        'v',
      );
      expect(calls.single.method, 'getValue');
      expect((calls.single.arguments as Map)['service'], 'svc');
    });

    test('getValue returns null for a missing key', () async {
      expect(await platform.getValue('k'), isNull);
    });

    test('setValue sends key and value, empty value allowed', () async {
      await platform.setValue('k', '');
      expect(calls.single.method, 'setValue');
      expect(calls.single.arguments, {
        'key': 'k',
        'value': '',
        ...const IOSOptions().toChannelArguments(),
      });
    });

    test('deleteValue', () async {
      await platform.deleteValue('k');
      expect(calls.single.method, 'deleteValue');
      expect((calls.single.arguments as Map)['key'], 'k');
    });

    test('readAll sends keyPrefix and converts the map', () async {
      respond = (_) => <Object?, Object?>{'a:1': 'x', 'a:2': 'y'};
      final result = await platform.readAll(prefix: 'a:');
      expect(result, {'a:1': 'x', 'a:2': 'y'});
      expect(result, isA<Map<String, String>>());
      expect(calls.single.method, 'readAll');
      expect(calls.single.arguments, {
        'keyPrefix': 'a:',
        ...const IOSOptions().toChannelArguments(),
      });
    });

    test('readAll without prefix sends keyPrefix null', () async {
      respond = (_) => <Object?, Object?>{};
      expect(await platform.readAll(), isEmpty);
      final args = calls.single.arguments as Map;
      expect(args.containsKey('keyPrefix'), isTrue);
      expect(args['keyPrefix'], isNull);
      expect(args.containsKey('key'), isFalse);
    });

    test('readAll filters entries a native did not filter', () async {
      respond = (_) => <Object?, Object?>{'a:1': 'x', 'b:1': 'y'};
      expect(await platform.readAll(prefix: 'a:'), {'a:1': 'x'});
    });

    test('readAll treats null as empty', () async {
      expect(await platform.readAll(), isEmpty);
    });

    test('readAll rejects non-string entries', () async {
      respond = (_) => <Object?, Object?>{'a': 1};
      await expectLater(
        platform.readAll(),
        throwsA(isA<CrossvaultException>()),
      );
    });

    test('deleteAll with and without prefix', () async {
      await platform.deleteAll(prefix: 'p');
      await platform.deleteAll();
      expect(calls.map((c) => c.method), ['deleteAll', 'deleteAll']);
      expect((calls[0].arguments as Map)['keyPrefix'], 'p');
      expect((calls[1].arguments as Map)['keyPrefix'], isNull);
    });

    test('options of another platform fall back to defaults', () async {
      await platform.getValue('k', options: const AndroidOptions());
      expect(calls.single.arguments, {
        'key': 'k',
        ...const IOSOptions().toChannelArguments(),
      });
    });

    test('base class sends the given options as they are', () async {
      await MethodChannelCrossvault().getValue(
        'k',
        options: const WindowsOptions(prefix: 'ns'),
      );
      expect((calls.single.arguments as Map)['namespace'], 'ns');
      await MethodChannelCrossvault().getValue('k');
      expect(calls.last.arguments, {'key': 'k'});
    });

    test('Linux options go on the wire as namespace and collection', () async {
      await MethodChannelCrossvault().readAll(
        prefix: 'p',
        options: const LinuxOptions(prefix: 'app', collection: 'session'),
      );
      expect(calls.single.arguments, {
        'keyPrefix': 'p',
        'namespace': 'app',
        'collection': 'session',
      });
    });
  });

  group('errors', () {
    final platform = _IosChannel();

    test('PlatformException becomes CrossvaultException', () async {
      respond = (_) => throw PlatformException(
            code: 'deviceLocked',
            message: 'locked',
            details: {'nativeStatus': -25308},
          );
      await expectLater(
        platform.getValue('k'),
        throwsA(
          isA<CrossvaultException>()
              .having((e) => e.code, 'code', CrossvaultErrorCode.deviceLocked)
              .having((e) => e.nativeStatus, 'nativeStatus', -25308),
        ),
      );
    });

    test('1.x codes are mapped', () async {
      respond = (_) => throw PlatformException(code: 'KEYCHAIN_ERROR');
      await expectLater(
        platform.setValue('k', 'v'),
        throwsA(
          isA<CrossvaultException>()
              .having((e) => e.code, 'code', CrossvaultErrorCode.unknown)
              .having((e) => e.platformCode, 'platformCode', 'KEYCHAIN_ERROR'),
        ),
      );
    });

    test('every error code survives the round trip', () async {
      for (final code in CrossvaultErrorCode.values) {
        respond = (_) => throw PlatformException(code: code.wireName);
        await expectLater(
          platform.deleteValue('k'),
          throwsA(
              isA<CrossvaultException>().having((e) => e.code, 'code', code)),
        );
      }
    });

    test('missing native implementation is unsupported', () async {
      messenger.setMockMethodCallHandler(channel, null);
      await expectLater(
        platform.readAll(),
        throwsA(
          isA<CrossvaultException>()
              .having((e) => e.code, 'code', CrossvaultErrorCode.unsupported),
        ),
      );
    });

    test('empty key is rejected without a channel call', () async {
      await expectLater(
        platform.getValue(''),
        throwsA(
          isA<CrossvaultException>().having(
            (e) => e.code,
            'code',
            CrossvaultErrorCode.invalidArgument,
          ),
        ),
      );
      expect(calls, isEmpty);
    });

    test('keys with control characters are rejected', () async {
      for (final key in ['a\u0000b', 'line\nbreak', 'tab\t', 'del\u007F']) {
        await expectLater(
          platform.existsKey(key),
          throwsA(
            isA<CrossvaultException>().having(
              (e) => e.code,
              'code',
              CrossvaultErrorCode.invalidArgument,
            ),
          ),
        );
      }
      expect(calls, isEmpty);
      respond = (_) => true;
      expect(await platform.existsKey('ключ/鍵/🔑 with spaces'), isTrue);
    });

    test('invalid options are rejected without a channel call', () async {
      await expectLater(
        platform.setValue(
          'k',
          'v',
          options: const IOSOptions(synchronizable: true),
        ),
        throwsA(isA<CrossvaultException>()),
      );
      expect(calls, isEmpty);
    });
  });
}
