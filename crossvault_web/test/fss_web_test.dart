// Runs in a browser: flutter test --platform chrome (add --wasm for
// dart2wasm).
//
// Fixtures are written in flutter_secure_storage's web format (see
// crossvault/FLUTTER_SECURE_STORAGE_FORMATS.md) with Web Crypto.
@TestOn('browser')
library;

import 'dart:convert';
import 'dart:js_interop';
import 'dart:math';
import 'dart:typed_data';

import 'package:crossvault_platform_interface/crossvault_platform_interface.dart';
import 'package:crossvault_web/crossvault_web.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:web/web.dart' as web;

const publicKey = 'crossvault_fss_test';
const source = FlutterSecureStorageSource(webPublicKey: publicKey);

final _random = Random.secure();

Uint8List randomBytes(int n) =>
    Uint8List.fromList(List.generate(n, (_) => _random.nextInt(256)));

web.SubtleCrypto get subtle => web.window.crypto.subtle;

extension type _AesGcmParams._(JSObject _) implements JSObject {
  external factory _AesGcmParams({String name, JSUint8Array iv, int length});
}

/// What flutter_secure_storage_web writes: a key entry and value entries.
class FssWriter {
  FssWriter(this.storage, {this.wrapKey, this.wrapKeyIv});

  final web.Storage storage;
  final Uint8List? wrapKey;
  final Uint8List? wrapKeyIv;
  late final Uint8List rawKey = randomBytes(32);

  Future<web.CryptoKey> _key() => subtle
      .importKey(
        'raw',
        rawKey.toJS,
        'AES-GCM'.toJS,
        true,
        ['encrypt'.toJS].toJS,
      )
      .toDart;

  Future<void> writeKey() async {
    if (wrapKey == null) {
      storage.setItem(publicKey, base64Encode(rawKey));
      return;
    }
    final wrapping = await subtle
        .importKey(
          'raw',
          wrapKey!.toJS,
          'AES-GCM'.toJS,
          true,
          ['wrapKey'.toJS].toJS,
        )
        .toDart;
    final wrapped = await subtle
        .wrapKey(
          'raw',
          await _key(),
          wrapping,
          _AesGcmParams(name: 'AES-GCM', iv: wrapKeyIv!.toJS, length: 256),
        )
        .toDart;
    storage.setItem(
      publicKey,
      base64Encode((wrapped! as JSArrayBuffer).toDart.asUint8List()),
    );
  }

  Future<void> write(String key, String value) async {
    final iv = randomBytes(12);
    final encrypted = await subtle
        .encrypt(
          _AesGcmParams(name: 'AES-GCM', iv: iv.toJS, length: 256),
          await _key(),
          utf8.encode(value).toJS,
        )
        .toDart;
    storage.setItem(
      '$publicKey.$key',
      '${base64Encode(iv)}.'
          '${base64Encode((encrypted! as JSArrayBuffer).toDart.asUint8List())}',
    );
  }
}

void clear(web.Storage storage) {
  final names = [
    for (var i = 0; i < storage.length; i++) storage.key(i)!,
  ].where((n) => n == publicKey || n.startsWith('$publicKey.'));
  for (final name in names.toList()) {
    storage.removeItem(name);
  }
}

const values = {
  'token': 'abc123',
  'empty': '',
  'ключ 🔑': 'значение 🔐\u0000 end',
  'with.dot': 'value',
};

void main() {
  final platform = CrossvaultWeb();

  setUp(() {
    clear(web.window.localStorage);
    clear(web.window.sessionStorage);
  });
  tearDown(() {
    clear(web.window.localStorage);
    clear(web.window.sessionStorage);
  });

  test('reads values with a raw key', () async {
    final writer = FssWriter(web.window.localStorage);
    await writer.writeKey();
    for (final MapEntry(:key, :value) in values.entries) {
      await writer.write(key, value);
    }
    web.window.localStorage.setItem('unrelated', 'x');

    final data = await platform.readFlutterSecureStorage(source);
    expect(data.values, values);
    expect(data.failures, isEmpty);
    web.window.localStorage.removeItem('unrelated');
  });

  test('reads values with a wrapped key', () async {
    final wrapKey = randomBytes(32);
    final wrapKeyIv = randomBytes(12);
    final writer = FssWriter(
      web.window.localStorage,
      wrapKey: wrapKey,
      wrapKeyIv: wrapKeyIv,
    );
    await writer.writeKey();
    await writer.write('k', 'wrapped');

    final wrapped = FlutterSecureStorageSource(
      webPublicKey: publicKey,
      webWrapKey: base64Encode(wrapKey),
      webWrapKeyIv: base64Encode(wrapKeyIv),
    );
    expect((await platform.readFlutterSecureStorage(wrapped)).values, {
      'k': 'wrapped',
    });

    // Without the wrap key, the key entry is not a usable raw key.
    final unwrapped = await platform.readFlutterSecureStorage(source);
    expect(unwrapped.values, isEmpty);
    expect(unwrapped.failures.keys, ['k']);
  });

  test('reads session storage', () async {
    final writer = FssWriter(web.window.sessionStorage);
    await writer.writeKey();
    await writer.write('k', 'session');
    const session = FlutterSecureStorageSource(
      webPublicKey: publicKey,
      webUseSessionStorage: true,
    );
    expect((await platform.readFlutterSecureStorage(session)).values, {
      'k': 'session',
    });
    expect((await platform.readFlutterSecureStorage(source)).values, isEmpty);
  });

  test('an empty storage reads as empty and writes nothing', () async {
    final data = await platform.readFlutterSecureStorage(source);
    expect(data.values, isEmpty);
    expect(data.failures, isEmpty);
    expect(web.window.localStorage.getItem(publicKey), isNull);
  });

  test('reports values it cannot read', () async {
    final writer = FssWriter(web.window.localStorage);
    await writer.writeKey();
    await writer.write('good', 'v');
    web.window.localStorage
      ..setItem('$publicKey.noDot', 'abc')
      ..setItem('$publicKey.badBase64', '%%%.%%%')
      ..setItem(
        '$publicKey.otherKey',
        '${base64Encode(randomBytes(12))}.${base64Encode(randomBytes(40))}',
      );

    final data = await platform.readFlutterSecureStorage(source);
    expect(data.values, {'good': 'v'});
    expect(
      data.failures.map((k, e) => MapEntry(k, e.code)),
      {
        'noDot': CrossvaultErrorCode.dataCorrupted,
        'badBase64': CrossvaultErrorCode.dataCorrupted,
        'otherKey': CrossvaultErrorCode.dataCorrupted,
      },
    );
  });

  test('values without the key entry are keyInvalidated', () async {
    final writer = FssWriter(web.window.localStorage);
    await writer.write('k', 'v');
    final data = await platform.readFlutterSecureStorage(source);
    expect(data.failures['k']?.code, CrossvaultErrorCode.keyInvalidated);
  });

  test('delete removes only the given values', () async {
    final writer = FssWriter(web.window.localStorage);
    await writer.writeKey();
    await writer.write('a', '1');
    await writer.write('b', '2');
    await platform.deleteFlutterSecureStorage(source, ['a', 'missing']);
    expect((await platform.readFlutterSecureStorage(source)).values, {
      'b': '2',
    });
    expect(web.window.localStorage.getItem(publicKey), isNotNull);
  });

  test('rejects an invalid source', () {
    expect(
      () => platform.readFlutterSecureStorage(
        const FlutterSecureStorageSource(webPublicKey: ''),
      ),
      throwsA(isA<CrossvaultException>()),
    );
  });
}
