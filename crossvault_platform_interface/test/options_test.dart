// Deprecated values are tested on purpose.
// ignore_for_file: deprecated_member_use_from_same_package

import 'package:crossvault_platform_interface/crossvault_platform_interface.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';

Matcher throwsInvalidArgument() => throwsA(
      isA<CrossvaultException>().having(
        (e) => e.code,
        'code',
        CrossvaultErrorCode.invalidArgument,
      ),
    );

void main() {
  group('IOSOptions', () {
    test('defaults and channel arguments', () {
      const options = IOSOptions();
      expect(options.toChannelArguments(), {
        'service': 'io.alexmelnyk.crossvault',
        'accessGroup': null,
        'accessibility': 'afterFirstUnlockThisDeviceOnly',
        'synchronizable': false,
      });
      options.validate();
    });

    test('custom values', () {
      const options = IOSOptions(
        service: 'flutter_secure_storage_service',
        accessGroup: 'TEAM.group',
        accessibility: IOSAccessibility.whenUnlocked,
        synchronizable: true,
      );
      expect(options.toChannelArguments(), {
        'service': 'flutter_secure_storage_service',
        'accessGroup': 'TEAM.group',
        'accessibility': 'whenUnlocked',
        'synchronizable': true,
      });
    });

    test('merge keeps fields the override does not set', () {
      const base = IOSOptions(
        service: 'svc',
        accessGroup: 'group',
        accessibility: IOSAccessibility.whenUnlockedThisDeviceOnly,
      );
      final merged = base.merge(const IOSOptions(synchronizable: false));
      expect(merged.service, 'svc');
      expect(merged.accessGroup, 'group');
      expect(merged.accessibility, IOSAccessibility.whenUnlockedThisDeviceOnly);
      expect(merged.synchronizable, isFalse);
    });

    test('merge lets set fields win', () {
      const base = IOSOptions(accessGroup: 'a', synchronizable: false);
      final merged = base.merge(
        const IOSOptions(
          accessGroup: 'b',
          synchronizable: true,
          accessibility: IOSAccessibility.whenUnlocked,
        ),
      );
      expect(merged.accessGroup, 'b');
      expect(merged.synchronizable, isTrue);
      expect(merged.accessibility, IOSAccessibility.whenUnlocked);
    });

    test('merge with null or another platform returns this', () {
      const base = IOSOptions(accessGroup: 'a');
      expect(base.merge(null), same(base));
      expect(base.merge(const AndroidOptions()), same(base));
    });

    test('rejects sync with a ThisDeviceOnly class', () {
      expect(
        () => const IOSOptions(synchronizable: true).validate(),
        throwsInvalidArgument(),
      );
      const IOSOptions(
        synchronizable: true,
        accessibility: IOSAccessibility.afterFirstUnlock,
      ).validate();
    });

    test('rejects an empty service', () {
      expect(
        () => const IOSOptions(service: '').validate(),
        throwsInvalidArgument(),
      );
    });

    test('equality', () {
      expect(const IOSOptions(),
          const IOSOptions(service: IOSOptions.defaultService));
      expect(const IOSOptions().hashCode, const IOSOptions().hashCode);
      expect(const IOSOptions() == const IOSOptions(accessGroup: 'x'), isFalse);
    });

    test('ThisDeviceOnly detection', () {
      expect(IOSAccessibility.afterFirstUnlockThisDeviceOnly.isThisDeviceOnly,
          isTrue);
      expect(IOSAccessibility.whenPasscodeSetThisDeviceOnly.isThisDeviceOnly,
          isTrue);
      expect(IOSAccessibility.alwaysThisDeviceOnly.isThisDeviceOnly, isTrue);
      expect(IOSAccessibility.afterFirstUnlock.isThisDeviceOnly, isFalse);
      expect(IOSAccessibility.always.isThisDeviceOnly, isFalse);
    });
  });

  group('MacOSOptions', () {
    test('defaults and channel arguments', () {
      expect(const MacOSOptions().toChannelArguments(), {
        'service': 'io.alexmelnyk.crossvault',
        'accessGroup': null,
        'accessibility': 'afterFirstUnlockThisDeviceOnly',
        'synchronizable': false,
        'useDataProtectionKeychain': true,
        'migrateFromFileKeychain': true,
      });
    });

    test('merge', () {
      const base = MacOSOptions(
        service: 'svc',
        useDataProtectionKeychain: false,
      );
      final merged = base.merge(
        const MacOSOptions(migrateFromFileKeychain: false),
      );
      expect(merged.service, 'svc');
      expect(merged.useDataProtectionKeychain, isFalse);
      expect(merged.migrateFromFileKeychain, isFalse);
      expect(base.merge(const IOSOptions()), same(base));
    });

    test('validation', () {
      expect(
        () => const MacOSOptions(synchronizable: true).validate(),
        throwsInvalidArgument(),
      );
      expect(
        () => const MacOSOptions(
          synchronizable: true,
          accessibility: MacOSAccessibility.afterFirstUnlock,
          useDataProtectionKeychain: false,
        ).validate(),
        throwsInvalidArgument(),
      );
      const MacOSOptions(
        synchronizable: true,
        accessibility: MacOSAccessibility.afterFirstUnlock,
      ).validate();
    });
  });

  group('AndroidOptions', () {
    test('defaults and channel arguments', () {
      expect(const AndroidOptions().toChannelArguments(), {
        'sharedPreferencesName': 'crossvault_secure_storage',
        'resetOnError': false,
        'backend': 'keystore',
        'migrateFromEncryptedSharedPreferences': true,
      });
    });

    test('resetOnError defaults to false', () {
      expect(const AndroidOptions().resetOnError, isFalse);
    });

    test('merge', () {
      const base =
          AndroidOptions(sharedPreferencesName: 'a', resetOnError: true);
      final merged = base.merge(
        const AndroidOptions(
            backend: AndroidStorageBackend.encryptedSharedPreferences),
      );
      expect(merged.sharedPreferencesName, 'a');
      expect(merged.resetOnError, isTrue);
      expect(merged.backend, AndroidStorageBackend.encryptedSharedPreferences);
    });

    test('validation', () {
      for (final bad in ['', 'a/b', 'a b', '../x']) {
        expect(
          () => AndroidOptions(sharedPreferencesName: bad).validate(),
          throwsInvalidArgument(),
          reason: bad,
        );
      }
      const AndroidOptions(sharedPreferencesName: 'My_store-1.v2').validate();
    });
  });

  group('WindowsOptions', () {
    test('defaults and channel arguments', () {
      expect(const WindowsOptions().toChannelArguments(), {
        'namespace': 'crossvault',
        'backend': 'dpapiFile',
        'migrateFromCredentialManager': true,
        'storageDirectory': null,
        'persist': 'localMachine',
        'useTPM': false,
      });
    });

    test('merge', () {
      const base = WindowsOptions(prefix: 'app', storageDirectory: r'C:\data');
      final merged = base.merge(const WindowsOptions(useTPM: true));
      expect(merged.prefix, 'app');
      expect(merged.storageDirectory, r'C:\data');
      expect(merged.useTPM, isTrue);
      expect(merged.backend, WindowsStorageBackend.dpapiFile);
    });

    test('rejects enterprise persistence', () {
      expect(
        () =>
            const WindowsOptions(persist: WindowsPersist.enterprise).validate(),
        throwsInvalidArgument(),
      );
    });

    test('rejects bad namespace and relative directory', () {
      expect(
        () => const WindowsOptions(prefix: r'a\b').validate(),
        throwsInvalidArgument(),
      );
      expect(
        () => const WindowsOptions(storageDirectory: r'data\vault').validate(),
        throwsInvalidArgument(),
      );
      const WindowsOptions(storageDirectory: r'D:\vault').validate();
      const WindowsOptions(storageDirectory: r'\\server\share').validate();
    });
  });

  group('WebOptions', () {
    test('defaults, merge and channel arguments', () {
      expect(const WebOptions().prefix, 'crossvault');
      expect(const WebOptions().toChannelArguments(), {
        'namespace': 'crossvault',
      });
      expect(
        const WebOptions(prefix: 'a').merge(const WebOptions()).prefix,
        'a',
      );
      expect(
        const WebOptions(prefix: 'a').merge(const WebOptions(prefix: 'b')),
        const WebOptions(prefix: 'b'),
      );
      expect(
        const WebOptions(prefix: 'a').merge(const WindowsOptions()),
        const WebOptions(prefix: 'a'),
      );
    });

    test('validation', () {
      for (final bad in ['', 'a/b', 'a b', 'a:b']) {
        expect(
          () => WebOptions(prefix: bad).validate(),
          throwsInvalidArgument(),
          reason: bad,
        );
      }
      const WebOptions(prefix: 'My_store-1.v2').validate();
    });
  });

  group('CrossvaultConfig', () {
    test('optionsFor picks the platform', () {
      const config = CrossvaultConfig(
        ios: IOSOptions(),
        macos: MacOSOptions(),
        android: AndroidOptions(),
        windows: WindowsOptions(),
      );
      expect(config.optionsFor(TargetPlatform.iOS), isA<IOSOptions>());
      expect(config.optionsFor(TargetPlatform.macOS), isA<MacOSOptions>());
      expect(config.optionsFor(TargetPlatform.android), isA<AndroidOptions>());
      expect(config.optionsFor(TargetPlatform.windows), isA<WindowsOptions>());
      expect(config.optionsFor(TargetPlatform.linux), isNull);
    });

    test('optionsFor picks web options on the web, whatever the OS', () {
      const config = CrossvaultConfig(
        windows: WindowsOptions(prefix: 'w'),
        web: WebOptions(prefix: 'b'),
      );
      expect(
        config.optionsFor(TargetPlatform.windows, isWeb: true),
        const WebOptions(prefix: 'b'),
      );
      expect(
        config.optionsFor(TargetPlatform.windows),
        isA<WindowsOptions>(),
      );
      expect(
        const CrossvaultConfig().optionsFor(TargetPlatform.iOS, isWeb: true),
        isNull,
      );
    });

    test('merge keeps web options', () {
      final merged = const CrossvaultConfig(web: WebOptions(prefix: 'a'))
          .merge(const CrossvaultConfig(ios: IOSOptions()));
      expect(merged.web!.prefix, 'a');
      expect(
        const CrossvaultConfig(web: WebOptions(prefix: 'a'))
            .merge(const CrossvaultConfig(web: WebOptions(prefix: 'b')))
            .web!
            .prefix,
        'b',
      );
    });

    test('merge is field by field', () {
      const global = CrossvaultConfig(
        ios: IOSOptions(service: 'svc', accessGroup: 'g'),
        android: AndroidOptions(sharedPreferencesName: 'store'),
      );
      final merged = global.merge(
        const CrossvaultConfig(
          ios: IOSOptions(accessibility: IOSAccessibility.whenUnlocked),
          windows: WindowsOptions(prefix: 'w'),
        ),
      );
      expect(merged.ios!.service, 'svc');
      expect(merged.ios!.accessGroup, 'g');
      expect(merged.ios!.accessibility, IOSAccessibility.whenUnlocked);
      expect(merged.android!.sharedPreferencesName, 'store');
      expect(merged.windows!.prefix, 'w');
      expect(merged.macos, isNull);
      expect(global.merge(null), same(global));
    });
  });
}
