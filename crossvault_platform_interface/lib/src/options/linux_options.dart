import 'package:crossvault_platform_interface/src/channel_contract.dart';
import 'package:crossvault_platform_interface/src/crossvault_exception.dart';
import 'package:crossvault_platform_interface/src/options/authentication.dart';
import 'package:crossvault_platform_interface/src/options/crossvault_options.dart';

/// Options for Linux (Secret Service through libsecret).
///
/// A store is identified by [prefix] (the namespace) inside [collection].
/// Each value is one Secret Service item with the schema
/// `io.alexmelnyk.crossvault` and the attributes `store` = [prefix] and
/// `key` = the key. See STORAGE_LAYOUT.md.
///
/// Defaults:
///
/// | Field | Default |
/// |---|---|
/// | [prefix] | `null`: the application ID (`GApplication`), else the program name |
/// | [collection] | `default` ([defaultCollection], the user's default keyring) |
/// | [requireAuthentication] | [CrossvaultAuthentication.none]; any other value makes `setValue` throw `unsupported` |
///
/// The Secret Service is shared by every application of the user. Without a
/// [prefix], each app gets its own store from its application ID, so
/// `deleteAll()` of one app never touches another app's values.
class LinuxOptions extends CrossvaultOptions {
  /// Creates Linux options. Omitted fields use the defaults above.
  const LinuxOptions({
    this.prefix,
    String? collection,
    super.requireAuthentication,
    super.authenticationPrompt,
  }) : _collection = collection;

  /// Collection alias used when none is given: the user's default keyring.
  static const String defaultCollection = 'default';

  final String? _collection;

  /// The store namespace, stored in the `store` attribute of each item.
  ///
  /// `null` uses the application ID set by the runner
  /// (`APPLICATION_ID` in `linux/CMakeLists.txt`), or the program name when
  /// there is none. Sent on the channel as `namespace`. Letters, digits,
  /// `.`, `_` and `-` only.
  final String? prefix;

  /// The Secret Service collection that holds the items: an alias such as
  /// `default` or `session` (kept in memory until logout), or a collection
  /// object path (`/org/freedesktop/secrets/collection/...`).
  ///
  /// Defaults to [defaultCollection]. Reads and deletes only see items of
  /// this collection.
  String get collection => _collection ?? defaultCollection;

  @override
  LinuxOptions merge(CrossvaultOptions? other) {
    if (other is! LinuxOptions) return this;
    return LinuxOptions(
      prefix: other.prefix ?? prefix,
      collection: other._collection ?? _collection,
      requireAuthentication:
          other.requireAuthenticationIfSet ?? requireAuthenticationIfSet,
      authenticationPrompt: mergePrompt(other),
    );
  }

  @override
  Map<String, Object?> toChannelArguments() => {
        CrossvaultChannel.argNamespace: prefix,
        CrossvaultChannel.argCollection: collection,
      };

  static final RegExp _validName = RegExp(r'^[A-Za-z0-9._-]+$');
  static final RegExp _objectPath = RegExp(r'^(/[A-Za-z0-9_]+)+$');

  @override
  void validate() {
    final name = prefix;
    if (name != null && !_validName.hasMatch(name)) {
      throw CrossvaultException(
        CrossvaultErrorCode.invalidArgument,
        message: 'LinuxOptions.prefix "$name" must be non-empty and use only '
            'letters, digits, ".", "_" and "-".',
      );
    }
    final isAlias = _validName.hasMatch(collection);
    final isPath =
        collection.startsWith('/') && _objectPath.hasMatch(collection);
    if (!isAlias && !isPath) {
      throw CrossvaultException(
        CrossvaultErrorCode.invalidArgument,
        message: 'LinuxOptions.collection "$collection" must be an alias '
            '(letters, digits, ".", "_" and "-") or a D-Bus object path.',
      );
    }
  }

  @override
  bool operator ==(Object other) =>
      other is LinuxOptions &&
      other.prefix == prefix &&
      other.collection == collection &&
      authenticationEquals(other);

  @override
  int get hashCode => Object.hash(prefix, collection, authenticationHashCode);

  @override
  String toString() => 'LinuxOptions(prefix: $prefix, '
      'collection: $collection$authenticationToString)';
}
