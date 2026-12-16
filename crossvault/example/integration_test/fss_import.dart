// Integration tests for Crossvault.importFromFlutterSecureStorage: values
// are written with the real flutter_secure_storage plugin (a dev dependency
// of this example app only), then imported.

import 'dart:io';

import 'package:crossvault/crossvault.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart' as fss;
import 'package:flutter_test/flutter_test.dart';

/// See plugin_integration_test.dart.
const bool _fileKeychain = bool.fromEnvironment('CROSSVAULT_IT_FILE_KEYCHAIN');

/// flutter_secure_storage with its default options, except the macOS file
/// keychain on CI runners that cannot use the data-protection keychain.
const fss.FlutterSecureStorage _fss = fss.FlutterSecureStorage(
  mOptions: fss.MacOsOptions(usesDataProtectionKeychain: !_fileKeychain),
);

/// A second Android store with its own namespace (data file, key file and
/// Keystore aliases) and prefix.
const fss.FlutterSecureStorage _fssCustom = fss.FlutterSecureStorage(
  aOptions: fss.AndroidOptions(
    storageNamespace: 'crossvault_it_fss_custom',
    preferencesKeyPrefix: 'crossvault_it',
  ),
);

const FlutterSecureStorageSource _customSource = FlutterSecureStorageSource(
  storageNamespace: 'crossvault_it_fss_custom',
  preferencesKeyPrefix: 'crossvault_it',
);

const Map<String, String> _values = {
  'crossvault.it.fss.token': 'abc123',
  'crossvault.it.fss.empty': '',
  'crossvault.it.fss.ключ 🔑': 'значение 🔐 "quoted" \\ line\nbreak',
};

CrossvaultConfig _target() => CrossvaultConfig(
      ios: const IOSOptions(
          service: 'io.alexmelnyk.crossvault.integration_test.fss'),
      macos: MacOSOptions(
        service: 'io.alexmelnyk.crossvault.integration_test.fss',
        useDataProtectionKeychain: !_fileKeychain,
      ),
      android: AndroidOptions(sharedPreferencesName: 'crossvault_it_fss'),
      windows: WindowsOptions(prefix: 'crossvault_it_fss'),
      web: WebOptions(prefix: 'crossvault_it_fss'),
      linux: LinuxOptions(prefix: 'crossvault_it_fss'),
    );

/// The test keys still in flutter_secure_storage.
Future<Map<String, String>> _fssValues(fss.FlutterSecureStorage storage) async {
  if (kIsWeb || !Platform.isMacOS) {
    final all = await storage.readAll();
    return {
      for (final MapEntry(:key, :value) in all.entries)
        if (_values.containsKey(key)) key: value,
    };
  }
  // flutter_secure_storage's readAll fails on the macOS file keychain
  // (errSecParam), so read key by key there.
  final values = <String, String>{};
  for (final key in _values.keys) {
    final value = await storage.read(key: key);
    if (value != null) values[key] = value;
  }
  return values;
}

Future<void> _clear() async {
  for (final key in _values.keys) {
    await _fss.delete(key: key);
  }
  if (!kIsWeb && Platform.isAndroid) await _fssCustom.deleteAll();
  await Crossvault().deleteAll(config: _target());
}

/// Called from plugin_integration_test.dart, so CI runs it on every platform.
void fssImportTests() {
  final vault = Crossvault();
  final target = _target();

  setUp(_clear);
  tearDown(_clear);

  testWidgets('imports, skips, overwrites and deletes the source', (_) async {
    for (final MapEntry(:key, :value) in _values.entries) {
      await _fss.write(key: key, value: value);
    }
    expect(await _fssValues(_fss), _values);

    final report = await vault.importFromFlutterSecureStorage(config: target);
    debugPrint('crossvault-it: fss import $report');
    expect(report.imported, containsAll(_values.keys));
    expect(report.failed.keys.where(_values.containsKey), isEmpty);
    expect(report.sourceDeleted, isFalse);
    for (final MapEntry(:key, :value) in _values.entries) {
      expect(await vault.getValue(key, config: target), value, reason: key);
    }
    // The source is left alone.
    expect(await _fssValues(_fss), _values);

    // A second import skips what is already there.
    final again = await vault.importFromFlutterSecureStorage(config: target);
    expect(again.imported.where(_values.containsKey), isEmpty);
    expect(again.skipped, containsAll(_values.keys));

    // overwrite replaces values that differ.
    await vault.setValue('crossvault.it.fss.token', 'changed', config: target);
    final overwritten = await vault.importFromFlutterSecureStorage(
      config: target,
      overwrite: true,
    );
    expect(overwritten.imported, containsAll(_values.keys));
    expect(
      await vault.getValue('crossvault.it.fss.token', config: target),
      'abc123',
    );

    // deleteSource removes what was imported or skipped.
    final moved = await vault.importFromFlutterSecureStorage(
      config: target,
      deleteSource: true,
    );
    debugPrint('crossvault-it: fss move $moved');
    expect(moved.failed, isEmpty);
    expect(moved.sourceDeleted, isTrue, reason: '${moved.deleteError}');
    expect(await _fssValues(_fss), isEmpty);
    for (final MapEntry(:key, :value) in _values.entries) {
      expect(await vault.getValue(key, config: target), value, reason: key);
    }
  });

  testWidgets('imports a custom Android store', (_) async {
    if (kIsWeb || !Platform.isAndroid) return;
    await _fssCustom.write(key: 'crossvault.it.fss.custom', value: 'custom');
    final report = await vault.importFromFlutterSecureStorage(
      source: _customSource,
      config: target,
      deleteSource: true,
    );
    expect(report.imported, ['crossvault.it.fss.custom']);
    expect(report.failed, isEmpty);
    expect(report.sourceDeleted, isTrue);
    expect(
      await vault.getValue('crossvault.it.fss.custom', config: target),
      'custom',
    );
    expect(await _fssCustom.readAll(), isEmpty);
  });
}
