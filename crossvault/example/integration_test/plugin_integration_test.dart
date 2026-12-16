// Integration tests for the crossvault platform contract.
//
// They run against the real native implementation on each platform and are
// the acceptance tests for the 2.0.0 native work. See
// crossvault_platform_interface/lib/src/channel_contract.dart and
// crossvault/STORAGE_LAYOUT.md.

import 'dart:convert';
import 'dart:io';

import 'package:crossvault/crossvault.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';

import 'authentication.dart' as authentication;
import 'biometrics.dart' as biometrics;
import 'darwin_keychain.dart' as darwin;
import 'fss_import.dart' as fss;

/// CI runners have no signing identity, so a macOS test build cannot use the
/// data-protection keychain there (errSecMissingEntitlement). CI passes
/// `--dart-define=CROSSVAULT_IT_FILE_KEYCHAIN=true` to test the file-based
/// keychain instead; run without it on a signed build to cover the default.
const bool fileKeychain = bool.fromEnvironment('CROSSVAULT_IT_FILE_KEYCHAIN');

MacOSOptions macOptions(String service) => MacOSOptions(
      service: service,
      useDataProtectionKeychain: !fileKeychain,
    );

/// Options that select a separate store on the current platform.
CrossvaultConfig storeConfig(String name) => CrossvaultConfig(
      ios: IOSOptions(
          service: 'io.alexmelnyk.crossvault.integration_test.$name'),
      macos: macOptions('io.alexmelnyk.crossvault.integration_test.$name'),
      android: AndroidOptions(sharedPreferencesName: 'crossvault_it_$name'),
      windows: WindowsOptions(prefix: 'crossvault_it_$name'),
      web: WebOptions(prefix: 'crossvault_it_$name'),
      linux: LinuxOptions(prefix: 'crossvault_it_$name'),
    );

