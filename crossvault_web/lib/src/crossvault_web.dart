import 'dart:async';
import 'dart:convert';
import 'dart:js_interop';
import 'dart:math';

import 'package:crossvault_platform_interface/crossvault_platform_interface.dart';
import 'package:crossvault_web/src/fss_web.dart';
import 'package:crossvault_web/src/idb.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_web_plugins/flutter_web_plugins.dart';
import 'package:web/web.dart' as web;

/// The web implementation of [CrossvaultPlatform].
///
/// Each store ([WebOptions.prefix]) is an IndexedDB database named
/// `crossvault:<prefix>` with two object stores:
///
/// * `keys`: one AES-256-GCM `CryptoKey` under `aes-gcm`, created with
///   `extractable: false`, so its bytes can never be read by script.
/// * `values`: one record per item, keyed by the item key. The record is a
///   `Uint8Array`: a format byte (`1`), a random 12-byte IV, then the
///   AES-GCM ciphertext and tag of the UTF-8 value. The item key is the
///   additional authenticated data, so a record moved to another key does
///   not decrypt.
///
/// Calls without [WebOptions] (or with another platform's options) use the
/// [WebOptions] defaults. Calls run one at a time in the page, and across
/// the tabs of the origin through the Web Locks API when it is available.
class CrossvaultWeb extends CrossvaultPlatform {
  /// Creates the web implementation.
  CrossvaultWeb();

  /// Registers this class as the default instance of [CrossvaultPlatform].
  static void registerWith(Registrar registrar) {
    CrossvaultPlatform.instance = CrossvaultWeb();
  }

  /// The IndexedDB database name of the store [prefix].
  static String databaseName(String prefix) => 'crossvault:$prefix';

  /// The object store that holds the encryption key.
  @visibleForTesting
  static const String keysStore = 'keys';

  /// The object store that holds the encrypted values.
  @visibleForTesting
  static const String valuesStore = 'values';

  /// The record of [keysStore] that holds the `CryptoKey`.
  @visibleForTesting
  static const String keyRecord = 'aes-gcm';

  static const int _formatVersion = 1;
  static const int _ivBytes = 12;
  static const int _tagBytes = 16;

  static final Map<String, Future<web.IDBDatabase>> _databases = {};
  static Future<void> _tail = Future<void>.value();
  static final Random _random = Random.secure();

  @override
  Future<bool> existsKey(String key, {CrossvaultOptions? options}) {
    return _call('existsKey', options, key: key, (db, store) async {
      late web.IDBRequest count;
      await runTransaction(db, const [valuesStore], 'readonly', (tx) {
        count = tx.objectStore(valuesStore).count(key.toJS);
      });
      return (count.result! as JSNumber).toDartInt > 0;
    });
  }

  @override
  Future<String?> getValue(String key, {CrossvaultOptions? options}) {
    return _call('getValue', options, key: key, (db, store) async {
      late web.IDBRequest value;
      late web.IDBRequest cryptoKey;
      await runTransaction(db, const [keysStore, valuesStore], 'readonly', (
        tx,
      ) {
        value = tx.objectStore(valuesStore).get(key.toJS);
        cryptoKey = tx.objectStore(keysStore).get(keyRecord.toJS);
      });
      final raw = value.result;
      if (raw == null) return null;
      return _open(store, _cryptoKeyOf(cryptoKey.result, store), key, raw);
    });
  }

  @override
  Future<void> setValue(
    String key,
    String value, {
    CrossvaultOptions? options,
  }) {
    final requirement = options is WebOptions
        ? options.requireAuthentication
        : CrossvaultAuthentication.none;
    if (requirement.isRequired) {
      return Future.error(
        CrossvaultException(
          CrossvaultErrorCode.unsupported,
          message: 'requireAuthentication (${requirement.name}) is not '
              'supported on the web: browsers have no user authentication '
              'for stored keys. The value was not stored.',
        ),
      );
    }
    return _call('setValue', options, key: key, (db, store) async {
      final cryptoKey = await _keyForWrite(db, store);
      final sealed = await _seal(cryptoKey, key, value);
      await runTransaction(db, const [valuesStore], 'readwrite', (tx) {
        tx.objectStore(valuesStore).put(sealed.toJS, key.toJS);
      });
    });
  }

  @override
  Future<void> deleteValue(String key, {CrossvaultOptions? options}) {
    return _call('deleteValue', options, key: key, (db, store) {
      return runTransaction(db, const [valuesStore], 'readwrite', (tx) {
        tx.objectStore(valuesStore).delete(key.toJS);
      });
    });
  }

