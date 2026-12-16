import 'dart:convert';

import 'package:crossvault_linux/crossvault_linux.dart';
import 'package:crossvault_platform_interface/crossvault_platform_interface.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

Matcher throwsCode(CrossvaultErrorCode code) => throwsA(
      isA<CrossvaultException>().having((e) => e.code, 'code', code),
    );

Uint8List bytes(String value) => Uint8List.fromList(utf8.encode(value));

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

  test('registerWith sets the platform instance', () {
    CrossvaultLinux.registerWith();
    expect(CrossvaultPlatform.instance, isA<CrossvaultLinux>());
  });

  test('sends LinuxOptions defaults when no options are given', () async {
    await CrossvaultLinux().existsKey('k');
    expect(calls.single.method, 'existsKey');
    expect(calls.single.arguments, {
      'key': 'k',
      'namespace': null,
      'collection': 'default',
    });
  });

  test('ignores options of another platform', () async {
    await CrossvaultLinux().deleteAll(options: const WindowsOptions());
    expect(calls.single.arguments, {
      'keyPrefix': null,
      ...const LinuxOptions().toChannelArguments(),
    });
  });

  test('sends the given LinuxOptions', () async {
    await CrossvaultLinux().deleteValue(
      'k',
      options: const LinuxOptions(prefix: 'app', collection: 'session'),
    );
    expect(calls.single.method, 'deleteValue');
    expect(calls.single.arguments, {
      'key': 'k',
      'namespace': 'app',
      'collection': 'session',
    });
  });

  test('setValue sends the value as UTF-8 bytes, U+0000 included', () async {
    const value = 'a\u0000б🔐';
    await CrossvaultLinux().setValue('k', value);
    final arguments = calls.single.arguments as Map;
    expect(arguments['key'], 'k');
    expect(arguments['value'], isA<Uint8List>());
    expect(utf8.decode(arguments['value'] as Uint8List), value);
    expect(arguments['namespace'], isNull);
    expect(arguments['collection'], 'default');
  });

  test('setValue sends an empty value as empty bytes', () async {
    await CrossvaultLinux().setValue('k', '');
    expect((calls.single.arguments as Map)['value'], Uint8List(0));
  });

  test('getValue decodes bytes and keeps null for a missing key', () async {
    respond = (_) => bytes('x\u0000y');
    expect(await CrossvaultLinux().getValue('k'), 'x\u0000y');
    respond = (_) => Uint8List(0);
    expect(await CrossvaultLinux().getValue('k'), '');
    respond = (_) => null;
    expect(await CrossvaultLinux().getValue('k'), isNull);
    respond = (_) => 'plain';
    expect(await CrossvaultLinux().getValue('k'), 'plain');
  });

  test('getValue reports invalid UTF-8 as dataCorrupted', () async {
    respond = (_) => Uint8List.fromList([0xff, 0xfe]);
    await expectLater(
      CrossvaultLinux().getValue('k'),
      throwsA(
        isA<CrossvaultException>()
            .having((e) => e.code, 'code', CrossvaultErrorCode.dataCorrupted)
            .having((e) => e.unreadableKeys, 'unreadableKeys', ['k']),
      ),
    );
  });

  test('readAll sends keyPrefix, decodes values and filters', () async {
    respond = (_) => <Object?, Object?>{
          'a:1': bytes('one'),
          'a:2': bytes(''),
          'b:1': bytes('other'),
        };
    expect(await CrossvaultLinux().readAll(prefix: 'a:'), {
      'a:1': 'one',
      'a:2': '',
    });
    expect(calls.single.method, 'readAll');
    expect((calls.single.arguments as Map)['keyPrefix'], 'a:');

    respond = (_) => null;
    expect(await CrossvaultLinux().readAll(), isEmpty);
    expect((calls.last.arguments as Map).containsKey('keyPrefix'), isTrue);
  });

  test('readAll rejects a malformed map', () async {
    respond = (_) => <Object?, Object?>{1: bytes('x')};
    await expectLater(
      CrossvaultLinux().readAll(),
      throwsCode(CrossvaultErrorCode.unknown),
    );
  });

  test('native errors become CrossvaultException', () async {
    respond = (_) => throw PlatformException(
          code: 'keystoreUnavailable',
          message: 'no Secret Service',
          details: {'nativeStatus': 2, 'nativeType': 'g-dbus-error-quark'},
        );
    await expectLater(
      CrossvaultLinux().getValue('k'),
      throwsA(
        isA<CrossvaultException>()
            .having(
              (e) => e.code,
              'code',
              CrossvaultErrorCode.keystoreUnavailable,
            )
            .having((e) => e.nativeStatus, 'nativeStatus', 2)
            .having((e) => e.nativeType, 'nativeType', 'g-dbus-error-quark'),
      ),
    );
    respond = (_) => throw PlatformException(code: 'authFailed');
    await expectLater(
      CrossvaultLinux().setValue('k', 'v'),
      throwsCode(CrossvaultErrorCode.authFailed),
    );
    respond = (_) => throw PlatformException(code: 'deviceLocked');
    await expectLater(
      CrossvaultLinux().readAll(),
      throwsCode(CrossvaultErrorCode.deviceLocked),
    );
  });

  test('a missing native plugin is unsupported', () async {
    messenger.setMockMethodCallHandler(channel, null);
    await expectLater(
      CrossvaultLinux().getValue('k'),
      throwsCode(CrossvaultErrorCode.unsupported),
    );
  });

  test('invalid keys and options never reach the channel', () async {
    await expectLater(
      CrossvaultLinux().setValue('', 'v'),
      throwsCode(CrossvaultErrorCode.invalidArgument),
    );
    await expectLater(
      CrossvaultLinux().getValue(
        'k',
        options: const LinuxOptions(prefix: 'a/b'),
      ),
      throwsCode(CrossvaultErrorCode.invalidArgument),
    );
    await expectLater(
      CrossvaultLinux().readAll(
        options: const LinuxOptions(collection: 'not a collection'),
      ),
      throwsCode(CrossvaultErrorCode.invalidArgument),
    );
    expect(calls, isEmpty);
  });

  group('authentication', () {
    test(
        'setValue with requireAuthentication is unsupported and stores '
        'nothing', () async {
      for (final requirement in [
        CrossvaultAuthentication.biometricOrDeviceCredential,
        CrossvaultAuthentication.biometricOnly,
      ]) {
        await expectLater(
          CrossvaultLinux().setValue(
            'k',
            'v',
            options: LinuxOptions(requireAuthentication: requirement),
          ),
          throwsCode(CrossvaultErrorCode.unsupported),
        );
      }
      expect(calls, isEmpty);
    });

    test('requireAuthentication none and the prompt are ignored', () async {
      await CrossvaultLinux().setValue(
        'k',
        'v',
        options: const LinuxOptions(
          requireAuthentication: CrossvaultAuthentication.none,
          authenticationPrompt: AuthenticationPrompt(reason: 'r'),
        ),
      );
      expect(calls.single.method, 'setValue');
      final arguments = calls.single.arguments as Map<Object?, Object?>;
      expect(arguments.containsKey('requireAuthentication'), isFalse);
    });

    test('reads ignore requireAuthentication', () async {
      respond = (_) => bytes('v');
      expect(
        await CrossvaultLinux().getValue(
          'k',
          options: const LinuxOptions(
            requireAuthentication: CrossvaultAuthentication.biometricOnly,
          ),
        ),
        'v',
      );
    });

    test('authenticationAvailability is none without a native call', () async {
      expect(
        await CrossvaultLinux().authenticationAvailability(),
        AuthenticationAvailability.none,
      );
      expect(calls, isEmpty);
      await expectLater(
        CrossvaultLinux().authenticationAvailability(
          options: const LinuxOptions(prefix: 'bad prefix'),
        ),
        throwsCode(CrossvaultErrorCode.invalidArgument),
      );
    });
  });
}