Matcher throwsCode(CrossvaultErrorCode code) => throwsA(
      isA<CrossvaultException>().having((e) => e.code, 'code', code),
    );

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  final vault = Crossvault();
  final main = storeConfig('main');
  final other = storeConfig('other');
  // Progress lines for the device log (CI captures it): a hang shows up as
  // the last test that started.
  var testNumber = 0;
  setUp(() async {
    debugPrint('crossvault-it: test ${++testNumber} setUp');
    Crossvault.reset();
    await vault.deleteAll(config: main);
    await vault.deleteAll(config: other);
    debugPrint('crossvault-it: test $testNumber body');
  });
  tearDown(() => debugPrint('crossvault-it: test $testNumber done'));

  testWidgets('set, get, exists, delete', (tester) async {
    expect(await vault.getValue('k', config: main), isNull);
    expect(await vault.existsKey('k', config: main), isFalse);

    await vault.setValue('k', 'v1', config: main);
    expect(await vault.getValue('k', config: main), 'v1');
    expect(await vault.existsKey('k', config: main), isTrue);

    await vault.setValue('k', 'v2', config: main);
    expect(await vault.getValue('k', config: main), 'v2');

    await vault.deleteValue('k', config: main);
    expect(await vault.getValue('k', config: main), isNull);
    await vault.deleteValue('k', config: main);
  });

  testWidgets('default store works without options', (tester) async {
    if (!kIsWeb && Platform.isMacOS && fileKeychain) return;
    await vault.setValue('crossvault.it.default', 'v');
    expect(await vault.getValue('crossvault.it.default'), 'v');
    await vault.deleteValue('crossvault.it.default');
    expect(await vault.existsKey('crossvault.it.default'), isFalse);
  });

  testWidgets('empty string is stored and differs from missing',
      (tester) async {
    await vault.setValue('empty', '', config: main);
    expect(await vault.existsKey('empty', config: main), isTrue);
    expect(await vault.getValue('empty', config: main), '');
  });

  testWidgets('unicode keys and values round-trip', (tester) async {
    const key = 'ключ/鍵/🔑';
    const value = 'значение 値 🔐 \u0000 end';
    await vault.setValue(key, value, config: main);
    expect(await vault.getValue(key, config: main), value);
  });

  testWidgets('large values round-trip (5 KB JSON, 64 KB, 1 MB)',
      (tester) async {
    final json = jsonEncode({
      for (var i = 0; i < 100; i++) 'field_$i': 'value ${'x' * 40} $i',
    });
    expect(json.length, greaterThan(5000));
    final big = List.generate(64 * 1024, (i) => 'abcdefghij'[i % 10]).join();
    final huge = 'ž' * (512 * 1024);

    await vault.setValue('json', json, config: main);
    await vault.setValue('big', big, config: main);
    await vault.setValue('huge', huge, config: main);
    expect(await vault.getValue('json', config: main), json);
    expect(await vault.getValue('big', config: main), big);
    expect(await vault.getValue('huge', config: main), huge);
  });

  testWidgets('readAll and deleteAll with prefix', (tester) async {
    await vault.setValue('account:1:token', 'a', config: main);
    await vault.setValue('account:1:db', 'b', config: main);
    await vault.setValue('account:10:token', 'c', config: main);
    await vault.setValue('Account:1:case', 'd', config: main);

    expect(await vault.readAll(prefix: 'account:1:', config: main), {
      'account:1:token': 'a',
      'account:1:db': 'b',
    });
    expect((await vault.readAll(config: main)).length, 4);

    await vault.deleteAll(prefix: 'account:1:', config: main);
    expect(await vault.readAll(config: main), {
      'account:10:token': 'c',
      'Account:1:case': 'd',
    });
  });

  testWidgets('stores are isolated', (tester) async {
    await vault.setValue('k', 'main', config: main);
    await vault.setValue('k', 'other', config: other);
    expect(await vault.getValue('k', config: main), 'main');
    expect(await vault.getValue('k', config: other), 'other');

    await vault.deleteAll(config: main);
    expect(await vault.getValue('k', config: main), isNull);
    expect(await vault.getValue('k', config: other), 'other');
    expect(await vault.readAll(config: other), {'k': 'other'});
  });

  testWidgets('concurrent calls keep order and never fail', (tester) async {
    final futures = <Future<Object?>>[
      for (var i = 0; i < 50; i++) ...[
        vault.setValue('race', '$i', config: main),
        vault.getValue('race', config: main),
      ],
    ];
    final results = await Future.wait(futures);
    for (var i = 0; i < 50; i++) {
      expect(results[i * 2 + 1], '$i');
    }
    expect(await vault.getValue('race', config: main), '49');
  });

  testWidgets('invalid arguments are typed errors', (tester) async {
    await expectLater(
      vault.setValue('', 'v', config: main),
      throwsCode(CrossvaultErrorCode.invalidArgument),
    );
  });

  testWidgets('iOS/macOS: service selects the keychain items', (tester) async {
    if (!darwin.isDarwin) return;
    final legacy = CrossvaultConfig(
      ios: const IOSOptions(service: 'flutter_secure_storage_service'),
      macos: macOptions('flutter_secure_storage_service'),
    );
    // flutter_secure_storage's service is shared with real apps on a
    // developer Mac: use a key of our own and delete only that key.
    try {
      await vault.setValue(darwin.fssKey, 'v', config: legacy);
      expect(await vault.getValue(darwin.fssKey, config: main), isNull);
      expect(await vault.getValue(darwin.fssKey, config: legacy), 'v');
    } finally {
      await vault.deleteValue(darwin.fssKey, config: legacy);
    }
  });

  testWidgets('iOS/macOS: sync with ThisDeviceOnly is rejected',
      (tester) async {
    if (!darwin.isDarwin) return;
    await expectLater(
      vault.setValue(
        'k',
        'v',
        config: const CrossvaultConfig(
          ios: IOSOptions(synchronizable: true),
          macos: MacOSOptions(synchronizable: true),
        ),
      ),
      throwsCode(CrossvaultErrorCode.invalidArgument),
    );
  });

  testWidgets('Linux: prefix and collection select the store', (tester) async {
    if (kIsWeb || !Platform.isLinux) return;
    const session = CrossvaultConfig(
      linux: LinuxOptions(prefix: 'crossvault_it_main', collection: 'session'),
    );
    await vault.deleteAll(config: session);
    await vault.setValue('account:1:token', 'keyring', config: main);
    await vault.setValue('account:1:token', 'session', config: session);
    await vault.setValue('account:1:db', 'session db', config: session);
    await vault.setValue('account:1:token', 'other', config: other);

    expect(await vault.readAll(prefix: 'account:1:', config: main), {
      'account:1:token': 'keyring',
    });
    expect(await vault.readAll(prefix: 'account:1:', config: session), {
      'account:1:token': 'session',
      'account:1:db': 'session db',
    });

    await vault.deleteAll(prefix: 'account:1:t', config: session);
    expect(await vault.readAll(config: session), {
      'account:1:db': 'session db',
    });
    await vault.deleteAll(config: session);
    expect(await vault.readAll(config: session), isEmpty);
    expect(await vault.getValue('account:1:token', config: main), 'keyring');
    expect(await vault.getValue('account:1:token', config: other), 'other');
  });

  testWidgets('Linux: items use the documented layout', (tester) async {
    if (kIsWeb || !Platform.isLinux) return;
    await vault.setValue('layout', 'v', config: main);
    await vault.setValue('crossvault.it.layout', 'd');
    try {
      final ProcessResult result;
      try {
        result = await Process.run('secret-tool', [
          'search',
          '--all',
          '--unlock',
          'xdg:schema',
          'io.alexmelnyk.crossvault',
          'key',
          'layout',
        ]);
      } on ProcessException {
        debugPrint('crossvault-it: secret-tool not installed, layout skipped');
        return;
      }
      final out = '${result.stdout}${result.stderr}';
      expect(result.exitCode, 0, reason: out);
      expect(out, contains('io.alexmelnyk.crossvault'));
      expect(out, contains('attribute.store = crossvault_it_main'));
      expect(out, contains('attribute.key = layout'));
      expect(out, contains('secret = v'));

      // Without LinuxOptions.prefix the store is the application ID.
      final byDefault = await Process.run('secret-tool', [
        'search',
        '--all',
        'xdg:schema',
        'io.alexmelnyk.crossvault',
        'key',
        'crossvault.it.layout',
      ]);
      expect(
        '${byDefault.stdout}${byDefault.stderr}',
        contains('attribute.store = io.alexmelnyk.crossvault_example'),
      );
    } finally {
      await vault.deleteValue('crossvault.it.layout');
    }
  });

  group('iOS/macOS keychain', darwin.darwinKeychainTests);
  group('authentication', authentication.authenticationTests);
  group('flutter_secure_storage import', fss.fssImportTests);
  // Last: a failed biometric attempt can lock the sensor out.
  group('simulated biometrics', biometrics.biometricTests);
}
