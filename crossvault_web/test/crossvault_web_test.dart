// Runs in a browser: flutter test --platform chrome (add --wasm for
// dart2wasm).
@TestOn('browser')
library;

import 'dart:convert';
import 'dart:js_interop';

import 'package:crossvault_platform_interface/crossvault_platform_interface.dart';
import 'package:crossvault_web/crossvault_web.dart';
import 'package:crossvault_web/src/idb.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_web_plugins/flutter_web_plugins.dart';
import 'package:web/web.dart' as web;

const mainStore = WebOptions(prefix: 'crossvault_test_main');
const other = WebOptions(prefix: 'crossvault_test_other');

Matcher throwsCode(CrossvaultErrorCode code) => throwsA(
      isA<CrossvaultException>().having((e) => e.code, 'code', code),
    );

/// Direct access to a store's database, to look at or damage records.
class RawStore {
  RawStore._(this.db);

  static Future<RawStore> open(WebOptions options) async {
    final db = await openDatabase(
      web.window.indexedDB,
      CrossvaultWeb.databaseName(options.prefix),
      const [CrossvaultWeb.keysStore, CrossvaultWeb.valuesStore],
    );
    return RawStore._(db);
  }

  final web.IDBDatabase db;

  Future<JSAny?> get(String store, String key) async {
    late web.IDBRequest request;
    await runTransaction(db, [store], 'readonly', (tx) {
      request = tx.objectStore(store).get(key.toJS);
    });
    return request.result;
  }

  Future<void> put(String store, String key, JSAny? value) {
    return runTransaction(db, [store], 'readwrite', (tx) {
      tx.objectStore(store).put(value, key.toJS);
    });
  }

  Future<void> delete(String store, String key) {
    return runTransaction(db, [store], 'readwrite', (tx) {
      tx.objectStore(store).delete(key.toJS);
    });
  }

  Future<Uint8List> value(String key) async =>
      ((await get(CrossvaultWeb.valuesStore, key))! as JSUint8Array).toDart;

  void close() => db.close();
}

extension type _KeyInfo._(JSObject _) implements JSObject {
  external bool get extractable;
  external String get type;
  external _Algorithm get algorithm;
  external JSArray<JSString> get usages;
}

extension type _Algorithm._(JSObject _) implements JSObject {
  external String get name;
  external int get length;
}

