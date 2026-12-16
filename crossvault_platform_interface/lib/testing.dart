/// Test helpers for code that uses crossvault.
///
/// ```dart
/// import 'package:crossvault_platform_interface/testing.dart';
///
/// setUp(() {
///   CrossvaultPlatform.instance = FakeCrossvaultPlatform();
/// });
/// ```
library;

import 'dart:async';

import 'package:crossvault_platform_interface/crossvault_platform_interface.dart';

export 'package:crossvault_platform_interface/crossvault_platform_interface.dart';

/// One call recorded by [FakeCrossvaultPlatform].
class FakeCrossvaultCall {
  /// Creates a record.
  const FakeCrossvaultCall(
    this.method, {
    this.key,
    this.value,
    this.prefix,
    this.options,
  });

  /// The `CrossvaultChannel` method name, for example `setValue`.
  final String method;

  /// The key, for single-item methods.
  final String? key;

  /// The value, for `setValue`.
  final String? value;

  /// The prefix, for `readAll` / `deleteAll`.
  final String? prefix;

  /// The options passed by the caller.
  final CrossvaultOptions? options;

  @override
  String toString() =>
      'FakeCrossvaultCall($method, key: $key, prefix: $prefix)';
}

/// In-memory [CrossvaultPlatform] that follows the platform contract.
///
/// * Keeps one map per store; the store is derived from the options
///   ([storeIdOf]), so different services / preference names / namespaces
///   do not see each other.
/// * Validates arguments like the real implementations.
/// * Records every call in [calls].
/// * [failNext] makes the next calls throw.
/// * [delay] makes every call take time, and [maxConcurrentCalls] records
///   how many calls ran at once, to test serialization.
/// * Follows the authentication contract: `setValue` binds the item to
///   `requireAuthentication` (or throws `keystoreUnavailable` when
///   [availability] does not support it); `getValue` and `readAll` "show a
///   prompt" for protected items, recorded in [prompts] and answered by
///   [authenticate].
class FakeCrossvaultPlatform extends CrossvaultPlatform {
  /// Creates an empty fake. [initialValues] go into the default store.
  FakeCrossvaultPlatform({
    Map<String, String>? initialValues,
    this.delay = Duration.zero,
  }) {
    if (initialValues != null) {
      stores[storeIdOf(null)] = Map.of(initialValues);
    }
  }

  /// The stored data, by store id.
  final Map<String, Map<String, String>> stores = {};

  /// The protection of protected items, by store id and key. Items not
  /// listed are plain.
  final Map<String, Map<String, CrossvaultAuthentication>> protection = {};

  /// What [authenticationAvailability] returns, and what `setValue` with
  /// `requireAuthentication` checks. Defaults to
  /// [AuthenticationAvailability.biometric].
  AuthenticationAvailability availability =
      AuthenticationAvailability.biometric;

  /// Answers a prompt: `true` accepts it, `false` makes the call throw
  /// `authFailed`. Accepts every prompt by default.
  bool Function(AuthenticationPrompt prompt) authenticate = (_) => true;

  /// The prompts shown, in order.
  final List<AuthenticationPrompt> prompts = [];

  /// Every call, in the order received.
  final List<FakeCrossvaultCall> calls = [];

  /// How long each call takes.
  Duration delay;

  final List<Object> _pendingErrors = [];
  int _inFlight = 0;

  /// The highest number of calls that were running at the same time.
  int maxConcurrentCalls = 0;

  /// Makes the next call throw [error] (a `CrossvaultException` or any
  /// other object, to simulate a misbehaving implementation). Calls queue
  /// up: each call consumes one error.
  void failNext(Object error) => _pendingErrors.add(error);

  /// The store id for [options].
  ///
  /// Mirrors how the real implementations separate stores.
  static String storeIdOf(CrossvaultOptions? options) {
    if (options is IOSOptions) {
      return 'ios:${options.service}:${options.accessGroup ?? ''}';
    }
    if (options is MacOSOptions) {
      return 'macos:${options.service}:${options.accessGroup ?? ''}';
    }
    if (options is AndroidOptions) {
      return 'android:${options.sharedPreferencesName}';
    }
    if (options is WindowsOptions) {
      return 'windows:${options.prefix}';
    }
    if (options is LinuxOptions) {
      return 'linux:${options.collection}:${options.prefix ?? ''}';
    }
    if (options is WebOptions) {
      return 'web:${options.prefix}';
    }
    return 'default';
  }

  /// The default store (no options).
  Map<String, String> get values => _store(null);

  Map<String, String> _store(CrossvaultOptions? options) =>
      stores.putIfAbsent(storeIdOf(options), () => {});

  Future<T> _run<T>(
    FakeCrossvaultCall call,
    T Function() body,
  ) async {
    calls.add(call);
    _inFlight++;
    if (_inFlight > maxConcurrentCalls) maxConcurrentCalls = _inFlight;
    try {
      CrossvaultPlatform.validateArguments(
        key: call.key,
        options: call.options,
      );
      if (delay > Duration.zero) {
        await Future<void>.delayed(delay);
      } else {
        await Future<void>.value();
      }
      if (_pendingErrors.isNotEmpty) {
        throw _pendingErrors.removeAt(0);
      }
      return body();
    } finally {
      _inFlight--;
    }
  }

