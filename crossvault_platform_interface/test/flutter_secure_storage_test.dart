import 'dart:convert';

import 'package:crossvault_platform_interface/testing.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

Matcher throwsCode(CrossvaultErrorCode code) => throwsA(
      isA<CrossvaultException>().having((e) => e.code, 'code', code),
    );

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('FlutterSecureStorageSource', () {
    test("defaults are flutter_secure_storage's defaults", () {
      const source = FlutterSecureStorageSource();
      expect(source.accountName, 'flutter_secure_storage_service');
      expect(source.groupId, isNull);
      expect(source.sharedPreferencesName, 'FlutterSecureStorage');
      expect(
        source.preferencesKeyPrefix,
        'VGhpcyBpcyB0aGUgcHJlZml4IGZvciBhIHNlY3VyZSBzdG9yYWdlCg',
      );
      expect(source.storageNamespace, isNull);
      expect(source.webPublicKey, 'FlutterSecureStorage');
      expect(source.webUseSessionStorage, isFalse);
    });

    test('channel arguments carry every native option', () {
      expect(const FlutterSecureStorageSource().toChannelArguments(), {
        'fssAccountName': 'flutter_secure_storage_service',
        'fssGroupId': null,
        'fssSharedPreferencesName': 'FlutterSecureStorage',
        'fssPreferencesKeyPrefix':
            'VGhpcyBpcyB0aGUgcHJlZml4IGZvciBhIHNlY3VyZSBzdG9yYWdlCg',
        'fssStorageNamespace': null,
        'fssWindowsDirectory': null,
        'fssWindowsLegacyPrefix': null,
        'fssLinuxApplicationId': null,
      });
      const custom = FlutterSecureStorageSource(
        accountName: 'svc',
        groupId: 'TEAM.group',
        sharedPreferencesName: 'prefs',
        preferencesKeyPrefix: 'p',
        storageNamespace: 'ns',
        windowsDirectory: r'C:\data',
        windowsLegacyPrefix: 'app_X_',
        linuxApplicationId: 'com.example.app',
        webPublicKey: 'web',
      );
      expect(custom.toChannelArguments(), {
        'fssAccountName': 'svc',
        'fssGroupId': 'TEAM.group',
        'fssSharedPreferencesName': 'prefs',
        'fssPreferencesKeyPrefix': 'p',
        'fssStorageNamespace': 'ns',
        'fssWindowsDirectory': r'C:\data',
        'fssWindowsLegacyPrefix': 'app_X_',
        'fssLinuxApplicationId': 'com.example.app',
      });
    });

    test('empty optional strings are sent as null', () {
      const source = FlutterSecureStorageSource(
        groupId: '',
        storageNamespace: '',
        windowsDirectory: '',
        linuxApplicationId: '',
      );
      final args = source.toChannelArguments();
      expect(args['fssGroupId'], isNull);
      expect(args['fssStorageNamespace'], isNull);
      expect(args['fssWindowsDirectory'], isNull);
      expect(args['fssLinuxApplicationId'], isNull);
    });

    test('validate rejects names that cannot select a store', () {
      const FlutterSecureStorageSource().validate();
      for (final source in const [
        FlutterSecureStorageSource(accountName: ''),
        FlutterSecureStorageSource(sharedPreferencesName: ''),
        FlutterSecureStorageSource(preferencesKeyPrefix: ''),
        FlutterSecureStorageSource(webPublicKey: ''),
        FlutterSecureStorageSource(webWrapKey: 'a2V5'),
      ]) {
        expect(
            source.validate, throwsCode(CrossvaultErrorCode.invalidArgument));
      }
      const FlutterSecureStorageSource(webWrapKey: 'a2V5', webWrapKeyIv: 'aXY=')
          .validate();
    });

    test('equality and hashCode', () {
      expect(
        const FlutterSecureStorageSource(storageNamespace: 'a'),
        const FlutterSecureStorageSource(storageNamespace: 'a'),
      );
      expect(
        const FlutterSecureStorageSource(storageNamespace: 'a').hashCode,
        const FlutterSecureStorageSource(storageNamespace: 'a').hashCode,
      );
      expect(
        const FlutterSecureStorageSource(storageNamespace: 'a'),
        isNot(const FlutterSecureStorageSource(storageNamespace: 'b')),
      );
    });
  });

  group('FlutterSecureStorageData.fromChannel', () {
    test('null is an empty result', () {
      final data = FlutterSecureStorageData.fromChannel(null);
      expect(data.values, isEmpty);
      expect(data.failures, isEmpty);
    });

    test('parses strings, UTF-8 bytes and failures', () {
      final data = FlutterSecureStorageData.fromChannel({
        'values': {
          'a': '1',
          'b': Uint8List.fromList(utf8.encode('zwei \u0000 🔐')),
          'c': Uint8List.fromList([0xff, 0xfe]),
          'd': 4,
        },
        'failures': {
          'e': {'code': 'authFailed', 'message': 'needs a prompt'},
          'f': {'code': 'somethingElse'},
        },
      });
      expect(data.values, {'a': '1', 'b': 'zwei \u0000 🔐'});
      expect(data.failures.keys, unorderedEquals(['c', 'd', 'e', 'f']));
      expect(data.failures['c']!.code, CrossvaultErrorCode.dataCorrupted);
      expect(data.failures['d']!.code, CrossvaultErrorCode.dataCorrupted);
      expect(data.failures['e']!.code, CrossvaultErrorCode.authFailed);
      expect(data.failures['e']!.message, 'needs a prompt');
      expect(data.failures['f']!.code, CrossvaultErrorCode.unknown);
      expect(data.failures['f']!.platformCode, 'somethingElse');
    });

    test('rejects a result that is not a map', () {
      expect(
        () => FlutterSecureStorageData.fromChannel('nope'),
        throwsCode(CrossvaultErrorCode.unknown),
      );
    });
  });

  group('MethodChannelCrossvault', () {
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

    final platform = MethodChannelCrossvault();

    test('readFlutterSecureStorage sends the source', () async {
      respond = (_) => {
            'values': {'k': 'v'},
            'failures': <String, Object?>{},
          };
      const source = FlutterSecureStorageSource(storageNamespace: 'ns');
      final data = await platform.readFlutterSecureStorage(source);
      expect(data.values, {'k': 'v'});
      expect(calls.single.method, 'fssReadAll');
      expect(calls.single.arguments, source.toChannelArguments());
    });

    test('deleteFlutterSecureStorage sends the keys', () async {
      await platform.deleteFlutterSecureStorage(
        const FlutterSecureStorageSource(),
        ['a', 'b'],
      );
      expect(calls.single.method, 'fssDelete');
      expect(
        (calls.single.arguments as Map)['fssKeys'],
        ['a', 'b'],
      );
    });

    test('deleteFlutterSecureStorage with no keys makes no call', () async {
      await platform.deleteFlutterSecureStorage(
        const FlutterSecureStorageSource(),
        const [],
      );
      expect(calls, isEmpty);
    });

    test('maps platform errors', () async {
      respond = (_) => throw PlatformException(code: 'deviceLocked');
      await expectLater(
        platform.readFlutterSecureStorage(const FlutterSecureStorageSource()),
        throwsCode(CrossvaultErrorCode.deviceLocked),
      );
    });

    test('invalid sources fail before the channel', () async {
      await expectLater(
        platform.readFlutterSecureStorage(
          const FlutterSecureStorageSource(accountName: ''),
        ),
        throwsCode(CrossvaultErrorCode.invalidArgument),
      );
      expect(calls, isEmpty);
    });

    test('a missing implementation is unsupported', () async {
      messenger.setMockMethodCallHandler(channel, null);
      await expectLater(
        platform.readFlutterSecureStorage(const FlutterSecureStorageSource()),
        throwsCode(CrossvaultErrorCode.unsupported),
      );
    });
  });

  group('FakeCrossvaultPlatform', () {
    test('reads and deletes flutter_secure_storage values', () async {
      final fake = FakeCrossvaultPlatform();
      const source = FlutterSecureStorageSource();
      fake.flutterSecureStorage[source] = {'a': '1', 'b': '2'};
      fake.flutterSecureStorageFailures[source] = {
        'c': const CrossvaultException(CrossvaultErrorCode.authFailed),
      };
      final data = await fake.readFlutterSecureStorage(source);
      expect(data.values, {'a': '1', 'b': '2'});
      expect(data.failures.keys, ['c']);
      await fake.deleteFlutterSecureStorage(source, ['a', 'c']);
      expect(fake.flutterSecureStorage[source], {'b': '2'});
      expect(fake.flutterSecureStorageFailures[source], isEmpty);
      expect(
        fake.calls.map((c) => c.method),
        ['fssReadAll', 'fssDelete'],
      );
    });
  });
}