  @override
  Future<Map<String, String>> readAll({
    String? prefix,
    CrossvaultOptions? options,
  }) {
    return _call('readAll', options, (db, store) async {
      final range = prefixRange(prefix);
      late web.IDBRequest keys;
      late web.IDBRequest values;
      late web.IDBRequest cryptoKey;
      await runTransaction(db, const [keysStore, valuesStore], 'readonly', (
        tx,
      ) {
        final objects = tx.objectStore(valuesStore);
        keys = range == null ? objects.getAllKeys() : objects.getAllKeys(range);
        values = range == null ? objects.getAll() : objects.getAll(range);
        cryptoKey = tx.objectStore(keysStore).get(keyRecord.toJS);
      });
      final keyList = (keys.result! as JSArray<JSAny?>).toDart;
      final valueList = (values.result! as JSArray<JSAny?>).toDart;
      final entries = <String, JSAny?>{};
      for (var i = 0; i < keyList.length; i++) {
        final itemKey = keyList[i];
        if (itemKey == null || !itemKey.typeofEquals('string')) continue;
        final name = (itemKey as JSString).toDart;
        if (prefix != null && !name.startsWith(prefix)) continue;
        entries[name] = valueList[i];
      }
      if (entries.isEmpty) return <String, String>{};

      final web.CryptoKey aesKey;
      try {
        aesKey = _cryptoKeyOf(cryptoKey.result, store);
      } on CrossvaultException catch (e) {
        throw CrossvaultException(
          e.code,
          message: e.message,
          details: {
            CrossvaultChannel.detailUnreadableKeys: entries.keys.toList()
              ..sort(),
          },
        );
      }

      final result = <String, String>{};
      final failures = <String, CrossvaultException>{};
      for (final entry in entries.entries) {
        try {
          result[entry.key] =
              await _open(store, aesKey, entry.key, entry.value);
        } on CrossvaultException catch (e) {
          failures[entry.key] = e;
        }
      }
      if (failures.isNotEmpty) {
        final first = failures.values.firstWhere(
          (e) => e.code == CrossvaultErrorCode.keyInvalidated,
          orElse: () => failures.values.first,
        );
        throw CrossvaultException(
          first.code,
          message: 'readAll: ${failures.length} of ${entries.length} values '
              'in store "$store" cannot be read.',
          details: {
            CrossvaultChannel.detailUnreadableKeys: failures.keys.toList()
              ..sort(),
          },
        );
      }
      return result;
    });
  }

  @override
  Future<void> deleteAll({String? prefix, CrossvaultOptions? options}) {
    return _call('deleteAll', options, (db, store) {
      if (prefix == null) {
        // The whole store, key included, so a store whose key is gone
        // becomes usable again; the next setValue creates a new key.
        return runTransaction(db, const [keysStore, valuesStore], 'readwrite',
            (tx) {
          tx.objectStore(valuesStore).clear();
          tx.objectStore(keysStore).clear();
        });
      }
      return runTransaction(db, const [valuesStore], 'readwrite', (tx) {
        tx.objectStore(valuesStore).delete(prefixRange(prefix));
      });
    });
  }

  // Calls.

  /// Validates the arguments, checks the browser, then runs [body] after
  /// every earlier call, holding the store's Web Lock.
  @override
  Future<FlutterSecureStorageData> readFlutterSecureStorage(
    FlutterSecureStorageSource source,
  ) async {
    source.validate();
    _checkEnvironment();
    return FssWeb.forSource(source).read(source);
  }

  @override
  Future<void> deleteFlutterSecureStorage(
    FlutterSecureStorageSource source,
    List<String> keys,
  ) async {
    source.validate();
    _checkEnvironment();
    FssWeb.forSource(source).delete(source, keys);
  }

  Future<T> _call<T>(
    String method,
    CrossvaultOptions? options,
    Future<T> Function(web.IDBDatabase db, String store) body, {
    String? key,
  }) async {
    final webOptions = options is WebOptions ? options : const WebOptions();
    CrossvaultPlatform.validateArguments(key: key, options: webOptions);
    final factory = _checkEnvironment();
    final store = webOptions.prefix;

    final previous = _tail;
    final done = Completer<void>();
    _tail = done.future;
    try {
      await previous;
      return await _withWebLock(databaseName(store), () async {
        try {
          return await body(await _database(factory, store), store);
        } on JsDomError catch (e) {
          if (e.name != 'InvalidStateError') rethrow;
          // The connection was closed (another tab deleted or upgraded the
          // database). Open it again once.
          _databases.remove(store);
          return await body(await _database(factory, store), store);
        }
      });
    } on CrossvaultException {
      rethrow;
    } on JsDomError catch (e, stackTrace) {
      Error.throwWithStackTrace(_fromDomError(e, method), stackTrace);
    } catch (e, stackTrace) {
      Error.throwWithStackTrace(
        CrossvaultException(
          CrossvaultErrorCode.unknown,
          message: '$method: $e',
        ),
        stackTrace,
      );
    } finally {
      done.complete();
    }
  }