  @override
  Future<bool> existsKey(String key, {CrossvaultOptions? options}) => _run(
        FakeCrossvaultCall(
          CrossvaultChannel.existsKey,
          key: key,
          options: options,
        ),
        () => _store(options).containsKey(key),
      );

  @override
  Future<String?> getValue(String key, {CrossvaultOptions? options}) => _run(
        FakeCrossvaultCall(
          CrossvaultChannel.getValue,
          key: key,
          options: options,
        ),
        () {
          final value = _store(options)[key];
          if (value != null && _protection(options).containsKey(key)) {
            _prompt(options);
          }
          return value;
        },
      );

  @override
  Future<void> setValue(
    String key,
    String value, {
    CrossvaultOptions? options,
  }) =>
      _run(
        FakeCrossvaultCall(
          CrossvaultChannel.setValue,
          key: key,
          value: value,
          options: options,
        ),
        () {
          final requirement =
              options?.requireAuthentication ?? CrossvaultAuthentication.none;
          if (!availability.supports(requirement)) {
            throw CrossvaultException(
              CrossvaultErrorCode.keystoreUnavailable,
              message: 'The fake device has $availability, not enough for '
                  '${requirement.name}.',
            );
          }
          _store(options)[key] = value;
          if (requirement.isRequired) {
            _protection(options)[key] = requirement;
          } else {
            _protection(options).remove(key);
          }
        },
      );

  @override
  Future<void> deleteValue(String key, {CrossvaultOptions? options}) => _run(
        FakeCrossvaultCall(
          CrossvaultChannel.deleteValue,
          key: key,
          options: options,
        ),
        () {
          _store(options).remove(key);
          _protection(options).remove(key);
        },
      );

  @override
  Future<Map<String, String>> readAll({
    String? prefix,
    CrossvaultOptions? options,
  }) =>
      _run(
        FakeCrossvaultCall(
          CrossvaultChannel.readAll,
          prefix: prefix,
          options: options,
        ),
        () {
          final result = Map.fromEntries(
            _store(options).entries.where(
                  (e) => prefix == null || e.key.startsWith(prefix),
                ),
          );
          final protection = _protection(options);
          if (result.keys.any(protection.containsKey)) _prompt(options);
          return result;
        },
      );

  /// flutter_secure_storage values that [readFlutterSecureStorage] returns,
  /// by source.
  final Map<FlutterSecureStorageSource, Map<String, String>>
      flutterSecureStorage = {};

  /// flutter_secure_storage keys that exist but cannot be read, by source.
  final Map<FlutterSecureStorageSource, Map<String, CrossvaultException>>
      flutterSecureStorageFailures = {};

  @override
  Future<FlutterSecureStorageData> readFlutterSecureStorage(
    FlutterSecureStorageSource source,
  ) =>
      _run(
        const FakeCrossvaultCall(FlutterSecureStorageChannel.readAll),
        () {
          source.validate();
          return FlutterSecureStorageData(
            values: Map.of(flutterSecureStorage[source] ?? const {}),
            failures: Map.of(flutterSecureStorageFailures[source] ?? const {}),
          );
        },
      );

  @override
  Future<void> deleteFlutterSecureStorage(
    FlutterSecureStorageSource source,
    List<String> keys,
  ) =>
      _run(
        const FakeCrossvaultCall(FlutterSecureStorageChannel.delete),
        () {
          source.validate();
          flutterSecureStorage[source]?.removeWhere((k, _) => keys.contains(k));
          flutterSecureStorageFailures[source]
              ?.removeWhere((k, _) => keys.contains(k));
        },
      );

  @override
  Future<void> deleteAll({String? prefix, CrossvaultOptions? options}) => _run(
        FakeCrossvaultCall(
          CrossvaultChannel.deleteAll,
          prefix: prefix,
          options: options,
        ),
        () {
          bool matches(String key, Object? _) =>
              prefix == null || key.startsWith(prefix);
          _store(options).removeWhere(matches);
          _protection(options).removeWhere(matches);
        },
      );

  @override
  Future<AuthenticationAvailability> authenticationAvailability({
    CrossvaultOptions? options,
  }) =>
      _run(
        FakeCrossvaultCall(
          CrossvaultChannel.authenticationAvailability,
          options: options,
        ),
        () => availability,
      );

  Map<String, CrossvaultAuthentication> _protection(
    CrossvaultOptions? options,
  ) =>
      protection.putIfAbsent(storeIdOf(options), () => {});

  void _prompt(CrossvaultOptions? options) {
    final prompt =
        options?.authenticationPrompt ?? const AuthenticationPrompt();
    prompts.add(prompt);
    if (!authenticate(prompt)) {
      throw const CrossvaultException(
        CrossvaultErrorCode.authFailed,
        message: 'The fake prompt was cancelled.',
      );
    }
  }
}
