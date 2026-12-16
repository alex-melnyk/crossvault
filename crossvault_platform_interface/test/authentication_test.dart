import 'package:crossvault_platform_interface/testing.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

Matcher throwsCode(CrossvaultErrorCode code) => throwsA(
      isA<CrossvaultException>().having((e) => e.code, 'code', code),
    );

class _AndroidChannel extends MethodChannelCrossvault {
  @override
  AndroidOptions resolveOptions(CrossvaultOptions? options) =>
      options is AndroidOptions ? options : const AndroidOptions();
}

void main() {
  group('CrossvaultAuthentication', () {
    test('isRequired', () {
      expect(CrossvaultAuthentication.none.isRequired, isFalse);
      expect(
        CrossvaultAuthentication.biometricOrDeviceCredential.isRequired,
        isTrue,
      );
      expect(CrossvaultAuthentication.biometricOnly.isRequired, isTrue);
    });

    test('wire names are stable', () {
      expect(CrossvaultAuthentication.values.map((v) => v.name), [
        'none',
        'biometricOrDeviceCredential',
        'biometricOnly',
      ]);
    });
  });

  group('AuthenticationAvailability', () {
    test('supports', () {
      const none = AuthenticationAvailability.none;
      const credential = AuthenticationAvailability.deviceCredential;
      const biometric = AuthenticationAvailability.biometric;
      const either = CrossvaultAuthentication.biometricOrDeviceCredential;
      const only = CrossvaultAuthentication.biometricOnly;
      for (final level in AuthenticationAvailability.values) {
        expect(level.supports(CrossvaultAuthentication.none), isTrue);
      }
      expect(none.supports(either), isFalse);
      expect(none.supports(only), isFalse);
      expect(credential.supports(either), isTrue);
      expect(credential.supports(only), isFalse);
      expect(biometric.supports(either), isTrue);
      expect(biometric.supports(only), isTrue);
    });

    test('fromWire', () {
      expect(
        AuthenticationAvailability.fromWire('biometric'),
        AuthenticationAvailability.biometric,
      );
      expect(
        AuthenticationAvailability.fromWire('deviceCredential'),
        AuthenticationAvailability.deviceCredential,
      );
      expect(
        AuthenticationAvailability.fromWire('none'),
        AuthenticationAvailability.none,
      );
      expect(
        AuthenticationAvailability.fromWire('faceId'),
        AuthenticationAvailability.none,
      );
      expect(
        AuthenticationAvailability.fromWire(null),
        AuthenticationAvailability.none,
      );
    });
  });

  group('AuthenticationPrompt', () {
    test('defaults', () {
      const prompt = AuthenticationPrompt();
      expect(prompt.title, AuthenticationPrompt.defaultTitle);
      expect(prompt.subtitle, isNull);
      expect(prompt.reason, AuthenticationPrompt.defaultReason);
      expect(prompt.cancelLabel, AuthenticationPrompt.defaultCancelLabel);
      expect(
          prompt, const AuthenticationPrompt(title: 'Authentication required'));
    });

    test('merge is field by field', () {
      const base = AuthenticationPrompt(title: 'App', cancelLabel: 'Not now');
      final merged = base.merge(const AuthenticationPrompt(reason: 'Why'));
      expect(merged.title, 'App');
      expect(merged.reason, 'Why');
      expect(merged.cancelLabel, 'Not now');
      expect(base.merge(null), same(base));
      expect(
        base.merge(const AuthenticationPrompt(title: 'Other')).title,
        'Other',
      );
    });

    test('equality and toString', () {
      const a = AuthenticationPrompt(reason: 'r', subtitle: 's');
      const b = AuthenticationPrompt(reason: 'r', subtitle: 's');
      expect(a, b);
      expect(a.hashCode, b.hashCode);
      expect(a, isNot(const AuthenticationPrompt(reason: 'x')));
      expect(a.toString(), contains('reason: r'));
    });
  });

  group('options carry authentication', () {
    const prompt = AuthenticationPrompt(
      title: 'T',
      subtitle: 'S',
      reason: 'R',
      cancelLabel: 'C',
    );
    const promptArguments = {
      'requireAuthentication': 'biometricOnly',
      'promptTitle': 'T',
      'promptSubtitle': 'S',
      'promptReason': 'R',
      'promptCancel': 'C',
    };
    final supported = <String, CrossvaultOptions Function()>{
      'ios': () => const IOSOptions(
            requireAuthentication: CrossvaultAuthentication.biometricOnly,
            authenticationPrompt: prompt,
          ),
      'macos': () => const MacOSOptions(
            requireAuthentication: CrossvaultAuthentication.biometricOnly,
            authenticationPrompt: prompt,
          ),
      'android': () => const AndroidOptions(
            requireAuthentication: CrossvaultAuthentication.biometricOnly,
            authenticationPrompt: prompt,
          ),
      'windows': () => const WindowsOptions(
            requireAuthentication: CrossvaultAuthentication.biometricOnly,
            authenticationPrompt: prompt,
          ),
    };

    supported.forEach((name, create) {
      test('$name sends the authentication arguments', () {
        final options = create();
        expect(options.toChannelArguments(), containsPair('promptTitle', 'T'));
        final arguments = options.toChannelArguments();
        promptArguments.forEach((key, value) {
          expect(arguments[key], value, reason: key);
        });
        options.validate();
      });
    });

    test('web and Linux keep the fields but send nothing', () {
      const web = WebOptions(
        requireAuthentication: CrossvaultAuthentication.biometricOnly,
      );
      const linux = LinuxOptions(
        requireAuthentication: CrossvaultAuthentication.biometricOnly,
      );
      expect(web.requireAuthentication, CrossvaultAuthentication.biometricOnly);
      expect(
        linux.requireAuthentication,
        CrossvaultAuthentication.biometricOnly,
      );
      expect(web.toChannelArguments(), {'namespace': 'crossvault'});
      expect(linux.toChannelArguments().keys, ['namespace', 'collection']);
      web.validate();
      linux.validate();
    });

    test('merge is field by field, prompt included', () {
      const base = AndroidOptions(
        sharedPreferencesName: 'store',
        requireAuthentication: CrossvaultAuthentication.biometricOnly,
        authenticationPrompt: AuthenticationPrompt(title: 'App'),
      );
      final merged = base.merge(
        const AndroidOptions(
          authenticationPrompt: AuthenticationPrompt(reason: 'Why'),
        ),
      );
      expect(merged.sharedPreferencesName, 'store');
      expect(
        merged.requireAuthentication,
        CrossvaultAuthentication.biometricOnly,
      );
      expect(merged.authenticationPrompt!.title, 'App');
      expect(merged.authenticationPrompt!.reason, 'Why');

      final cleared = base.merge(
        const AndroidOptions(
          requireAuthentication: CrossvaultAuthentication.none,
        ),
      );
      expect(cleared.requireAuthentication, CrossvaultAuthentication.none);
    });

    test('merge keeps authentication on every platform', () {
      const require = CrossvaultAuthentication.biometricOrDeviceCredential;
      final all = <CrossvaultOptions>[
        const IOSOptions(requireAuthentication: require).merge(
          const IOSOptions(service: 's'),
        ),
        const MacOSOptions(requireAuthentication: require).merge(
          const MacOSOptions(service: 's'),
        ),
        const AndroidOptions(requireAuthentication: require).merge(
          const AndroidOptions(sharedPreferencesName: 's'),
        ),
        const WindowsOptions(requireAuthentication: require).merge(
          const WindowsOptions(prefix: 's'),
        ),
        const WebOptions(requireAuthentication: require).merge(
          const WebOptions(prefix: 's'),
        ),
        const LinuxOptions(requireAuthentication: require).merge(
          const LinuxOptions(prefix: 's'),
        ),
      ];
      for (final options in all) {
        expect(options.requireAuthentication, require, reason: '$options');
        expect(options.toString(), contains('requireAuthentication'));
      }
    });

    test('equality includes authentication; unset reads as default', () {
      expect(
        const IOSOptions(),
        const IOSOptions(requireAuthentication: CrossvaultAuthentication.none),
      );
      expect(
        const IOSOptions(),
        const IOSOptions(authenticationPrompt: AuthenticationPrompt()),
      );
      expect(
        const IOSOptions().hashCode,
        const IOSOptions(authenticationPrompt: AuthenticationPrompt()).hashCode,
      );
      expect(
        const IOSOptions(),
        isNot(
          const IOSOptions(
            requireAuthentication: CrossvaultAuthentication.biometricOnly,
          ),
        ),
      );
      expect(
        const WindowsOptions(),
        isNot(
          const WindowsOptions(
            authenticationPrompt: AuthenticationPrompt(reason: 'x'),
          ),
        ),
      );
      expect(
        const LinuxOptions(),
        isNot(
          const LinuxOptions(
            requireAuthentication: CrossvaultAuthentication.biometricOnly,
          ),
        ),
      );
      expect(
        const WebOptions(),
        isNot(
          const WebOptions(
            requireAuthentication: CrossvaultAuthentication.biometricOnly,
          ),
        ),
      );
      expect(const MacOSOptions().toString(), isNot(contains('require')));
    });
  });

  group('validation', () {
    const require = CrossvaultAuthentication.biometricOrDeviceCredential;

    test('iOS: protected items never sync', () {
      expect(
        () => const IOSOptions(
          synchronizable: true,
          accessibility: IOSAccessibility.afterFirstUnlock,
          requireAuthentication: require,
        ).validate(),
        throwsCode(CrossvaultErrorCode.invalidArgument),
      );
    });

    test(
        'macOS: protected items never sync and need the data-protection '
        'keychain', () {
      expect(
        () => const MacOSOptions(
          synchronizable: true,
          accessibility: MacOSAccessibility.afterFirstUnlock,
          requireAuthentication: require,
        ).validate(),
        throwsCode(CrossvaultErrorCode.invalidArgument),
      );
      expect(
        () => const MacOSOptions(
          useDataProtectionKeychain: false,
          requireAuthentication: require,
        ).validate(),
        throwsCode(CrossvaultErrorCode.invalidArgument),
      );
      const MacOSOptions(
        useDataProtectionKeychain: false,
        requireAuthentication: CrossvaultAuthentication.none,
      ).validate();
    });

    test('Android: needs the keystore backend', () {
      expect(
        () => const AndroidOptions(
          backend: AndroidStorageBackend.encryptedSharedPreferences,
          requireAuthentication: require,
        ).validate(),
        throwsCode(CrossvaultErrorCode.invalidArgument),
      );
    });

    test('Windows: needs the DPAPI file backend', () {
      expect(
        () => const WindowsOptions(
          backend: WindowsStorageBackend.credentialManager,
          requireAuthentication: require,
        ).validate(),
        throwsCode(CrossvaultErrorCode.invalidArgument),
      );
    });
  });

  group('CrossvaultConfig', () {
    const require = CrossvaultAuthentication.biometricOnly;

    test('optionsFor applies the shared fields on every platform', () {
      const config = CrossvaultConfig(
        requireAuthentication: require,
        authenticationPrompt: AuthenticationPrompt(reason: 'Why'),
      );
      for (final platform in [
        TargetPlatform.iOS,
        TargetPlatform.macOS,
        TargetPlatform.android,
        TargetPlatform.windows,
        TargetPlatform.linux,
      ]) {
        final options = config.optionsFor(platform)!;
        expect(options.requireAuthentication, require, reason: '$platform');
        expect(options.authenticationPrompt!.reason, 'Why');
      }
      expect(config.optionsFor(TargetPlatform.fuchsia), isNull);
      final web = config.optionsFor(TargetPlatform.android, isWeb: true);
      expect(web, isA<WebOptions>());
      expect(web!.requireAuthentication, require);
    });

    test('optionsFor without shared fields is unchanged', () {
      const config = CrossvaultConfig(ios: IOSOptions(service: 's'));
      expect(config.optionsFor(TargetPlatform.iOS), same(config.ios));
      expect(config.optionsFor(TargetPlatform.android), isNull);
    });

    test('platform fields win over the shared ones', () {
      const config = CrossvaultConfig(
        requireAuthentication: require,
        authenticationPrompt: AuthenticationPrompt(title: 'T', reason: 'R'),
        windows: WindowsOptions(
          prefix: 'app',
          requireAuthentication:
              CrossvaultAuthentication.biometricOrDeviceCredential,
          authenticationPrompt: AuthenticationPrompt(reason: 'Windows'),
        ),
      );
      final windows =
          config.optionsFor(TargetPlatform.windows)! as WindowsOptions;
      expect(windows.prefix, 'app');
      expect(
        windows.requireAuthentication,
        CrossvaultAuthentication.biometricOrDeviceCredential,
      );
      expect(windows.authenticationPrompt!.title, 'T');
      expect(windows.authenticationPrompt!.reason, 'Windows');
      final ios = config.optionsFor(TargetPlatform.iOS)! as IOSOptions;
      expect(ios.requireAuthentication, require);
      expect(ios.service, IOSOptions.defaultService);
    });

    test('merge: the call config wins field by field', () {
      const global = CrossvaultConfig(
        requireAuthentication: require,
        authenticationPrompt: AuthenticationPrompt(title: 'App'),
      );
      final merged = global.merge(
        const CrossvaultConfig(
          authenticationPrompt: AuthenticationPrompt(reason: 'Pay'),
        ),
      );
      expect(merged.requireAuthentication, require);
      expect(merged.authenticationPrompt!.title, 'App');
      expect(merged.authenticationPrompt!.reason, 'Pay');

      final off = global.merge(
        const CrossvaultConfig(
          requireAuthentication: CrossvaultAuthentication.none,
        ),
      );
      expect(off.requireAuthentication, CrossvaultAuthentication.none);
      expect(
        const CrossvaultConfig().merge(global).authenticationPrompt,
        global.authenticationPrompt,
      );
      expect(merged.toString(), contains('requireAuthentication'));
    });
  });

  group('method channel', () {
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

    final platform = _AndroidChannel();

    test('authenticationAvailability sends the options', () async {
      respond = (_) => 'deviceCredential';
      expect(
        await platform.authenticationAvailability(),
        AuthenticationAvailability.deviceCredential,
      );
      expect(calls.single.method, 'authenticationAvailability');
      expect(
          calls.single.arguments, const AndroidOptions().toChannelArguments());
    });

    test('authenticationAvailability maps unknown answers to none', () async {
      respond = (_) => null;
      expect(
        await platform.authenticationAvailability(),
        AuthenticationAvailability.none,
      );
    });

    test('authenticationAvailability errors are typed', () async {
      respond = (_) => throw PlatformException(code: 'keystoreUnavailable');
      await expectLater(
        platform.authenticationAvailability(),
        throwsCode(CrossvaultErrorCode.keystoreUnavailable),
      );
    });

    test('setValue sends requireAuthentication and the prompt', () async {
      await platform.setValue(
        'k',
        'v',
        options: const AndroidOptions(
          requireAuthentication: CrossvaultAuthentication.biometricOnly,
          authenticationPrompt: AuthenticationPrompt(reason: 'Why'),
        ),
      );
      final arguments = calls.single.arguments as Map<Object?, Object?>;
      expect(arguments['requireAuthentication'], 'biometricOnly');
      expect(arguments['promptReason'], 'Why');
      expect(arguments['promptTitle'], AuthenticationPrompt.defaultTitle);
    });

    test('authentication errors map to their codes', () async {
      for (final code in [
        CrossvaultErrorCode.authFailed,
        CrossvaultErrorCode.keystoreUnavailable,
        CrossvaultErrorCode.keyInvalidated,
        CrossvaultErrorCode.unsupported,
      ]) {
        respond = (_) => throw PlatformException(code: code.name);
        await expectLater(platform.getValue('k'), throwsCode(code));
      }
    });

    test('the base class answers none', () async {
      expect(
        await _Bare().authenticationAvailability(),
        AuthenticationAvailability.none,
      );
    });
  });

  group('FakeCrossvaultPlatform', () {
    late FakeCrossvaultPlatform fake;
    const protected = AndroidOptions(
      requireAuthentication: CrossvaultAuthentication.biometricOnly,
      authenticationPrompt: AuthenticationPrompt(reason: 'Why'),
    );
    const plain = AndroidOptions();

    setUp(() => fake = FakeCrossvaultPlatform());

    test('protected values prompt on read, plain ones do not', () async {
      await fake.setValue('secret', 's', options: protected);
      await fake.setValue('plain', 'p', options: plain);
      expect(fake.prompts, isEmpty);
      expect(await fake.existsKey('secret', options: plain), isTrue);
      expect(await fake.getValue('plain', options: plain), 'p');
      expect(fake.prompts, isEmpty);
      expect(await fake.getValue('secret', options: protected), 's');
      expect(fake.prompts.single.reason, 'Why');
      expect(await fake.readAll(options: plain), {
        'secret': 's',
        'plain': 'p',
      });
      expect(fake.prompts, hasLength(2));
      expect(await fake.readAll(prefix: 'pl', options: plain), {'plain': 'p'});
      expect(fake.prompts, hasLength(2));
    });

    test('a cancelled prompt throws authFailed', () async {
      await fake.setValue('secret', 's', options: protected);
      fake.authenticate = (_) => false;
      await expectLater(
        fake.getValue('secret', options: plain),
        throwsCode(CrossvaultErrorCode.authFailed),
      );
      await expectLater(
        fake.readAll(options: plain),
        throwsCode(CrossvaultErrorCode.authFailed),
      );
    });

    test('a plain write replaces the protection; delete clears it', () async {
      await fake.setValue('k', 'a', options: protected);
      expect(fake.protection['android:crossvault_secure_storage'], {
        'k': CrossvaultAuthentication.biometricOnly,
      });
      await fake.setValue('k', 'b', options: plain);
      expect(await fake.getValue('k', options: protected), 'b');
      expect(fake.prompts, isEmpty);
      await fake.setValue('k', 'c', options: protected);
      await fake.deleteAll(options: plain);
      expect(fake.protection['android:crossvault_secure_storage'], isEmpty);
    });

    test('availability gates protected writes', () async {
      fake.availability = AuthenticationAvailability.deviceCredential;
      expect(
        await fake.authenticationAvailability(),
        AuthenticationAvailability.deviceCredential,
      );
      await expectLater(
        fake.setValue('k', 'v', options: protected),
        throwsCode(CrossvaultErrorCode.keystoreUnavailable),
      );
      expect(await fake.existsKey('k', options: plain), isFalse);
      await fake.setValue(
        'k',
        'v',
        options: const AndroidOptions(
          requireAuthentication:
              CrossvaultAuthentication.biometricOrDeviceCredential,
        ),
      );
      fake.availability = AuthenticationAvailability.none;
      await fake.setValue('k', 'v', options: plain);
    });
  });
}

class _Bare extends CrossvaultPlatform {}
