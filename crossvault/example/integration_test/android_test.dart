// Android-only integration tests: migration from 1.x, damaged stores,
// resetOnError and the legacy backend. They use test hooks in the example
// app's MainActivity to write 1.x files, delete the Keystore key (as after a
// restore from backup) and corrupt stored values. See
// crossvault/STORAGE_LAYOUT.md.

import 'dart:io';

import 'package:crossvault/crossvault.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';

const hooks = MethodChannel('crossvault_example/test_hooks');

Future<T?> hook<T>(String method, String name, [Map<String, Object?>? args]) =>
    hooks.invokeMethod<T>(method, {'name': name, ...?args});

CrossvaultConfig android(
  String name, {
  bool? resetOnError,
  bool? migrate,
  AndroidStorageBackend? backend,
}) =>
    CrossvaultConfig(
      android: AndroidOptions(
        sharedPreferencesName: name,
        resetOnError: resetOnError,
        migrateFromEncryptedSharedPreferences: migrate,
        backend: backend,
      ),
    );

Matcher throwsError(
  CrossvaultErrorCode code, {
  bool storeReset = false,
  List<String>? unreadableKeys,
}) =>
    throwsA(
      isA<CrossvaultException>()
          .having((e) => e.code, 'code', code)
          .having((e) => e.storeReset, 'storeReset', storeReset)
          .having(
            (e) => e.unreadableKeys,
            'unreadableKeys',
            unreadableKeys ?? anything,
          ),
    );

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  // The test hooks exist only in the Android example app.
  group('Android', () {
    final vault = Crossvault();
    const name = 'crossvault_it_android';
    final store = android(name);

    setUp(() async {
      Crossvault.reset();
      await vault.deleteAll(config: store);
    });

    testWidgets('a new store never creates a 1.x file', (tester) async {
      await vault.setValue('k', 'v', config: store);
      expect(await hook<bool>('legacyFileExists', name), isFalse);
      expect(await hook<bool>('keyExists', name), isTrue);
      expect(await hook<List<Object?>>('dataKeys', name), ['k']);
    });

    testWidgets('1.x values are migrated, then the 1.x file is deleted',
        (tester) async {
      await hook<void>('writeLegacy', name, {
        'values': {'a': '1', 'b': '', 'acct:1': 'ž 🔐'},
      });
      expect(await hook<bool>('legacyFileExists', name), isTrue);

      expect(await vault.getValue('a', config: store), '1');
      expect(await hook<bool>('legacyFileExists', name), isFalse);
      expect(await vault.readAll(config: store), {
        'a': '1',
        'b': '',
        'acct:1': 'ž 🔐',
      });
    });

    testWidgets('migration can be turned off; the 1.x backend still reads',
        (tester) async {
      await hook<void>('writeLegacy', name, {
        'values': {'a': '1', 'p:1': 'x', 'p:2': 'y'},
      });
      final noMigration = android(name, migrate: false);
      final legacy = android(
        name,
        backend: AndroidStorageBackend.encryptedSharedPreferences,
      );

      expect(await vault.getValue('a', config: noMigration), isNull);
      expect(await hook<bool>('legacyFileExists', name), isTrue);

      expect(await vault.getValue('a', config: legacy), '1');
      await vault.setValue('c', '3', config: legacy);
      expect(await vault.existsKey('c', config: legacy), isTrue);
      await vault.deleteAll(prefix: 'p:', config: legacy);
      expect(await vault.readAll(config: legacy), {'a': '1', 'c': '3'});
      await vault.deleteValue('c', config: legacy);

      await vault.deleteAll(config: legacy);
      expect(await hook<bool>('legacyFileExists', name), isFalse);
    });

    testWidgets('a corrupted value throws dataCorrupted and stays on disk',
        (tester) async {
      await vault.setValue('k', 'v', config: store);
      await vault.setValue('ok', 'fine', config: store);
      await hook<void>('corruptValue', name, {'key': 'k'});

      await expectLater(
        vault.getValue('k', config: store),
        throwsError(CrossvaultErrorCode.dataCorrupted),
      );
      await expectLater(
        vault.readAll(config: store),
        throwsError(CrossvaultErrorCode.dataCorrupted, unreadableKeys: ['k']),
      );
      expect(await vault.existsKey('k', config: store), isTrue);
      expect(await vault.getValue('ok', config: store), 'fine');
      expect(
        (await hook<List<Object?>>('dataKeys', name))!.toSet(),
        {'k', 'ok'},
      );

      try {
        await vault.getValue('k', config: store);
      } on CrossvaultException catch (e) {
        expect(e.nativeType, 'javax.crypto.AEADBadTagException');
      }
    });

    testWidgets('resetOnError wipes the store and still throws',
        (tester) async {
      await vault.setValue('k', 'v', config: store);
      await hook<void>('corruptValue', name, {'key': 'k'});

      await expectLater(
        vault.getValue('k', config: android(name, resetOnError: true)),
        throwsError(CrossvaultErrorCode.dataCorrupted, storeReset: true),
      );
      expect(await hook<List<Object?>>('dataKeys', name), isEmpty);
      expect(await hook<bool>('keyExists', name), isFalse);

      await vault.setValue('k', 'new', config: store);
      expect(await vault.getValue('k', config: store), 'new');
    });

    testWidgets('a missing Keystore key throws keyInvalidated, never crashes',
        (tester) async {
      // What a restore from backup looks like: the data file without its key.
      await vault.setValue('a:1', '1', config: store);
      await vault.setValue('a:2', '2', config: store);
      await hook<void>('deleteKey', name);

      expect(await vault.existsKey('a:1', config: store), isTrue);
      await expectLater(
        vault.getValue('a:1', config: store),
        throwsError(CrossvaultErrorCode.keyInvalidated),
      );
      await expectLater(
        vault.setValue('b', 'x', config: store),
        throwsError(CrossvaultErrorCode.keyInvalidated),
      );
      await expectLater(
        vault.readAll(config: store),
        throwsError(
          CrossvaultErrorCode.keyInvalidated,
          unreadableKeys: ['a:1', 'a:2'],
        ),
      );
      expect((await hook<List<Object?>>('dataKeys', name))!.length, 2);

      // deleteAll() is the way back.
      await vault.deleteAll(config: store);
      await vault.setValue('b', 'x', config: store);
      expect(await vault.readAll(config: store), {'b': 'x'});
    });

    testWidgets('resetOnError after a lost key', (tester) async {
      await vault.setValue('a', '1', config: store);
      await hook<void>('deleteKey', name);
      await expectLater(
        vault.readAll(config: android(name, resetOnError: true)),
        throwsError(CrossvaultErrorCode.keyInvalidated, storeReset: true),
      );
      expect(await vault.readAll(config: store), isEmpty);
    });
  }, skip: kIsWeb || !Platform.isAndroid);
}
