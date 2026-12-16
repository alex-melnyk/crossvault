// iOS and macOS keychain checks for crossvault 2.0.
//
// These tests look at the stored items natively, through the example
// app's `crossvault_example/keychain_probe` channel (see
// ios/Runner/AppDelegate.swift and macos/Runner/MainFlutterWindow.swift),
// and write items the way flutter_secure_storage, 1.x or host-app code do.
// On other platforms every test returns at once. Not a test file of its
// own: plugin_integration_test.dart calls [darwinKeychainTests].

import 'dart:io';

import 'package:crossvault/crossvault.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

/// See plugin_integration_test.dart: CI tests the macOS file-based keychain.
const bool fileKeychain = bool.fromEnvironment('CROSSVAULT_IT_FILE_KEYCHAIN');

const probe = MethodChannel('crossvault_example/keychain_probe');

bool get isDarwin => !kIsWeb && (Platform.isIOS || Platform.isMacOS);

/// Whether the store under test is the data-protection keychain (iOS, or
/// macOS with a signed build).
bool get dataProtection => isDarwin && (Platform.isIOS || !fileKeychain);

/// Raw `kSecAttrAccessible` values.
const accessibleRaw = {
  'whenUnlocked': 'ak',
  'afterFirstUnlock': 'ck',
  'whenUnlockedThisDeviceOnly': 'aku',
  'afterFirstUnlockThisDeviceOnly': 'cku',
};

/// The service of the items these tests write. Unique, so that a test run
/// on a developer Mac never touches the items of real apps in the login
/// keychain.
const service = 'io.alexmelnyk.crossvault.integration_test';

/// flutter_secure_storage's service, shared with real apps on a developer
/// Mac. Tests that use it work only on [fssKey] and never call deleteAll
/// there: another app's item in the file keychain fails it with
/// errSecInvalidOwnerEdit (-25244).
const fssService = 'flutter_secure_storage_service';
const fssKey = 'io.alexmelnyk.crossvault.integration_test.fss';

/// A keychain call that never returns fails its test instead of the run.
const perTest = Timeout(Duration(seconds: 90));

CrossvaultConfig config({
  String svc = service,
  String? accessibility,
  bool? synchronizable,
  bool? useDataProtectionKeychain,
}) =>
    CrossvaultConfig(
      ios: IOSOptions(
        service: svc,
        synchronizable: synchronizable,
        accessibility: accessibility == null
            ? null
            : IOSAccessibility.values.byName(accessibility),
      ),
      macos: MacOSOptions(
        service: svc,
        synchronizable: synchronizable,
        accessibility: accessibility == null
            ? null
            : MacOSAccessibility.values.byName(accessibility),
        useDataProtectionKeychain: useDataProtectionKeychain ?? !fileKeychain,
      ),
    );

Future<List<Map<Object?, Object?>>> attributes(
  String account, {
  String svc = service,
  bool file = fileKeychain,
}) async {
  final list = await probe.invokeListMethod<Map<Object?, Object?>>(
    'attributes',
    {'service': svc, 'account': account, 'fileKeychain': file},
  );
  return list ?? const [];
}

Future<void> addRaw(
  String account,
  String value, {
  String svc = service,
  String accessible = 'ak',
  bool synchronizable = false,
  bool file = fileKeychain,
}) async {
  final status = await probe.invokeMethod<int>('add', {
    'service': svc,
    'account': account,
    'value': value,
    'accessible': accessible,
    'synchronizable': synchronizable,
    'fileKeychain': file,
  });
  expect(status, 0, reason: 'SecItemAdd status');
}

