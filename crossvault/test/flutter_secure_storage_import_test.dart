import 'package:crossvault/crossvault.dart';
import 'package:crossvault_platform_interface/testing.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';

/// A fake whose writes can be made to fail or to store something else.
class _Platform extends FakeCrossvaultPlatform {
  final Map<String, CrossvaultException> setErrors = {};
  final Map<String, String> corruptOnWrite = {};
  CrossvaultException? deleteError;

  @override
  Future<void> setValue(
    String key,
    String value, {
    CrossvaultOptions? options,
  }) async {
    final error = setErrors[key];
    if (error != null) throw error;
    await super.setValue(key, corruptOnWrite[key] ?? value, options: options);
  }

  @override
  Future<void> deleteFlutterSecureStorage(
    FlutterSecureStorageSource source,
    List<String> keys,
  ) async {
    final error = deleteError;
    if (error != null) throw error;
    await super.deleteFlutterSecureStorage(source, keys);
  }
}

class _OldPlatform extends CrossvaultPlatform {}

const source = FlutterSecureStorageSource();

void main() {
  late _Platform fake;
  late Crossvault vault;

  setUp(() {
    Crossvault.reset();
    fake = _Platform();
    CrossvaultPlatform.instance = fake;
    vault = Crossvault();
  });

  tearDown(() {
    Crossvault.reset();
    debugDefaultTargetPlatformOverride = null;
  });

  test('imports every value and reads it back', () async {
    fake.flutterSecureStorage[source] = {
      'token': 'abc',
      'empty': '',
      'unicode 🔑': 'значение \u0000 end',
    };
    final report = await vault.importFromFlutterSecureStorage();
    expect(report.imported, ['empty', 'token', 'unicode 🔑']);
    expect(report.skipped, isEmpty);
    expect(report.failed, isEmpty);
    expect(report.isComplete, isTrue);
    expect(report.isEmpty, isFalse);
    expect(report.sourceDeleted, isFalse);
    expect(fake.values, fake.flutterSecureStorage[source]);
    // Without deleteSource, the source stays.
    expect(fake.flutterSecureStorage[source], hasLength(3));
    expect(
      fake.calls.where((c) => c.method == 'getValue').map((c) => c.key),
      ['empty', 'token', 'unicode 🔑'],
    );
  });

  test('an empty or missing source is an empty report', () async {
    final report = await vault.importFromFlutterSecureStorage(
      deleteSource: true,
    );
    expect(report.isEmpty, isTrue);
    expect(report.isComplete, isTrue);
    expect(report.sourceDeleted, isFalse);
    expect(fake.calls.map((c) => c.method), ['fssReadAll']);
  });

  test('is idempotent: existing keys are skipped', () async {
    fake.flutterSecureStorage[source] = {'a': '1', 'b': '2'};
    fake.values['a'] = 'already';
    final first = await vault.importFromFlutterSecureStorage();
    expect(first.imported, ['b']);
    expect(first.skipped, ['a']);
    expect(fake.values, {'a': 'already', 'b': '2'});

    final second = await vault.importFromFlutterSecureStorage();
    expect(second.imported, isEmpty);
    expect(second.skipped, ['a', 'b']);
    expect(fake.values, {'a': 'already', 'b': '2'});
  });

  test('overwrite replaces existing keys', () async {
    fake.flutterSecureStorage[source] = {'a': '1'};
    fake.values['a'] = 'old';
    final report = await vault.importFromFlutterSecureStorage(overwrite: true);
    expect(report.imported, ['a']);
    expect(fake.values['a'], '1');
    expect(fake.calls.where((c) => c.method == 'existsKey'), isEmpty);
  });

  test('deleteSource deletes imported and skipped values', () async {
    fake.flutterSecureStorage[source] = {'a': '1', 'b': '2', 'c': '3'};
    fake.values['b'] = 'kept';
    final report = await vault.importFromFlutterSecureStorage(
      deleteSource: true,
    );
    expect(report.imported, ['a', 'c']);
    expect(report.skipped, ['b']);
    expect(report.sourceDeleted, isTrue);
    expect(report.deleteError, isNull);
    expect(fake.flutterSecureStorage[source], isEmpty);
    // The delete comes after every write and read-back.
    expect(fake.calls.last.method, 'fssDelete');

    final again = await vault.importFromFlutterSecureStorage(
      deleteSource: true,
    );
    expect(again.isEmpty, isTrue);
  });

  test('the source is kept when any key fails', () async {
    fake.flutterSecureStorage[source] = {'a': '1', 'b': '2'};
    fake.flutterSecureStorageFailures[source] = {
      'locked': const CrossvaultException(CrossvaultErrorCode.authFailed),
    };
    final report = await vault.importFromFlutterSecureStorage(
      deleteSource: true,
    );
    expect(report.imported, ['a', 'b']);
    expect(report.failed.keys, ['locked']);
    expect(report.failed['locked']!.code, CrossvaultErrorCode.authFailed);
    expect(report.isComplete, isFalse);
    expect(report.sourceDeleted, isFalse);
    expect(fake.flutterSecureStorage[source], {'a': '1', 'b': '2'});
    expect(fake.calls.where((c) => c.method == 'fssDelete'), isEmpty);
  });

  test('a write that fails is reported and keeps the source', () async {
    fake.flutterSecureStorage[source] = {'a': '1', 'b': '2'};
    fake.setErrors['a'] =
        const CrossvaultException(CrossvaultErrorCode.storageFull);
    final report = await vault.importFromFlutterSecureStorage(
      deleteSource: true,
    );
    expect(report.imported, ['b']);
    expect(report.failed['a']!.code, CrossvaultErrorCode.storageFull);
    expect(report.sourceDeleted, isFalse);
    expect(fake.flutterSecureStorage[source], hasLength(2));
  });

  test('a value that reads back differently is a failure', () async {
    fake.flutterSecureStorage[source] = {'a': '1'};
    fake.corruptOnWrite['a'] = 'x';
    final report = await vault.importFromFlutterSecureStorage(
      deleteSource: true,
    );
    expect(report.imported, isEmpty);
    expect(report.failed['a']!.code, CrossvaultErrorCode.dataCorrupted);
    expect(report.sourceDeleted, isFalse);
  });

  test('keys crossvault does not accept are failures', () async {
    fake.flutterSecureStorage[source] = {
      '': 'empty key',
      'a\nb': 'x',
      'ok': 'y'
    };
    final report = await vault.importFromFlutterSecureStorage();
    expect(report.imported, ['ok']);
    expect(report.failed.keys, unorderedEquals(['', 'a\nb']));
    expect(
      report.failed.values.map((e) => e.code).toSet(),
      {CrossvaultErrorCode.invalidArgument},
    );
  });

  test('a failed delete is reported, not thrown', () async {
    fake.flutterSecureStorage[source] = {'a': '1'};
    fake.deleteError =
        const CrossvaultException(CrossvaultErrorCode.keystoreUnavailable);
    final report = await vault.importFromFlutterSecureStorage(
      deleteSource: true,
    );
    expect(report.imported, ['a']);
    expect(report.sourceDeleted, isFalse);
    expect(report.deleteError!.code, CrossvaultErrorCode.keystoreUnavailable);
  });

  test('a source that cannot be read throws', () async {
    fake.failNext(const CrossvaultException(CrossvaultErrorCode.deviceLocked));
    await expectLater(
      vault.importFromFlutterSecureStorage(),
      throwsA(
        isA<CrossvaultException>()
            .having((e) => e.code, 'code', CrossvaultErrorCode.deviceLocked),
      ),
    );
  });

  test('uses the given source and the configured store', () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    const custom = FlutterSecureStorageSource(storageNamespace: 'legacy');
    fake.flutterSecureStorage[custom] = {'a': '1'};
    fake.flutterSecureStorage[source] = {'b': '2'};
    await Crossvault.init(
      config: const CrossvaultConfig(
        android: AndroidOptions(sharedPreferencesName: 'target'),
      ),
    );
    final report = await vault.importFromFlutterSecureStorage(source: custom);
    expect(report.imported, ['a']);
    expect(
      fake.stores[FakeCrossvaultPlatform.storeIdOf(
        const AndroidOptions(sharedPreferencesName: 'target'),
      )],
      {'a': '1'},
    );
  });

  test('runs in the operation queue as one operation', () async {
    fake
      ..delay = const Duration(milliseconds: 5)
      ..flutterSecureStorage[source] = {'a': '1', 'b': '2'};
    final import = vault.importFromFlutterSecureStorage();
    final read = vault.getValue('b');
    final report = await import;
    expect(report.imported, ['a', 'b']);
    // The read queued after the import sees the imported value.
    expect(await read, '2');
    expect(fake.maxConcurrentCalls, 1);
  });

  test('a platform without the import is unsupported', () async {
    CrossvaultPlatform.instance = _OldPlatform();
    await expectLater(
      vault.importFromFlutterSecureStorage(),
      throwsA(
        isA<CrossvaultException>()
            .having((e) => e.code, 'code', CrossvaultErrorCode.unsupported),
      ),
    );
  });

  test('report toString', () {
    const report = CrossvaultImportReport(imported: ['a'], skipped: ['b']);
    expect(report.toString(), contains('imported: 1'));
    expect(report.toString(), contains('skipped: 1'));
  });
  group('protected values', () {
    const androidStore = AndroidOptions();

    setUp(() {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      fake.availability = AuthenticationAvailability.biometric;
    });

    Map<String, CrossvaultAuthentication>? protectionOf(
      CrossvaultOptions? options,
    ) =>
        fake.protection[FakeCrossvaultPlatform.storeIdOf(options)];

    test(
        'a global requireAuthentication is not applied: plain values, '
        'no prompt', () async {
      await Crossvault.init(
        config: const CrossvaultConfig(
          requireAuthentication: CrossvaultAuthentication.biometricOnly,
          android: AndroidOptions(
            requireAuthentication: CrossvaultAuthentication.biometricOnly,
          ),
        ),
      );
      fake.flutterSecureStorage[source] = {'a': '1', 'b': '2'};
      final report = await vault.importFromFlutterSecureStorage();
      expect(report.imported, ['a', 'b']);
      expect(fake.prompts, isEmpty);
      expect(fake.stores[FakeCrossvaultPlatform.storeIdOf(androidStore)], {
        'a': '1',
        'b': '2',
      });
      expect(protectionOf(androidStore) ?? const {}, isEmpty);
      // Values written by the app keep the global protection.
      await vault.setValue('c', '3');
      expect(protectionOf(androidStore), {
        'c': CrossvaultAuthentication.biometricOnly,
      });
    });

    test(
        'requireAuthentication in the call protects the values and '
        'checks them with one prompt', () async {
      fake.flutterSecureStorage[source] = {'a': '1', 'b': '2', 'c': '3'};
      final report = await vault.importFromFlutterSecureStorage(
        deleteSource: true,
        config: const CrossvaultConfig(
          requireAuthentication: CrossvaultAuthentication.biometricOnly,
        ),
      );
      expect(report.imported, ['a', 'b', 'c']);
      expect(report.sourceDeleted, isTrue);
      expect(fake.prompts, hasLength(1));
      expect(fake.calls.where((c) => c.method == 'getValue'), isEmpty);
      expect(fake.calls.where((c) => c.method == 'readAll'), hasLength(1));
      expect(protectionOf(androidStore), {
        'a': CrossvaultAuthentication.biometricOnly,
        'b': CrossvaultAuthentication.biometricOnly,
        'c': CrossvaultAuthentication.biometricOnly,
      });
    });

    test('a cancelled check fails the written keys and keeps the source',
        () async {
      fake.authenticate = (_) => false;
      fake.flutterSecureStorage[source] = {'a': '1', 'b': '2'};
      final report = await vault.importFromFlutterSecureStorage(
        deleteSource: true,
        config: const CrossvaultConfig(
          requireAuthentication: CrossvaultAuthentication.biometricOnly,
        ),
      );
      expect(report.imported, isEmpty);
      expect(report.failed.keys, ['a', 'b']);
      expect(
        report.failed.values.map((e) => e.code),
        everyElement(CrossvaultErrorCode.authFailed),
      );
      expect(report.sourceDeleted, isFalse);
      expect(fake.flutterSecureStorage[source], hasLength(2));
    });

    test('existing protected values are skipped without a prompt', () async {
      await vault.setValue(
        'a',
        'mine',
        config: const CrossvaultConfig(
          requireAuthentication: CrossvaultAuthentication.biometricOnly,
        ),
      );
      fake.flutterSecureStorage[source] = {'a': '1', 'b': '2'};
      final report = await vault.importFromFlutterSecureStorage(
        config: const CrossvaultConfig(android: androidStore),
      );
      expect(report.skipped, ['a']);
      expect(report.imported, ['b']);
      expect(fake.prompts, isEmpty);
      expect(protectionOf(androidStore), {
        'a': CrossvaultAuthentication.biometricOnly,
      });
    });
  });
}
