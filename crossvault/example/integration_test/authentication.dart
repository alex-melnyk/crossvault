// Integration tests for requireAuthentication that need no user: the
// availability check, the platforms and options that reject it, a device
// with no screen lock or Windows Hello, and plain values under a config
// that asks for it. Prompts are answered by simulated Face ID and
// fingerprints in biometrics.dart (CI only); Mac Touch ID and Windows Hello
// need a person, see "Require authentication" in crossvault/README.md.

import 'dart:io';

import 'package:crossvault/crossvault.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';

import 'plugin_integration_test.dart'
    show fileKeychain, storeConfig, throwsCode;

void authenticationTests() {
  final vault = Crossvault();
  final plain = storeConfig('auth');
  final protect = plain.merge(
    const CrossvaultConfig(
      requireAuthentication:
          CrossvaultAuthentication.biometricOrDeviceCredential,
      authenticationPrompt: AuthenticationPrompt(reason: 'Integration test'),
    ),
  );
  final noAuthPlatform = kIsWeb || Platform.isLinux;

  setUp(() => vault.deleteAll(config: plain));

  testWidgets('availability never prompts and is none without support',
      (tester) async {
    final availability = await vault.authenticationAvailability(config: plain);
    debugPrint('crossvault-it: authenticationAvailability = $availability');
    if (noAuthPlatform) expect(availability, AuthenticationAvailability.none);
    if (!kIsWeb && Platform.isWindows) {
      // Windows Hello cannot insist on biometrics.
      expect(availability, isNot(AuthenticationAvailability.biometric));
    }
  });

  testWidgets('plain values ignore requireAuthentication on reads',
      (tester) async {
    // The file keychain rejects the option on every call (invalidArgument).
    if (!kIsWeb && Platform.isMacOS && fileKeychain) return;
    await vault.setValue('plain', 'v', config: plain);
    expect(await vault.getValue('plain', config: protect), 'v');
    expect(await vault.existsKey('plain', config: protect), isTrue);
    expect(await vault.readAll(config: protect), {'plain': 'v'});
    await vault.deleteValue('plain', config: protect);
    expect(await vault.existsKey('plain', config: plain), isFalse);
  });

  testWidgets('Linux and web: protected writes are unsupported',
      (tester) async {
    if (!noAuthPlatform) return;
    await expectLater(
      vault.setValue('k', 'v', config: protect),
      throwsCode(CrossvaultErrorCode.unsupported),
    );
    expect(await vault.existsKey('k', config: plain), isFalse);
  });

  testWidgets('Windows: biometricOnly is unsupported', (tester) async {
    if (kIsWeb || !Platform.isWindows) return;
    await expectLater(
      vault.setValue(
        'k',
        'v',
        config: plain.merge(
          const CrossvaultConfig(
            requireAuthentication: CrossvaultAuthentication.biometricOnly,
          ),
        ),
      ),
      throwsCode(CrossvaultErrorCode.unsupported),
    );
    expect(await vault.existsKey('k', config: plain), isFalse);
  });

  testWidgets('macOS: the file keychain cannot protect values', (tester) async {
    if (kIsWeb || !Platform.isMacOS || !fileKeychain) return;
    await expectLater(
      vault.setValue('k', 'v', config: protect),
      throwsCode(CrossvaultErrorCode.invalidArgument),
    );
  });

  testWidgets('no screen lock or Windows Hello: protected writes fail closed',
      (tester) async {
    if (noAuthPlatform) return;
    if (!kIsWeb && Platform.isMacOS && fileKeychain) return;
    final availability = await vault.authenticationAvailability(config: plain);
    if (availability != AuthenticationAvailability.none) {
      // A write would show the prompt; that needs a person.
      markTestSkipped('authentication is set up on this device');
      return;
    }
    await expectLater(
      vault.setValue('k', 'v', config: protect),
      throwsCode(CrossvaultErrorCode.keystoreUnavailable),
    );
    expect(await vault.existsKey('k', config: plain), isFalse);
  });
}