/// Registers the tests. Called from plugin_integration_test.dart, so they run
/// in the same app launch (a second test file means a second launch, which
/// is unreliable on macOS runners).
void darwinKeychainTests() {
  final vault = Crossvault();

  setUp(() async {
    if (!isDarwin) return;
    Crossvault.reset();
    await vault.deleteAll(config: config());
    await vault.deleteValue(fssKey, config: config(svc: fssService));
    debugPrint('crossvault-it: darwin setUp done');
  });

  testWidgets('default write is device-only and not synchronizable',
      (tester) async {
    if (!isDarwin || !dataProtection) return;
    await vault.setValue('k', 'v', config: config());
    final items = await attributes('k');
    expect(items, hasLength(1));
    expect(items.single['accessible'], 'cku');
    expect(items.single['synchronizable'], isFalse);
  }, timeout: perTest);

  testWidgets('accessibility is applied on add and on update', (tester) async {
    if (!isDarwin || !dataProtection) return;
    final names = accessibleRaw.keys.toList();
    for (var i = 0; i < names.length; i++) {
      final added = names[i];
      final updated = names[(i + 1) % names.length];

      await vault.deleteValue('acc', config: config());
      await vault.setValue('acc', 'a', config: config(accessibility: added));
      var items = await attributes('acc');
      expect(items.single['accessible'], accessibleRaw[added], reason: added);

      await vault.setValue('acc', 'b', config: config(accessibility: updated));
      items = await attributes('acc');
      expect(items, hasLength(1));
      expect(
        items.single['accessible'],
        accessibleRaw[updated],
        reason: '$added -> $updated',
      );
      expect(await vault.getValue('acc', config: config()), 'b');
    }
  }, timeout: perTest);

  testWidgets('reads a flutter_secure_storage item in place', (tester) async {
    if (!isDarwin) return;
    // flutter_secure_storage: generic password, service
    // flutter_secure_storage_service, account = key, UTF-8 data,
    // kSecAttrAccessibleWhenUnlocked by default.
    // The service may hold other apps' items, so readAll is checked with
    // a prefix that only this test uses.
    await addRaw(fssKey, 'from fss 🔐', svc: fssService);

    final fss = config(svc: fssService);
    expect(await vault.existsKey(fssKey, config: fss), isTrue);
    expect(await vault.getValue(fssKey, config: fss), 'from fss 🔐');
    expect(
      await vault.readAll(prefix: fssKey, config: fss),
      {fssKey: 'from fss 🔐'},
    );
    expect(await vault.getValue(fssKey, config: config()), isNull);

    // A write through crossvault replaces it with the configured class.
    await vault.setValue(fssKey, 'new', config: fss);
    expect(await vault.getValue(fssKey, config: fss), 'new');
    final items = await attributes(fssKey, svc: fssService);
    expect(items, hasLength(1));
    if (dataProtection) expect(items.single['accessible'], 'cku');

    await vault.deleteValue(fssKey, config: fss);
    expect(await attributes(fssKey, svc: fssService), isEmpty);
  }, timeout: perTest);

  testWidgets('a synchronizable item is found and overwritten', (tester) async {
    if (!isDarwin || !dataProtection) return;
    await addRaw('sync', 'old', accessible: 'ck', synchronizable: true);

    expect(await vault.existsKey('sync', config: config()), isTrue);
    expect(await vault.getValue('sync', config: config()), 'old');

    await vault.setValue('sync', 'new', config: config());
    expect(await vault.getValue('sync', config: config()), 'new');
    var items = await attributes('sync');
    expect(items, hasLength(1));
    expect(items.single['synchronizable'], isFalse);
    expect(items.single['accessible'], 'cku');

    await vault.setValue(
      'sync',
      'synced',
      config: config(accessibility: 'afterFirstUnlock', synchronizable: true),
    );
    expect(await vault.getValue('sync', config: config()), 'synced');
    items = await attributes('sync');
    expect(items, hasLength(1));
    expect(items.single['synchronizable'], isTrue);

    await vault.deleteValue('sync', config: config());
    expect(await attributes('sync'), isEmpty);
  }, timeout: perTest);

  testWidgets('macOS: items move from the file keychain on read',
      (tester) async {
    // Needs the data-protection keychain, so a signed build; CI skips it.
    if (kIsWeb || !Platform.isMacOS || fileKeychain) return;
    await addRaw('legacy', 'from 1.x', file: true);
    await addRaw('legacy2', 'also 1.x', file: true);

    expect(await vault.existsKey('legacy', config: config()), isTrue);
    expect(await vault.getValue('legacy', config: config()), 'from 1.x');
    expect(await attributes('legacy', file: true), isEmpty);
    expect(await attributes('legacy', file: false), hasLength(1));

    expect(await vault.readAll(config: config()), {
      'legacy': 'from 1.x',
      'legacy2': 'also 1.x',
    });
    expect(await attributes('legacy2', file: true), isEmpty);

    // Without migration the file keychain is not read.
    await addRaw('legacy3', 'x', file: true);
    expect(
      await vault.getValue(
        'legacy3',
        config: const CrossvaultConfig(
          macos: MacOSOptions(service: service, migrateFromFileKeychain: false),
        ),
      ),
      isNull,
    );
    // deleteValue removes the file keychain copy too.
    await vault.deleteValue('legacy3', config: config());
    expect(await attributes('legacy3', file: true), isEmpty);
  }, timeout: perTest);

  // Regression: 2.0.0 deleted the migrated copy together with the 1.x item,
  // so the value was lost after the first read.
  testWidgets(
      'macOS: a migrated 1.x item is kept in the data-protection '
      'keychain', (tester) async {
    // Needs the data-protection keychain, so a signed build; CI skips it.
    if (kIsWeb || !Platform.isMacOS || fileKeychain) return;
    await addRaw('keep', 'from 1.x', accessible: 'ck', file: true);
    expect(await attributes('keep', file: true), hasLength(1));
    expect(await attributes('keep', file: false), isEmpty);

    expect(await vault.getValue('keep', config: config()), 'from 1.x');
    expect(await attributes('keep', file: false), hasLength(1),
        reason: 'the copy is in the data-protection keychain');
    expect(await attributes('keep', file: true), isEmpty,
        reason: 'the 1.x item is gone from the file keychain');

    // A second read, also from a fresh plugin state, still finds it.
    expect(await vault.getValue('keep', config: config()), 'from 1.x');
    Crossvault.reset();
    expect(await vault.getValue('keep', config: config()), 'from 1.x');
    expect(await vault.existsKey('keep', config: config()), isTrue);

    // The same through readAll.
    await addRaw('keep2', 'also 1.x', accessible: 'ck', file: true);
    expect(await vault.readAll(prefix: 'keep', config: config()), {
      'keep': 'from 1.x',
      'keep2': 'also 1.x',
    });
    expect(await attributes('keep2', file: false), hasLength(1));
    expect(await attributes('keep2', file: true), isEmpty);
    expect(await vault.getValue('keep2', config: config()), 'also 1.x');
  }, timeout: perTest);
}
