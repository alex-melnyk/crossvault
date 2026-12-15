import 'package:crossvault_platform_interface/crossvault_platform_interface.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('CrossvaultErrorCode.fromWire', () {
    test('maps every wire name to its code', () {
      for (final code in CrossvaultErrorCode.values) {
        expect(CrossvaultErrorCode.fromWire(code.wireName), code);
      }
    });

    test('wire names are the documented strings', () {
      expect(
        CrossvaultErrorCode.values.map((c) => c.wireName).toList(),
        [
          'itemNotFound',
          'authFailed',
          'deviceLocked',
          'keystoreUnavailable',
          'keyInvalidated',
          'dataCorrupted',
          'storageFull',
          'valueTooLarge',
          'missingEntitlement',
          'invalidArgument',
          'unsupported',
          'unknown',
        ],
      );
    });

    test('maps 1.x codes', () {
      expect(
        CrossvaultErrorCode.fromWire('INVALID_ARGUMENT'),
        CrossvaultErrorCode.invalidArgument,
      );
      for (final legacy in [
        'KEYCHAIN_ERROR',
        'STORAGE_ERROR',
        'CREDENTIAL_ERROR',
      ]) {
        expect(
            CrossvaultErrorCode.fromWire(legacy), CrossvaultErrorCode.unknown);
      }
    });

    test('maps unknown and null codes to unknown', () {
      expect(CrossvaultErrorCode.fromWire('nope'), CrossvaultErrorCode.unknown);
      expect(CrossvaultErrorCode.fromWire(null), CrossvaultErrorCode.unknown);
      expect(
        CrossvaultErrorCode.fromWire('DEVICELOCKED'),
        CrossvaultErrorCode.unknown,
      );
    });
  });

  group('CrossvaultException.fromPlatformException', () {
    test('keeps code, message and details', () {
      final e = CrossvaultException.fromPlatformException(
        PlatformException(
          code: 'deviceLocked',
          message: 'locked',
          details: {
            CrossvaultChannel.detailNativeStatus: -25308,
            CrossvaultChannel.detailNativeType: 'OSStatus',
          },
        ),
      );
      expect(e.code, CrossvaultErrorCode.deviceLocked);
      expect(e.message, 'locked');
      expect(e.platformCode, 'deviceLocked');
      expect(e.nativeStatus, -25308);
      expect(e.nativeType, 'OSStatus');
      expect(e.unreadableKeys, isEmpty);
      expect(e.storeReset, isFalse);
      expect(e.toString(), contains('deviceLocked'));
      expect(e.toString(), contains('-25308'));
    });

    test('reads unreadableKeys and storeReset', () {
      final e = CrossvaultException.fromPlatformException(
        PlatformException(
          code: 'dataCorrupted',
          details: {
            CrossvaultChannel.detailUnreadableKeys: ['a', 'b'],
            CrossvaultChannel.detailStoreReset: true,
          },
        ),
      );
      expect(e.code, CrossvaultErrorCode.dataCorrupted);
      expect(e.unreadableKeys, ['a', 'b']);
      expect(e.storeReset, isTrue);
    });

    test('ignores details that are not a map', () {
      final e = CrossvaultException.fromPlatformException(
        PlatformException(
            code: 'STORAGE_ERROR', details: 'java.io.IOException'),
      );
      expect(e.code, CrossvaultErrorCode.unknown);
      expect(e.platformCode, 'STORAGE_ERROR');
      expect(e.details, 'java.io.IOException');
      expect(e.nativeStatus, isNull);
    });

    test('missing plugin is unsupported', () {
      final e = CrossvaultException.fromMissingPlugin(
        MissingPluginException('none'),
      );
      expect(e.code, CrossvaultErrorCode.unsupported);
    });
  });
}
