import 'package:crossvault_platform_interface/src/crossvault_exception.dart';
import 'package:crossvault_platform_interface/src/flutter_secure_storage.dart';
import 'package:crossvault_platform_interface/src/method_channel_crossvault.dart';
import 'package:crossvault_platform_interface/src/options/authentication.dart';
import 'package:crossvault_platform_interface/src/options/crossvault_options.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';

/// The interface that implementations of crossvault must implement.
///
/// Platform implementations should extend this class (or
/// [MethodChannelCrossvault]) rather than implement it, so that new methods
/// get a default implementation.
///
/// ## Contract
///
/// * Every method throws only `CrossvaultException`.
/// * [getValue] returns `null` only when the key does not exist. A key that
///   exists but cannot be read throws (`deviceLocked`, `dataCorrupted`,
///   `keyInvalidated`, ...); it is never reported as missing.
/// * [existsKey] returns `false` only when the key does not exist.
/// * [setValue] completes only after the value is durably stored.
/// * [deleteValue] succeeds when the key does not exist.
/// * Keys must be non-empty and free of control characters. Values may be
///   any string, including the empty string.
/// * `prefix` in [readAll] and [deleteAll] is a case-sensitive
///   `startsWith` filter on keys; `null` means every key of the store.
/// * A store never sees or deletes items of another store (another
///   service / access group, preferences name or namespace).
/// * Implementations must be safe to call concurrently from several
///   isolates or engines in one process; each single operation is atomic.
/// * [setValue] binds the item to `options.requireAuthentication`, or throws
///   `unsupported` / `keystoreUnavailable`; it never stores a value with
///   less protection than asked. See `CrossvaultChannel` (Authentication)
///   for which calls prompt.
abstract class CrossvaultPlatform extends PlatformInterface {
  /// Constructs a CrossvaultPlatform.
  CrossvaultPlatform() : super(token: _token);

  static final Object _token = Object();

  static CrossvaultPlatform _instance = MethodChannelCrossvault();

  /// The default instance of [CrossvaultPlatform] to use.
  ///
  /// Defaults to [MethodChannelCrossvault].
  static CrossvaultPlatform get instance => _instance;

  /// Platform-specific implementations set this with their own class that
  /// extends [CrossvaultPlatform] when they register themselves.
  static set instance(CrossvaultPlatform instance) {
    PlatformInterface.verifyToken(instance, _token);
    _instance = instance;
  }

  static final RegExp _controlCharacters = RegExp(r'[\u0000-\u001F\u007F]');

  /// Throws [CrossvaultException] with [CrossvaultErrorCode.invalidArgument]
  /// when [key] is empty or contains a control character (U+0000-U+001F,
  /// U+007F), or when [options] are invalid.
  ///
  /// The key rule is the same on every platform, so a key that works on one
  /// platform works on all of them. Implementations call this before
  /// touching storage.
  static void validateArguments({String? key, CrossvaultOptions? options}) {
    if (key != null && key.isEmpty) {
      throw const CrossvaultException(
        CrossvaultErrorCode.invalidArgument,
        message: 'Key must not be empty.',
      );
    }
    if (key != null && _controlCharacters.hasMatch(key)) {
      throw const CrossvaultException(
        CrossvaultErrorCode.invalidArgument,
        message: 'Key must not contain control characters.',
      );
    }
    options?.validate();
  }

  /// Whether an item with [key] exists.
  ///
  /// Returns `false` only when the item does not exist.
  Future<bool> existsKey(String key, {CrossvaultOptions? options}) {
    throw UnimplementedError('existsKey() has not been implemented.');
  }

  /// The value stored under [key], or `null` if there is none.
  Future<String?> getValue(String key, {CrossvaultOptions? options}) {
    throw UnimplementedError('getValue() has not been implemented.');
  }

  /// Stores [value] under [key], replacing any existing value.
  Future<void> setValue(
    String key,
    String value, {
    CrossvaultOptions? options,
  }) {
    throw UnimplementedError('setValue() has not been implemented.');
  }

  /// Deletes the value stored under [key], if any.
  Future<void> deleteValue(String key, {CrossvaultOptions? options}) {
    throw UnimplementedError('deleteValue() has not been implemented.');
  }

  /// Returns every item of the store whose key starts with [prefix] (every
  /// item when [prefix] is `null`).
  ///
  /// If any matching item cannot be read, throws `CrossvaultException`
  /// (`dataCorrupted` or `keyInvalidated`) listing the keys in
  /// `CrossvaultException.unreadableKeys`.
  Future<Map<String, String>> readAll({
    String? prefix,
    CrossvaultOptions? options,
  }) {
    throw UnimplementedError('readAll() has not been implemented.');
  }

  /// Deletes every item of the store whose key starts with [prefix] (every
  /// item of the store when [prefix] is `null`).
  Future<void> deleteAll({String? prefix, CrossvaultOptions? options}) {
    throw UnimplementedError('deleteAll() has not been implemented.');
  }

  /// Which user authentication can protect values written with [options]
  /// right now. Never prompts.
  ///
  /// The default implementation returns [AuthenticationAvailability.none]:
  /// an implementation that does not support `requireAuthentication` must
  /// make `setValue` with it throw `unsupported`, never store the value
  /// unprotected.
  Future<AuthenticationAvailability> authenticationAvailability({
    CrossvaultOptions? options,
  }) async {
    return AuthenticationAvailability.none;
  }

  /// Reads every value flutter_secure_storage stored in [source].
  ///
  /// Never creates anything: a source that does not exist reads as empty.
  /// A value that exists but cannot be read is listed in
  /// [FlutterSecureStorageData.failures]; the call throws only when the
  /// source as a whole cannot be read.
  Future<FlutterSecureStorageData> readFlutterSecureStorage(
    FlutterSecureStorageSource source,
  ) {
    throw UnimplementedError(
      'readFlutterSecureStorage() has not been implemented.',
    );
  }

  /// Deletes the values of [keys] from flutter_secure_storage's [source].
  /// Missing keys are ignored.
  Future<void> deleteFlutterSecureStorage(
    FlutterSecureStorageSource source,
    List<String> keys,
  ) {
    throw UnimplementedError(
      'deleteFlutterSecureStorage() has not been implemented.',
    );
  }
}