  static web.IDBFactory _checkEnvironment() {
    if (_isSecureContext != true) {
      throw const CrossvaultException(
        CrossvaultErrorCode.unsupported,
        message: 'crossvault needs a secure context (HTTPS or localhost) '
            'for Web Crypto.',
      );
    }
    if (_crypto?.maybeSubtle == null) {
      throw const CrossvaultException(
        CrossvaultErrorCode.unsupported,
        message: 'Web Crypto (crypto.subtle) is not available.',
      );
    }
    final factory = _indexedDB;
    if (factory == null) {
      throw const CrossvaultException(
        CrossvaultErrorCode.unsupported,
        message: 'IndexedDB is not available in this browser context.',
      );
    }
    return factory;
  }

  static Future<web.IDBDatabase> _database(
    web.IDBFactory factory,
    String store,
  ) {
    return _databases.putIfAbsent(store, () async {
      try {
        final db = await openDatabase(
          factory,
          databaseName(store),
          const [keysStore, valuesStore],
        );
        // Let another tab delete or upgrade the database.
        db.onversionchange = (web.Event _) {
          db.close();
          _databases.remove(store);
        }.toJS;
        db.onclose = (web.Event _) {
          _databases.remove(store);
        }.toJS;
        return db;
      } catch (e) {
        _databases.remove(store);
        rethrow;
      }
    });
  }

  /// Runs [body] while holding the Web Lock [name], so calls from other
  /// tabs of the origin wait. Runs [body] directly when the browser has no
  /// Web Locks.
  static Future<T> _withWebLock<T>(String name, Future<T> Function() body) {
    final locks = web.window.navigator.maybeLocks;
    if (locks == null) return body();
    final result = Completer<T>();
    JSPromise<JSAny?> granted(JSAny? lock) {
      return body().then(result.complete, onError: result.completeError).toJS;
    }

    locks.request(name, granted.toJS).toDart.then(
      (_) {},
      onError: (Object e, StackTrace s) {
        if (!result.isCompleted) result.completeError(JsDomError.from(e), s);
      },
    );
    return result.future;
  }

  static CrossvaultException _fromDomError(JsDomError e, String method) {
    final code = switch (e.name) {
      'QuotaExceededError' => CrossvaultErrorCode.storageFull,
      'UnknownError' ||
      'InvalidStateError' ||
      'AbortError' ||
      'TimeoutError' ||
      'VersionError' ||
      'NotFoundError' =>
        CrossvaultErrorCode.keystoreUnavailable,
      _ => CrossvaultErrorCode.unknown,
    };
    return CrossvaultException(
      code,
      message: '$method: ${e.message}',
      details: {CrossvaultChannel.detailNativeType: e.name},
    );
  }

  // Encryption.

  static String _missingKeyMessage(String store) =>
      'Store "$store" has data but its encryption key is missing. '
      'Call deleteAll() to start over.';

  static web.CryptoKey _cryptoKeyOf(JSAny? raw, String store) {
    if (raw == null) {
      throw CrossvaultException(
        CrossvaultErrorCode.keyInvalidated,
        message: _missingKeyMessage(store),
      );
    }
    if (!raw.instanceOfString('CryptoKey')) {
      throw CrossvaultException(
        CrossvaultErrorCode.keyInvalidated,
        message: 'The encryption key of store "$store" is not a CryptoKey. '
            'Call deleteAll() to start over.',
      );
    }
    return raw as web.CryptoKey;
  }

  /// The store's key, created when the store is empty.
  static Future<web.CryptoKey> _keyForWrite(
    web.IDBDatabase db,
    String store,
  ) async {
    for (var attempt = 0;; attempt++) {
      late web.IDBRequest existing;
      late web.IDBRequest count;
      await runTransaction(db, const [keysStore, valuesStore], 'readonly', (
        tx,
      ) {
        existing = tx.objectStore(keysStore).get(keyRecord.toJS);
        count = tx.objectStore(valuesStore).count();
      });
      final raw = existing.result;
      if (raw != null) return _cryptoKeyOf(raw, store);
      if ((count.result! as JSNumber).toDartInt > 0) {
        throw CrossvaultException(
          CrossvaultErrorCode.keyInvalidated,
          message: _missingKeyMessage(store),
        );
      }

      final web.CryptoKey created;
      try {
        created = (await _subtle
            .generateKey(
              _AesKeyGenParams(name: 'AES-GCM', length: 256),
              false,
              ['encrypt'.toJS, 'decrypt'.toJS].toJS,
            )
            .toDart)! as web.CryptoKey;
      } catch (e) {
        final error = JsDomError.from(e);
        throw CrossvaultException(
          CrossvaultErrorCode.keystoreUnavailable,
          message: 'Creating the encryption key failed: ${error.message}',
          details: {CrossvaultChannel.detailNativeType: error.name},
        );
      }
      try {
        await runTransaction(db, const [keysStore], 'readwrite', (tx) {
          tx.objectStore(keysStore).add(created, keyRecord.toJS);
        });
        return created;
      } on JsDomError catch (e) {
        // Another tab created the key first: use that one.
        if (e.name != 'ConstraintError' || attempt > 0) rethrow;
      }
    }
  }

