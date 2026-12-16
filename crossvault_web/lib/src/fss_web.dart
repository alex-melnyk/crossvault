import 'dart:convert';
import 'dart:js_interop';
import 'dart:typed_data';

import 'package:crossvault_platform_interface/crossvault_platform_interface.dart';
import 'package:crossvault_web/src/idb.dart';
import 'package:web/web.dart' as web;

/// Reads and deletes flutter_secure_storage's web data: the values in
/// `localStorage` (or `sessionStorage`) under `<publicKey>.<key>`, encrypted
/// with the AES-GCM key stored, raw or wrapped, under `<publicKey>`.
///
/// See crossvault/FLUTTER_SECURE_STORAGE_FORMATS.md.
class FssWeb {
  /// Reads from [storage] with [subtle].
  FssWeb(this.storage, this.subtle);

  /// The page's storage, as the source chooses.
  factory FssWeb.forSource(FlutterSecureStorageSource source) {
    final storage = source.webUseSessionStorage
        ? web.window.sessionStorage
        : web.window.localStorage;
    return FssWeb(storage, _crypto!.subtle);
  }

  /// `localStorage` or `sessionStorage`.
  final web.Storage storage;

  /// Web Crypto.
  final web.SubtleCrypto subtle;

  /// Every value of [source]. Keys whose value cannot be decrypted are in
  /// [FlutterSecureStorageData.failures].
  Future<FlutterSecureStorageData> read(
    FlutterSecureStorageSource source,
  ) async {
    final entries = _entries(source);
    if (entries.isEmpty) return const FlutterSecureStorageData();

    final values = <String, String>{};
    final failures = <String, CrossvaultException>{};
    web.CryptoKey? key;
    CrossvaultException? keyError;
    try {
      key = await _key(source);
    } on CrossvaultException catch (e) {
      keyError = e;
    }
    for (final MapEntry(key: name, value: raw) in entries.entries) {
      if (key == null) {
        failures[name] = keyError ??
            const CrossvaultException(
              CrossvaultErrorCode.keyInvalidated,
              message: 'The flutter_secure_storage key entry is missing.',
            );
        continue;
      }
      try {
        values[name] = await _decrypt(key, raw);
      } on CrossvaultException catch (e) {
        failures[name] = e;
      }
    }
    return FlutterSecureStorageData(values: values, failures: failures);
  }

  /// Removes the entries of [keys]. Leaves the key entry in place.
  void delete(FlutterSecureStorageSource source, List<String> keys) {
    for (final key in keys) {
      storage.removeItem('${source.webPublicKey}.$key');
    }
  }

  Map<String, String> _entries(FlutterSecureStorageSource source) {
    final prefix = '${source.webPublicKey}.';
    final entries = <String, String>{};
    for (var i = 0; i < storage.length; i++) {
      final name = storage.key(i);
      if (name == null || !name.startsWith(prefix)) continue;
      final value = storage.getItem(name);
      if (value != null) entries[name.substring(prefix.length)] = value;
    }
    return entries;
  }

  static JSObject _aesGcm(Uint8List iv) =>
      _AesGcmParams(name: 'AES-GCM', iv: iv.toJS, length: 256);

  static Uint8List _base64(String text, String what) {
    try {
      return base64Decode(text);
    } on FormatException {
      throw CrossvaultException(
        CrossvaultErrorCode.dataCorrupted,
        message: '$what is not valid Base64.',
      );
    }
  }

  Future<web.CryptoKey?> _key(FlutterSecureStorageSource source) async {
    final stored = storage.getItem(source.webPublicKey);
    if (stored == null) return null;
    final raw = _base64(stored, 'The flutter_secure_storage key entry');
    final usage = ['decrypt'.toJS].toJS;
    try {
      final wrapKey = source.webWrapKey;
      if (wrapKey == null || wrapKey.isEmpty) {
        return await subtle
            .importKey('raw', raw.toJS, 'AES-GCM'.toJS, false, usage)
            .toDart;
      }
      final iv = _base64(source.webWrapKeyIv ?? '', 'webWrapKeyIv');
      final unwrapping = await subtle
          .importKey(
            'raw',
            _base64(wrapKey, 'webWrapKey').toJS,
            'AES-GCM'.toJS,
            false,
            ['unwrapKey'.toJS].toJS,
          )
          .toDart;
      return await subtle
          .unwrapKey(
            'raw',
            raw.toJS,
            unwrapping,
            _aesGcm(iv),
            'AES-GCM'.toJS,
            false,
            usage,
          )
          .toDart;
    } on CrossvaultException {
      rethrow;
    } catch (e) {
      final error = JsDomError.from(e);
      throw CrossvaultException(
        CrossvaultErrorCode.keyInvalidated,
        message: 'The flutter_secure_storage key cannot be used '
            '(${error.name}); check webWrapKey and webWrapKeyIv.',
        details: {CrossvaultChannel.detailNativeType: error.name},
      );
    }
  }

  Future<String> _decrypt(web.CryptoKey key, String entry) async {
    final parts = entry.split('.');
    if (parts.length != 2) {
      throw const CrossvaultException(
        CrossvaultErrorCode.dataCorrupted,
        message: 'The stored value is not "<IV>.<ciphertext>".',
      );
    }
    final iv = _base64(parts[0], 'The IV');
    final ciphertext = _base64(parts[1], 'The ciphertext');
    final JSAny? plaintext;
    try {
      plaintext =
          await subtle.decrypt(_aesGcm(iv), key, ciphertext.toJS).toDart;
    } catch (e) {
      final error = JsDomError.from(e);
      throw CrossvaultException(
        CrossvaultErrorCode.dataCorrupted,
        message: 'The value cannot be decrypted (${error.name}).',
        details: {CrossvaultChannel.detailNativeType: error.name},
      );
    }
    try {
      return utf8.decode((plaintext! as JSArrayBuffer).toDart.asUint8List());
    } on FormatException {
      throw const CrossvaultException(
        CrossvaultErrorCode.dataCorrupted,
        message: 'The decrypted value is not valid UTF-8.',
      );
    }
  }
}

@JS('crypto')
external web.Crypto? get _crypto;

extension type _AesGcmParams._(JSObject _) implements JSObject {
  external factory _AesGcmParams({String name, JSUint8Array iv, int length});
}
