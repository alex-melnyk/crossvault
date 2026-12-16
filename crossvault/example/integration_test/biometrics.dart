// Integration tests for requireAuthentication with simulated biometrics:
// Face ID on the iOS simulator. (The Android emulator path in
// tool/ci_biometrics.sh is kept but not run in CI; see ci.yml.)
//
// They need a host that answers the prompts, so they run only with
// `--dart-define=CROSSVAULT_IT_BIOMETRICS=true`, which CI sets together with
// tool/ci_biometrics.sh. On a real device they would wait for a person.
//
// Protocol: before a call that shows a prompt, the test prints
// `crossvault-bio: <n> <command>`; tool/ci_biometrics.sh reads the
// `flutter test` output and acts on the latest command:
// - `match`: a matching face or finger, every second;
// - `nomatch`: a face or finger that does not match, every second;
// - `unenroll` / `enroll` (iOS): turns Face ID enrollment off or on, once;
// - `idle`: nothing.

import 'dart:io';

import 'package:crossvault/crossvault.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart' as fss;
import 'package:flutter_test/flutter_test.dart';

import 'plugin_integration_test.dart' show storeConfig, throwsCode;

const bool simulatedBiometrics =
    bool.fromEnvironment('CROSSVAULT_IT_BIOMETRICS');

/// A flutter_secure_storage store of this test only.
const fss.FlutterSecureStorage _fssBio = fss.FlutterSecureStorage(
  iOptions: fss.IOSOptions(accountName: 'crossvault.it.bio'),
  aOptions: fss.AndroidOptions(
    storageNamespace: 'crossvault_it_bio',
    preferencesKeyPrefix: 'crossvault_it_bio',
  ),
);

const FlutterSecureStorageSource _bioSource = FlutterSecureStorageSource(
  accountName: 'crossvault.it.bio',
  storageNamespace: 'crossvault_it_bio',
  preferencesKeyPrefix: 'crossvault_it_bio',
);

var _command = 0;

void _tellHost(String command) {
  // print, not debugPrint: debugPrint may hold lines back, and the host
  // waits for them.
  // ignore: avoid_print
  print('crossvault-bio: ${++_command} $command');
}

/// Runs [body] while the host answers prompts with [command]; fails instead
/// of hanging when no answer comes.
Future<T> _whileHost<T>(
  String command,
  Future<T> Function() body, {
  Duration timeout = const Duration(seconds: 90),
}) async {
  _tellHost(command);
  try {
    return await body().timeout(timeout);
  } finally {
    _tellHost('idle');
  }
}

/// Waits until [authenticationAvailability] returns [expected].
Future<void> _waitForAvailability(
  Crossvault vault,
  CrossvaultConfig config,
  AuthenticationAvailability expected,
) async {
  final deadline = DateTime.now().add(const Duration(seconds: 30));
  while (await vault.authenticationAvailability(config: config) != expected) {
    if (DateTime.now().isAfter(deadline)) {
      fail('authenticationAvailability did not become $expected');
    }
    await Future<void>.delayed(const Duration(milliseconds: 500));
  }
}

void biometricTests() {
  final supported = !kIsWeb && (Platform.isIOS || Platform.isAndroid);
  final skip = !simulatedBiometrics || !supported;

  final vault = Crossvault();
  final plain = storeConfig('bio');
  CrossvaultConfig protect(CrossvaultAuthentication level) => plain.merge(
        CrossvaultConfig(
          requireAuthentication: level,
          authenticationPrompt: const AuthenticationPrompt(
            title: 'crossvault integration test',
            reason: 'crossvault integration test',
          ),
        ),
      );
  final either = protect(CrossvaultAuthentication.biometricOrDeviceCredential);
  final biometric = protect(CrossvaultAuthentication.biometricOnly);

  setUp(() async {
    if (skip) return;
    // Never prompts.
    await vault.deleteAll(config: plain).timeout(const Duration(seconds: 20));
  });

  testWidgets('a biometric is enrolled', skip: skip, (tester) async {
    expect(
      await vault.authenticationAvailability(config: plain),
      AuthenticationAvailability.biometric,
    );
  });

  for (final (name, config) in [
    ('biometricOrDeviceCredential', either),
    ('biometricOnly', biometric),
  ]) {
    testWidgets('$name: write and read with a match', skip: skip,
        (tester) async {
      // Android prompts on the write too.
      await _whileHost('match', () => vault.setValue('k', 'v', config: config));
      expect(
        await _whileHost('match', () => vault.getValue('k', config: config)),
        'v',
      );
    });
  }

  testWidgets('existsKey, deleteValue and deleteAll never prompt', skip: skip,
      (tester) async {
    await _whileHost('match', () => vault.setValue('k', 'v', config: either));
    const noPrompt = Duration(seconds: 20);
    expect(
      await vault.existsKey('k', config: either).timeout(noPrompt),
      isTrue,
    );
    await vault.deleteValue('k', config: either).timeout(noPrompt);
    expect(
      await vault.existsKey('k', config: plain).timeout(noPrompt),
      isFalse,
    );
    await _whileHost('match', () => vault.setValue('k', 'v', config: either));
    await vault.deleteAll(config: either).timeout(noPrompt);
    expect(
        await vault.existsKey('k', config: plain).timeout(noPrompt), isFalse);
  });

  testWidgets('readAll returns protected and plain values', skip: skip,
      (tester) async {
    await vault.setValue('plain', 'p', config: plain);
    await _whileHost('match', () => vault.setValue('a', '1', config: either));
    await _whileHost('match', () => vault.setValue('b', '2', config: either));
    expect(
      await _whileHost('match', () => vault.readAll(config: plain)),
      {'plain': 'p', 'a': '1', 'b': '2'},
    );
  });

  testWidgets('import with requireAuthentication protects the values',
      skip: skip, (tester) async {
    await _fssBio.write(key: 'imported', value: 'secret');
    final report = await _whileHost(
      'match',
      () => vault.importFromFlutterSecureStorage(
        source: _bioSource,
        config: biometric,
        deleteSource: true,
      ),
    );
    expect(report.imported, ['imported'], reason: '$report ${report.failed}');
    expect(report.failed, isEmpty);
    expect(report.sourceDeleted, isTrue);
    expect(
      await _whileHost(
          'match', () => vault.getValue('imported', config: plain)),
      'secret',
    );
  });

  testWidgets('iOS: a new Face ID enrollment invalidates biometricOnly',
      skip: skip || !Platform.isIOS, (tester) async {
    await vault.setValue('only', 'v', config: biometric);
    await vault.setValue('either', 'w', config: either);

    _tellHost('unenroll');
    await _waitForAvailability(vault, plain, AuthenticationAvailability.none);
    _tellHost('enroll');
    await _waitForAvailability(
      vault,
      plain,
      AuthenticationAvailability.biometric,
    );
    _tellHost('idle');

    await expectLater(
      _whileHost('match', () => vault.getValue('only', config: plain)),
      throwsCode(CrossvaultErrorCode.keyInvalidated),
    );
    expect(
      await _whileHost('match', () => vault.getValue('either', config: plain)),
      'w',
    );
  });

  // Last: on Android the failed attempts lock the sensor out for a while.
  testWidgets('biometricOnly: a face or finger that does not match fails',
      skip: skip, (tester) async {
    await _whileHost(
        'match', () => vault.setValue('k', 'v', config: biometric));
    await expectLater(
      _whileHost('nomatch', () => vault.getValue('k', config: plain)),
      throwsCode(CrossvaultErrorCode.authFailed),
    );
    expect(await vault.existsKey('k', config: plain), isTrue);
  });
}