  static Future<Uint8List> _seal(
    web.CryptoKey key,
    String itemKey,
    String value,
  ) async {
    final iv = Uint8List(_ivBytes);
    for (var i = 0; i < iv.length; i++) {
      iv[i] = _random.nextInt(256);
    }
    final JSAny? encrypted;
    try {
      encrypted = await _subtle
          .encrypt(
            _AesGcmParams(
              name: 'AES-GCM',
              iv: iv.toJS,
              additionalData: _utf8(itemKey).toJS,
            ),
            key,
            _utf8(value).toJS,
          )
          .toDart;
    } catch (e) {
      final error = JsDomError.from(e);
      throw CrossvaultException(
        CrossvaultErrorCode.keystoreUnavailable,
        message: 'Encryption failed: ${error.message}',
        details: {CrossvaultChannel.detailNativeType: error.name},
      );
    }
    final ciphertext = (encrypted! as JSArrayBuffer).toDart.asUint8List();
    return Uint8List(1 + _ivBytes + ciphertext.length)
      ..[0] = _formatVersion
      ..setRange(1, 1 + _ivBytes, iv)
      ..setRange(1 + _ivBytes, 1 + _ivBytes + ciphertext.length, ciphertext);
  }

  static Future<String> _open(
    String store,
    web.CryptoKey key,
    String itemKey,
    JSAny? raw,
  ) async {
    if (raw == null || !raw.instanceOfString('Uint8Array')) {
      throw _corrupted('The stored value is not a byte array.');
    }
    final envelope = (raw as JSUint8Array).toDart;
    if (envelope.length < 1 + _ivBytes + _tagBytes) {
      throw _corrupted('The stored value is too short.');
    }
    if (envelope[0] != _formatVersion) {
      throw _corrupted('Unknown format version ${envelope[0]}.');
    }
    final JSAny? plaintext;
    try {
      plaintext = await _subtle
          .decrypt(
            _AesGcmParams(
              name: 'AES-GCM',
              iv: Uint8List.sublistView(envelope, 1, 1 + _ivBytes).toJS,
              additionalData: _utf8(itemKey).toJS,
            ),
            key,
            Uint8List.sublistView(envelope, 1 + _ivBytes).toJS,
          )
          .toDart;
    } catch (e) {
      final error = JsDomError.from(e);
      throw CrossvaultException(
        CrossvaultErrorCode.dataCorrupted,
        message: 'The value of "$itemKey" in store "$store" cannot be '
            'decrypted (${error.name}).',
        details: {CrossvaultChannel.detailNativeType: error.name},
      );
    }
    try {
      return utf8.decode((plaintext! as JSArrayBuffer).toDart.asUint8List());
    } on FormatException {
      throw _corrupted('The decrypted value is not valid UTF-8.');
    }
  }

  static CrossvaultException _corrupted(String message) =>
      CrossvaultException(CrossvaultErrorCode.dataCorrupted, message: message);

  static Uint8List _utf8(String text) => utf8.encode(text);

  static web.SubtleCrypto get _subtle => _crypto!.maybeSubtle!;
}

@JS('isSecureContext')
external bool? get _isSecureContext;

@JS('indexedDB')
external web.IDBFactory? get _indexedDB;

@JS('crypto')
external web.Crypto? get _crypto;

extension on web.Crypto {
  @JS('subtle')
  external web.SubtleCrypto? get maybeSubtle;
}

extension on web.Navigator {
  @JS('locks')
  external web.LockManager? get maybeLocks;
}

extension type _AesKeyGenParams._(JSObject _) implements JSObject {
  external factory _AesKeyGenParams({String name, int length});
}

extension type _AesGcmParams._(JSObject _) implements JSObject {
  external factory _AesGcmParams({
    String name,
    JSUint8Array iv,
    JSUint8Array additionalData,
  });
}
