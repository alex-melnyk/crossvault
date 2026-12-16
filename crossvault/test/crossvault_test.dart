import 'package:crossvault/crossvault.dart';
import 'package:crossvault_platform_interface/testing.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

/// A platform that does not extend MethodChannelCrossvault and leaks raw
/// exceptions, to check the app-facing layer normalizes them.
class _LeakyPlatform extends FakeCrossvaultPlatform {
  Object? throwOnGet;

  @override
  Future<String?> getValue(String key, {CrossvaultOptions? options}) async {
    final error = throwOnGet;
    if (error != null) throw error;
    return super.getValue(key, options: options);
  }
}

class _OldPlatform extends CrossvaultPlatform {}

void main() {
  late FakeCrossvaultPlatform fake;
  late Crossvault vault;

  setUp(() {
    Crossvault.reset();
    fake = FakeCrossvaultPlatform();
    CrossvaultPlatform.instance = fake;
    vault = Crossvault();
  });

  tearDown(() {
    Crossvault.reset();
    debugDefaultTargetPlatformOverride = null;
  });

  group('operations', () {
    test('set, get, exists, delete', () async {
      await vault.setValue('k', 'v');
      expect(await vault.getValue('k'), 'v');
      expect(await vault.existsKey('k'), isTrue);
      await vault.deleteValue('k');
      expect(await vault.getValue('k'), isNull);
      expect(await vault.existsKey('k'), isFalse);
    });

    test('empty string is a value', () async {
      await vault.setValue('k', '');
      expect(await vault.getValue('k'), '');
    });

    test('readAll and deleteAll with prefix', () async {
      await vault.setValue('account:1:token', 'a');
      await vault.setValue('account:1:db', 'b');
      await vault.setValue('account:2:token', 'c');
      expect(await vault.readAll(prefix: 'account:1:'), {
        'account:1:token': 'a',
        'account:1:db': 'b',
      });
      await vault.deleteAll(prefix: 'account:1:');
      expect(await vault.readAll(), {'account:2:token': 'c'});
      expect(
        fake.calls.where((c) => c.method == 'deleteAll').single.prefix,
        'account:1:',
      );
      await vault.deleteAll();
      expect(await vault.readAll(), isEmpty);
    });
  });

  group('configuration', () {
    test('no configuration passes no options', () async {
      await vault.getValue('k');
      expect(fake.calls.single.options, isNull);
    });

    test('global options for the current platform are used', () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
      await Crossvault.init(
        config: const CrossvaultConfig(
          ios: IOSOptions(service: 'svc'),
          android: AndroidOptions(sharedPreferencesName: 'store'),
        ),
      );
      await vault.setValue('k', 'v');
      expect(fake.calls.single.options, const IOSOptions(service: 'svc'));
    });

    test('per-call options merge over global options', () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      await Crossvault.init(
        config: const CrossvaultConfig(
          android: AndroidOptions(
            sharedPreferencesName: 'store',
            resetOnError: true,
          ),
        ),
      );
      await vault.getValue(
        'k',
        config: const CrossvaultConfig(
          android: AndroidOptions(
            backend: AndroidStorageBackend.encryptedSharedPreferences,
          ),
        ),
      );
      final options = fake.calls.single.options! as AndroidOptions;
      expect(options.sharedPreferencesName, 'store');
      expect(options.resetOnError, isTrue);
      expect(options.backend, AndroidStorageBackend.encryptedSharedPreferences);
    });

    test('per-call options alone are used', () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.windows;
      await vault.readAll(
        config: const CrossvaultConfig(windows: WindowsOptions(prefix: 'ns')),
      );
      expect(fake.calls.single.options, const WindowsOptions(prefix: 'ns'));
    });

    test('Linux options are merged and used on Linux', () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.linux;
      await Crossvault.init(
        config: const CrossvaultConfig(linux: LinuxOptions(prefix: 'app')),
      );
      await vault.deleteAll(
        config: const CrossvaultConfig(
          linux: LinuxOptions(collection: 'session'),
        ),
      );
      expect(
        fake.calls.single.options,
        const LinuxOptions(prefix: 'app', collection: 'session'),
      );
    });

    test('options for other platforms are not used', () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
      await Crossvault.init(
        config: const CrossvaultConfig(ios: IOSOptions(service: 'svc')),
      );
      await vault.deleteAll();
      expect(fake.calls.single.options, isNull);
    });

    test('init, config and reset', () async {
      const config = CrossvaultConfig(ios: IOSOptions(accessGroup: 'g'));
      await Crossvault.init(config: config);
      expect(Crossvault.config, same(config));
      Crossvault.reset();
      expect(Crossvault.config, isNull);
    });
  });

  group('errors', () {
    test('CrossvaultException passes through', () async {
      fake.failNext(
        const CrossvaultException(CrossvaultErrorCode.keyInvalidated),
      );
      await expectLater(
        vault.getValue('k'),
        throwsA(
          isA<CrossvaultException>().having(
            (e) => e.code,
            'code',
            CrossvaultErrorCode.keyInvalidated,
          ),
        ),
      );
    });

    test('PlatformException is mapped', () async {
      fake.failNext(PlatformException(code: 'deviceLocked'));
      await expectLater(
        vault.existsKey('k'),
        throwsA(
          isA<CrossvaultException>().having(
            (e) => e.code,
            'code',
            CrossvaultErrorCode.deviceLocked,
          ),
        ),
      );
    });

    test('MissingPluginException is unsupported', () async {
      fake.failNext(MissingPluginException());
      await expectLater(
        vault.readAll(),
        throwsA(
          isA<CrossvaultException>().having(
            (e) => e.code,
            'code',
            CrossvaultErrorCode.unsupported,
          ),
        ),
      );
    });

    test('a platform without readAll reports unsupported', () async {
      CrossvaultPlatform.instance = _OldPlatform();
      await expectLater(
        vault.readAll(),
        throwsA(
          isA<CrossvaultException>().having(
            (e) => e.code,
            'code',
            CrossvaultErrorCode.unsupported,
          ),
        ),
      );
    });

    test('other exceptions are unknown', () async {
      final leaky = _LeakyPlatform()..throwOnGet = const FormatException('x');
      CrossvaultPlatform.instance = leaky;
      await expectLater(
        vault.getValue('k'),
        throwsA(
          isA<CrossvaultException>().having(
            (e) => e.code,
            'code',
            CrossvaultErrorCode.unknown,
          ),
        ),
      );
    });

    test('invalid options are rejected', () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
      await expectLater(
        vault.setValue(
          'k',
          'v',
          config: const CrossvaultConfig(
            ios: IOSOptions(synchronizable: true),
          ),
        ),
        throwsA(
          isA<CrossvaultException>().having(
            (e) => e.code,
            'code',
            CrossvaultErrorCode.invalidArgument,
          ),
        ),
      );
    });
  });

  group('authentication', () {
    test('global requireAuthentication reaches setValue on each platform',
        () async {
      await Crossvault.init(
        config: const CrossvaultConfig(
          requireAuthentication: CrossvaultAuthentication.biometricOnly,
          authenticationPrompt: AuthenticationPrompt(title: 'App'),
        ),
      );
      for (final platform in [
        TargetPlatform.iOS,
        TargetPlatform.macOS,
        TargetPlatform.android,
        TargetPlatform.windows,
      ]) {
        debugDefaultTargetPlatformOverride = platform;
        await vault.setValue('k', 'v');
        final options = fake.calls.last.options!;
        expect(
          options.requireAuthentication,
          CrossvaultAuthentication.biometricOnly,
          reason: '$platform',
        );
        expect(options.authenticationPrompt!.title, 'App');
      }
    });

    test('per-call prompt merges over the global one', () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      await Crossvault.init(
        config: const CrossvaultConfig(
          requireAuthentication: CrossvaultAuthentication.biometricOnly,
          authenticationPrompt: AuthenticationPrompt(title: 'App'),
        ),
      );
      await vault.setValue('k', 'v');
      expect(
        await vault.getValue(
          'k',
          config: const CrossvaultConfig(
            authenticationPrompt: AuthenticationPrompt(reason: 'Pay 10 EUR'),
          ),
        ),
        'v',
      );
      expect(fake.prompts.single.title, 'App');
      expect(fake.prompts.single.reason, 'Pay 10 EUR');
    });

    test('platform options win over the shared fields', () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.windows;
      await vault.setValue(
        'k',
        'v',
        config: const CrossvaultConfig(
          requireAuthentication: CrossvaultAuthentication.biometricOnly,
          windows: WindowsOptions(
            requireAuthentication:
                CrossvaultAuthentication.biometricOrDeviceCredential,
          ),
        ),
      );
      expect(
        fake.calls.last.options!.requireAuthentication,
        CrossvaultAuthentication.biometricOrDeviceCredential,
      );
    });

    test('authenticationAvailability goes through the queue', () async {
      fake.availability = AuthenticationAvailability.deviceCredential;
      expect(
        await vault.authenticationAvailability(),
        AuthenticationAvailability.deviceCredential,
      );
      expect(fake.calls.last.method, 'authenticationAvailability');
    });

    test('authentication errors pass through', () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
      const protect = CrossvaultConfig(
        requireAuthentication: CrossvaultAuthentication.biometricOnly,
      );
      fake.availability = AuthenticationAvailability.none;
      await expectLater(
        vault.setValue('k', 'v', config: protect),
        throwsA(
          isA<CrossvaultException>().having(
            (e) => e.code,
            'code',
            CrossvaultErrorCode.keystoreUnavailable,
          ),
        ),
      );
      fake.availability = AuthenticationAvailability.biometric;
      await vault.setValue('k', 'v', config: protect);
      fake.authenticate = (_) => false;
      await expectLater(
        vault.readAll(config: protect),
        throwsA(
          isA<CrossvaultException>().having(
            (e) => e.code,
            'code',
            CrossvaultErrorCode.authFailed,
          ),
        ),
      );
      for (final code in [
        CrossvaultErrorCode.keyInvalidated,
        CrossvaultErrorCode.unsupported,
      ]) {
        fake.failNext(CrossvaultException(code));
        await expectLater(
          vault.getValue('k'),
          throwsA(
            isA<CrossvaultException>().having((e) => e.code, 'code', code),
          ),
        );
      }
    });

    test('a platform without authentication support answers none', () async {
      CrossvaultPlatform.instance = _OldPlatform();
      expect(
        await vault.authenticationAvailability(),
        AuthenticationAvailability.none,
      );
    });
  });

  group('serialization', () {
    test('calls run one at a time, in call order', () async {
      fake.delay = const Duration(milliseconds: 1);
      final futures = <Future<Object?>>[];
      for (var i = 0; i < 100; i++) {
        futures
          ..add(vault.setValue('k', '$i'))
          ..add(vault.getValue('k'));
      }
      final results = await Future.wait(futures);
      expect(fake.maxConcurrentCalls, 1);
      for (var i = 0; i < 100; i++) {
        expect(results[i * 2 + 1], '$i');
      }
      expect(Crossvault.queue.pending, 0);
    });

    test('different instances share the queue', () async {
      fake.delay = const Duration(milliseconds: 1);
      final other = Crossvault();
      await Future.wait([
        vault.setValue('a', '1'),
        other.setValue('b', '2'),
        vault.readAll(),
        other.deleteAll(),
      ]);
      expect(fake.maxConcurrentCalls, 1);
      expect(fake.calls.map((c) => c.method), [
        'setValue',
        'setValue',
        'readAll',
        'deleteAll',
      ]);
    });

    test('a failed call does not block the next ones', () async {
      fake.failNext(const CrossvaultException(CrossvaultErrorCode.unknown));
      final failed = vault.setValue('k', 'v');
      final next = vault.setValue('k', 'w');
      await expectLater(failed, throwsA(isA<CrossvaultException>()));
      await next;
      expect(await vault.getValue('k'), 'w');
    });
  });
}