void main() {
  final vault = CrossvaultWeb();

  setUp(() async {
    await vault.deleteAll(options: mainStore);
    await vault.deleteAll(options: other);
    await vault.deleteAll();
  });

  test('registerWith sets the platform instance', () {
    CrossvaultWeb.registerWith(webPluginRegistrar);
    expect(CrossvaultPlatform.instance, isA<CrossvaultWeb>());
  });

  test('set, get, exists, delete', () async {
    expect(await vault.getValue('k', options: mainStore), isNull);
    expect(await vault.existsKey('k', options: mainStore), isFalse);

    await vault.setValue('k', 'v1', options: mainStore);
    expect(await vault.getValue('k', options: mainStore), 'v1');
    expect(await vault.existsKey('k', options: mainStore), isTrue);

    await vault.setValue('k', 'v2', options: mainStore);
    expect(await vault.getValue('k', options: mainStore), 'v2');

    await vault.deleteValue('k', options: mainStore);
    expect(await vault.getValue('k', options: mainStore), isNull);
    expect(await vault.existsKey('k', options: mainStore), isFalse);
    await vault.deleteValue('k', options: mainStore);
  });

  test('empty, unicode and large values round-trip', () async {
    const key = 'ключ/鍵/🔑';
    const value = 'значение 値 🔐 \u0000 end';
    final huge = 'ž' * (512 * 1024);
    await vault.setValue('empty', '', options: mainStore);
    await vault.setValue(key, value, options: mainStore);
    await vault.setValue('huge', huge, options: mainStore);
    expect(await vault.existsKey('empty', options: mainStore), isTrue);
    expect(await vault.getValue('empty', options: mainStore), '');
    expect(await vault.getValue(key, options: mainStore), value);
    expect(await vault.getValue('huge', options: mainStore), huge);
  });

  test('no options or other platform options use the default store', () async {
    await vault.setValue('k', 'default');
    expect(
      await vault.getValue('k', options: const WindowsOptions(prefix: 'x')),
      'default',
    );
    expect(await vault.getValue('k', options: const WebOptions()), 'default');
    expect(await vault.getValue('k', options: mainStore), isNull);
  });

  test('readAll and deleteAll with prefix', () async {
    await vault.setValue('account:1:token', 'a', options: mainStore);
    await vault.setValue('account:1:db', 'b', options: mainStore);
    await vault.setValue('account:10:token', 'c', options: mainStore);
    await vault.setValue('Account:1:case', 'd', options: mainStore);
    await vault.setValue('account:1', 'e', options: mainStore);

    expect(await vault.readAll(prefix: 'account:1:', options: mainStore), {
      'account:1:token': 'a',
      'account:1:db': 'b',
    });
    expect(await vault.readAll(prefix: 'zzz', options: mainStore), isEmpty);
    expect((await vault.readAll(prefix: '', options: mainStore)).length, 5);
    expect((await vault.readAll(options: mainStore)).length, 5);

    await vault.deleteAll(prefix: 'account:1:', options: mainStore);
    expect(await vault.readAll(options: mainStore), {
      'account:10:token': 'c',
      'Account:1:case': 'd',
      'account:1': 'e',
    });
  });

  test('prefixes ending in U+FFFF match exactly', () async {
    await vault.setValue('a￿', '1', options: mainStore);
    await vault.setValue('a￿b', '2', options: mainStore);
    await vault.setValue('b', '3', options: mainStore);
    expect(await vault.readAll(prefix: 'a￿', options: mainStore), {
      'a￿': '1',
      'a￿b': '2',
    });
    await vault.deleteAll(prefix: 'a￿', options: mainStore);
    expect(await vault.readAll(options: mainStore), {'b': '3'});
  });

  test('stores are isolated', () async {
    await vault.setValue('k', 'main', options: mainStore);
    await vault.setValue('k', 'other', options: other);
    expect(await vault.getValue('k', options: mainStore), 'main');
    expect(await vault.getValue('k', options: other), 'other');

    await vault.deleteAll(options: mainStore);
    expect(await vault.getValue('k', options: mainStore), isNull);
    expect(await vault.readAll(options: other), {'k': 'other'});
  });

  test('the key is a non-extractable AES-256-GCM CryptoKey', () async {
    await vault.setValue('k', 'v', options: mainStore);
    final raw = await RawStore.open(mainStore);
    addTearDown(raw.close);
    final key =
        (await raw.get(CrossvaultWeb.keysStore, CrossvaultWeb.keyRecord))!;
    expect(key.instanceOfString('CryptoKey'), isTrue);
    final info = key as _KeyInfo;
    expect(info.extractable, isFalse);
    expect(info.type, 'secret');
    expect(info.algorithm.name, 'AES-GCM');
    expect(info.algorithm.length, 256);
    expect(
      info.usages.toDart.map((u) => u.toDart).toSet(),
      {'encrypt', 'decrypt'},
    );
  });

  test('values are stored encrypted with a fresh IV', () async {
    const secret = 'plain-text-secret-value';
    await vault.setValue('a', secret, options: mainStore);
    await vault.setValue('b', secret, options: mainStore);
    final raw = await RawStore.open(mainStore);
    addTearDown(raw.close);
    final a = await raw.value('a');
    final b = await raw.value('b');
    expect(a[0], 1);
    expect(a.length, 1 + 12 + utf8.encode(secret).length + 16);
    expect(latin1.decode(a, allowInvalid: true), isNot(contains(secret)));
    expect(a.sublist(1, 13), isNot(b.sublist(1, 13)));
  });

  test('a damaged value throws dataCorrupted, never null', () async {
    await vault.setValue('good', 'g', options: mainStore);
    await vault.setValue('bad', 'b', options: mainStore);
    final raw = await RawStore.open(mainStore);
    addTearDown(raw.close);
    final bytes = Uint8List.fromList(await raw.value('bad'));
    bytes[bytes.length - 1] ^= 1;
    await raw.put(CrossvaultWeb.valuesStore, 'bad', bytes.toJS);

    expect(await vault.existsKey('bad', options: mainStore), isTrue);
    await expectLater(
      vault.getValue('bad', options: mainStore),
      throwsCode(CrossvaultErrorCode.dataCorrupted),
    );
    await expectLater(
      vault.readAll(options: mainStore),
      throwsA(
        isA<CrossvaultException>()
            .having((e) => e.code, 'code', CrossvaultErrorCode.dataCorrupted)
            .having((e) => e.unreadableKeys, 'unreadableKeys', ['bad']),
      ),
    );
    expect(
        await vault.readAll(prefix: 'go', options: mainStore), {'good': 'g'});

    await raw.put(CrossvaultWeb.valuesStore, 'bad', 'text'.toJS);
    await expectLater(
      vault.getValue('bad', options: mainStore),
      throwsCode(CrossvaultErrorCode.dataCorrupted),
    );
    await raw.put(CrossvaultWeb.valuesStore, 'bad', Uint8List(3).toJS);
    await expectLater(
      vault.getValue('bad', options: mainStore),
      throwsCode(CrossvaultErrorCode.dataCorrupted),
    );
  });

  test('a value copied to another key does not decrypt', () async {
    await vault.setValue('a', 'secret', options: mainStore);
    final raw = await RawStore.open(mainStore);
    addTearDown(raw.close);
    await raw.put(CrossvaultWeb.valuesStore, 'b', (await raw.value('a')).toJS);
    await expectLater(
      vault.getValue('b', options: mainStore),
      throwsCode(CrossvaultErrorCode.dataCorrupted),
    );
  });

  test('a missing key with values throws keyInvalidated until deleteAll',
      () async {
    await vault.setValue('a', '1', options: mainStore);
    await vault.setValue('b', '2', options: mainStore);
    final raw = await RawStore.open(mainStore);
    addTearDown(raw.close);
    await raw.delete(CrossvaultWeb.keysStore, CrossvaultWeb.keyRecord);

    expect(await vault.existsKey('a', options: mainStore), isTrue);
    expect(await vault.getValue('missing', options: mainStore), isNull);
    await expectLater(
      vault.getValue('a', options: mainStore),
      throwsCode(CrossvaultErrorCode.keyInvalidated),
    );
    await expectLater(
      vault.setValue('c', '3', options: mainStore),
      throwsCode(CrossvaultErrorCode.keyInvalidated),
    );
    await expectLater(
      vault.readAll(options: mainStore),
      throwsA(
        isA<CrossvaultException>()
            .having((e) => e.code, 'code', CrossvaultErrorCode.keyInvalidated)
            .having((e) => e.unreadableKeys, 'unreadableKeys', ['a', 'b']),
      ),
    );

    await vault.deleteAll(options: mainStore);
    await vault.setValue('c', '3', options: mainStore);
    expect(await vault.readAll(options: mainStore), {'c': '3'});
  });

  test('deleteAll without prefix replaces the key', () async {
    await vault.setValue('a', '1', options: mainStore);
    final raw = await RawStore.open(mainStore);
    addTearDown(raw.close);
    final before =
        await raw.get(CrossvaultWeb.keysStore, CrossvaultWeb.keyRecord);
    await vault.deleteAll(options: mainStore);
    expect(
      await raw.get(CrossvaultWeb.keysStore, CrossvaultWeb.keyRecord),
      isNull,
    );
    await vault.setValue('a', '1', options: mainStore);
    final after =
        await raw.get(CrossvaultWeb.keysStore, CrossvaultWeb.keyRecord);
    expect(after, isNotNull);
    expect(identical(before, after), isFalse);
  });

  test('a key record that is not a CryptoKey throws keyInvalidated', () async {
    final raw = await RawStore.open(mainStore);
    addTearDown(raw.close);
    await raw.put(
      CrossvaultWeb.keysStore,
      CrossvaultWeb.keyRecord,
      'junk'.toJS,
    );
    await expectLater(
      vault.setValue('a', '1', options: mainStore),
      throwsCode(CrossvaultErrorCode.keyInvalidated),
    );
  });

  test('concurrent calls keep order and never fail', () async {
    final futures = <Future<Object?>>[
      for (var i = 0; i < 50; i++) ...[
        vault.setValue('race', '$i', options: mainStore),
        vault.getValue('race', options: mainStore),
      ],
    ];
    final results = await Future.wait(futures);
    for (var i = 0; i < 50; i++) {
      expect(results[i * 2 + 1], '$i');
    }
    expect(await vault.getValue('race', options: mainStore), '49');
  });

  test('a failed call does not block the next one', () async {
    final failing = vault.setValue('', 'v', options: mainStore);
    final next = vault.setValue('k', 'v', options: mainStore);
    await expectLater(failing, throwsCode(CrossvaultErrorCode.invalidArgument));
    await next;
    expect(await vault.getValue('k', options: mainStore), 'v');
  });

  test('invalid arguments are typed errors', () async {
    await expectLater(
      vault.getValue('', options: mainStore),
      throwsCode(CrossvaultErrorCode.invalidArgument),
    );
    await expectLater(
      vault.setValue('a\nb', 'v', options: mainStore),
      throwsCode(CrossvaultErrorCode.invalidArgument),
    );
    await expectLater(
      vault.readAll(options: const WebOptions(prefix: 'a/b')),
      throwsCode(CrossvaultErrorCode.invalidArgument),
    );
  });

  test('database name', () {
    expect(CrossvaultWeb.databaseName('app'), 'crossvault:app');
    expect(kIsWeb, isTrue);
  });

  test('requireAuthentication is unsupported and stores nothing', () async {
    for (final requirement in [
      CrossvaultAuthentication.biometricOrDeviceCredential,
      CrossvaultAuthentication.biometricOnly,
    ]) {
      await expectLater(
        vault.setValue(
          'k',
          'v',
          options: WebOptions(
            prefix: mainStore.prefix,
            requireAuthentication: requirement,
          ),
        ),
        throwsCode(CrossvaultErrorCode.unsupported),
      );
    }
    expect(await vault.existsKey('k', options: mainStore), isFalse);
    await vault.setValue(
      'k',
      'v',
      options: WebOptions(
        prefix: mainStore.prefix,
        requireAuthentication: CrossvaultAuthentication.none,
        authenticationPrompt: const AuthenticationPrompt(reason: 'r'),
      ),
    );
    expect(await vault.getValue('k', options: mainStore), 'v');
  });

  test('authenticationAvailability is none', () async {
    expect(
      await vault.authenticationAvailability(options: mainStore),
      AuthenticationAvailability.none,
    );
  });
}
