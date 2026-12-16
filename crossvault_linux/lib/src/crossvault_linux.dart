import 'dart:convert';

import 'package:crossvault_platform_interface/crossvault_platform_interface.dart';
import 'package:flutter/services.dart';

/// The Linux implementation of [CrossvaultPlatform].
///
/// Uses the `crossvault` method channel described in [CrossvaultChannel].
/// Calls without LinuxOptions (or with another platform's options) use the
/// [LinuxOptions] defaults, so the native side always receives every option
/// key.
///
/// Values travel as UTF-8 bytes (`Uint8List`) in both directions, not as
/// strings: the standard codec of the Linux embedder ends a string at the
/// first U+0000, and a value may contain it. Keys never contain control
/// characters, so they stay strings.
class CrossvaultLinux extends MethodChannelCrossvault {
  /// Creates the Linux implementation.
  CrossvaultLinux({super.channel})
      : _channel = channel ?? const MethodChannel(CrossvaultChannel.name);

  final MethodChannel _channel;

  /// Registers this class as the default instance of [CrossvaultPlatform].
  static void registerWith() {
    CrossvaultPlatform.instance = CrossvaultLinux();
  }

  @override
  LinuxOptions resolveOptions(CrossvaultOptions? options) =>
      options is LinuxOptions ? options : const LinuxOptions();

  @override
  Future<String?> getValue(String key, {CrossvaultOptions? options}) async {
    final result = await _invoke<Object>(
      CrossvaultChannel.getValue,
      _arguments(key: key, options: options),
    );
    return result == null ? null : _decode(result, key);
  }

  @override
  Future<void> setValue(
    String key,
    String value, {
    CrossvaultOptions? options,
  }) async {
    final arguments = _arguments(key: key, options: options);
    final requirement = resolveOptions(options).requireAuthentication;
    if (requirement.isRequired) {
      throw CrossvaultException(
        CrossvaultErrorCode.unsupported,
        message: 'requireAuthentication (${requirement.name}) is not '
            'supported on Linux: the Secret Service has no per-item user '
            'authentication. The value was not stored.',
      );
    }
    await _invoke<void>(CrossvaultChannel.setValue, {
      ...arguments,
      CrossvaultChannel.argValue: Uint8List.fromList(utf8.encode(value)),
    });
  }

  @override
  Future<Map<String, String>> readAll({
    String? prefix,
    CrossvaultOptions? options,
  }) async {
    final raw = await _invoke<Map<Object?, Object?>>(
      CrossvaultChannel.readAll,
      _arguments(prefix: prefix, hasPrefix: true, options: options),
    );
    final result = <String, String>{};
    if (raw == null) return result;
    for (final entry in raw.entries) {
      final key = entry.key;
      final value = entry.value;
      if (key is! String || value == null) {
        throw CrossvaultException(
          CrossvaultErrorCode.unknown,
          message: 'readAll returned an invalid entry: $key',
        );
      }
      if (prefix == null || key.startsWith(prefix)) {
        result[key] = _decode(value, key);
      }
    }
    return result;
  }

  /// Always [AuthenticationAvailability.none]: Linux has no user
  /// authentication for stored values.
  @override
  Future<AuthenticationAvailability> authenticationAvailability({
    CrossvaultOptions? options,
  }) async {
    CrossvaultPlatform.validateArguments(options: resolveOptions(options));
    return AuthenticationAvailability.none;
  }

  Map<String, Object?> _arguments({
    String? key,
    String? prefix,
    bool hasPrefix = false,
    CrossvaultOptions? options,
  }) {
    final resolved = resolveOptions(options);
    CrossvaultPlatform.validateArguments(key: key, options: resolved);
    return <String, Object?>{
      if (key != null) CrossvaultChannel.argKey: key,
      if (hasPrefix) CrossvaultChannel.argKeyPrefix: prefix,
      ...resolved.toChannelArguments(),
    };
  }

  static String _decode(Object value, String key) {
    if (value is String) return value;
    if (value is Uint8List) {
      try {
        return utf8.decode(value);
      } on FormatException {
        // Falls through to the error below.
      }
    }
    throw CrossvaultException(
      CrossvaultErrorCode.dataCorrupted,
      message: 'The value of "$key" is not valid UTF-8.',
      details: {
        CrossvaultChannel.detailUnreadableKeys: [key],
      },
    );
  }

  Future<T?> _invoke<T>(String method, Map<String, Object?> arguments) async {
    try {
      return await _channel.invokeMethod<T>(method, arguments);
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
