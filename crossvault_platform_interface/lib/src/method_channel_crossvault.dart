import 'package:crossvault_platform_interface/src/channel_contract.dart';
import 'package:crossvault_platform_interface/src/crossvault_exception.dart';
import 'package:crossvault_platform_interface/src/crossvault_platform.dart';
import 'package:crossvault_platform_interface/src/flutter_secure_storage.dart';
import 'package:crossvault_platform_interface/src/options/authentication.dart';
import 'package:crossvault_platform_interface/src/options/crossvault_options.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// An implementation of [CrossvaultPlatform] that uses the `crossvault`
/// method channel.
///
/// Builds the payloads documented in [CrossvaultChannel] and converts every
/// `PlatformException` / `MissingPluginException` into a
/// [CrossvaultException]. The platform packages extend this class and only
/// override [resolveOptions].
class MethodChannelCrossvault extends CrossvaultPlatform {
  /// Creates the implementation. [channel] is for tests.
  MethodChannelCrossvault({MethodChannel? channel})
      : methodChannel = channel ?? const MethodChannel(CrossvaultChannel.name);

  /// The method channel used to interact with the native platform.
  @visibleForTesting
  final MethodChannel methodChannel;

  /// The options sent for a call.
  ///
  /// Platform packages return their own options type, using the defaults
  /// when [options] is `null` or belongs to another platform, so natives
  /// always receive every option key. The base implementation returns
  /// [options] unchanged.
  CrossvaultOptions? resolveOptions(CrossvaultOptions? options) => options;

  @override
  Future<bool> existsKey(String key, {CrossvaultOptions? options}) async {
    final result = await _invoke<bool>(
      CrossvaultChannel.existsKey,
      key: key,
      options: options,
    );
    return result ?? false;
  }

  @override
  Future<String?> getValue(String key, {CrossvaultOptions? options}) {
    return _invoke<String>(
      CrossvaultChannel.getValue,
      key: key,
      options: options,
    );
  }

  @override
  Future<void> setValue(
    String key,
    String value, {
    CrossvaultOptions? options,
  }) {
    return _invoke<void>(
      CrossvaultChannel.setValue,
      key: key,
      value: value,
      options: options,
    );
  }

  @override
  Future<void> deleteValue(String key, {CrossvaultOptions? options}) {
    return _invoke<void>(
      CrossvaultChannel.deleteValue,
      key: key,
      options: options,
    );
  }

  @override
  Future<Map<String, String>> readAll({
    String? prefix,
    CrossvaultOptions? options,
  }) async {
    final raw = await _invoke<Map<Object?, Object?>>(
      CrossvaultChannel.readAll,
      prefix: prefix,
      hasPrefix: true,
      options: options,
    );
    final result = <String, String>{};
    if (raw == null) return result;
    for (final entry in raw.entries) {
      final key = entry.key;
      final value = entry.value;
      if (key is! String || value is! String) {
        throw CrossvaultException(
          CrossvaultErrorCode.unknown,
          message: 'readAll returned a non-string entry: $key',
        );
      }
      if (prefix == null || key.startsWith(prefix)) {
        result[key] = value;
      }
    }
    return result;
  }

  @override
  Future<void> deleteAll({String? prefix, CrossvaultOptions? options}) {
    return _invoke<void>(
      CrossvaultChannel.deleteAll,
      prefix: prefix,
      hasPrefix: true,
      options: options,
    );
  }

  @override
  Future<AuthenticationAvailability> authenticationAvailability({
    CrossvaultOptions? options,
  }) async {
    final result = await _invoke<String>(
      CrossvaultChannel.authenticationAvailability,
      options: options,
    );
    return AuthenticationAvailability.fromWire(result);
  }

  @override
  Future<FlutterSecureStorageData> readFlutterSecureStorage(
    FlutterSecureStorageSource source,
  ) async {
    source.validate();
    final raw = await _invokeRaw<Object>(
      FlutterSecureStorageChannel.readAll,
      source.toChannelArguments(),
    );
    return FlutterSecureStorageData.fromChannel(raw);
  }

  @override
  Future<void> deleteFlutterSecureStorage(
    FlutterSecureStorageSource source,
    List<String> keys,
  ) async {
    source.validate();
    if (keys.isEmpty) return;
    await _invokeRaw<void>(FlutterSecureStorageChannel.delete, {
      ...source.toChannelArguments(),
      FlutterSecureStorageChannel.argKeys: keys,
    });
  }

  /// Builds the argument map for a call. Visible for tests.
  @visibleForTesting
  Map<String, Object?> buildArguments({
    String? key,
    String? value,
    String? prefix,
    bool hasPrefix = false,
    CrossvaultOptions? options,
  }) {
    final resolved = resolveOptions(options);
    CrossvaultPlatform.validateArguments(key: key, options: resolved);
    return <String, Object?>{
      if (key != null) CrossvaultChannel.argKey: key,
      if (value != null) CrossvaultChannel.argValue: value,
      if (hasPrefix) CrossvaultChannel.argKeyPrefix: prefix,
      ...?resolved?.toChannelArguments(),
    };
  }

  Future<T?> _invoke<T>(
    String method, {
    String? key,
    String? value,
    String? prefix,
    bool hasPrefix = false,
    CrossvaultOptions? options,
  }) async {
    final arguments = buildArguments(
      key: key,
      value: value,
      prefix: prefix,
      hasPrefix: hasPrefix,
      options: options,
    );
    return _invokeRaw<T>(method, arguments);
  }

  Future<T?> _invokeRaw<T>(
    String method,
    Map<String, Object?> arguments,
  ) async {
    try {
      return await methodChannel.invokeMethod<T>(method, arguments);
    } on PlatformException catch (e, stackTrace) {
      Error.throwWithStackTrace(
        CrossvaultException.fromPlatformException(e),
        stackTrace,
      );
    } on MissingPluginException catch (e, stackTrace) {
      Error.throwWithStackTrace(
        CrossvaultException.fromMissingPlugin(e),
        stackTrace,
      );
    }
  }
}
