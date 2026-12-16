import 'package:crossvault_platform_interface/src/channel_contract.dart';
import 'package:crossvault_platform_interface/src/crossvault_exception.dart';
import 'package:crossvault_platform_interface/src/options/authentication.dart';
import 'package:crossvault_platform_interface/src/options/crossvault_options.dart';
import 'package:crossvault_platform_interface/src/options/ios_accessibility.dart';

/// Options for iOS (Keychain, `kSecClassGenericPassword`).
///
/// One item is identified by ([service], key, [accessGroup]). See
/// STORAGE_LAYOUT.md for the exact attributes.
///
/// Defaults:
///
/// | Field | Default |
/// |---|---|
/// | [service] | `io.alexmelnyk.crossvault` ([defaultService], same as 1.x) |
/// | [accessGroup] | `null` (the app's default access group) |
/// | [accessibility] | [IOSAccessibility.afterFirstUnlockThisDeviceOnly] |
/// | [synchronizable] | `false` |
/// | [requireAuthentication] | [CrossvaultAuthentication.none] |
/// | [authenticationPrompt] | `null` (the [AuthenticationPrompt] defaults) |
///
/// To read items written by `flutter_secure_storage`, use
/// `service: 'flutter_secure_storage_service'` and the same access group.
class IOSOptions extends CrossvaultOptions {
  /// Creates iOS options. Omitted fields use the defaults above.
  const IOSOptions({
    String? service,
    this.accessGroup,
    bool? synchronizable,
    IOSAccessibility? accessibility,
    super.requireAuthentication,
    super.authenticationPrompt,
  })  : _service = service,
        _synchronizable = synchronizable,
        _accessibility = accessibility;

  /// Keychain service used when none is given (the 1.x value).
  static const String defaultService = 'io.alexmelnyk.crossvault';

  /// Accessibility used when none is given.
  static const IOSAccessibility defaultAccessibility =
      IOSAccessibility.afterFirstUnlockThisDeviceOnly;

  final String? _service;
  final bool? _synchronizable;
  final IOSAccessibility? _accessibility;

  /// The Keychain service (`kSecAttrService`). Every item of a store shares
  /// it; `readAll` and `deleteAll` only see items of this service.
  String get service => _service ?? defaultService;

  /// The Keychain access group (`kSecAttrAccessGroup`) for sharing items
  /// between apps and extensions of the same team, for example
  /// `ABCDE12345.com.example.shared`. Must be listed in the app's
  /// `keychain-access-groups` entitlement.
  ///
  /// `null` uses the app's default access group.
  final String? accessGroup;

  /// Whether new writes are synced through iCloud Keychain
  /// (`kSecAttrSynchronizable`). Defaults to `false`.
  ///
  /// Synced items leave the device. Do not enable it for keys or database
  /// passphrases. Cannot be combined with a `ThisDeviceOnly` accessibility.
  bool get synchronizable => _synchronizable ?? false;

  /// When the item can be read (`kSecAttrAccessible`). Applied on every
  /// write, so rewriting a 1.x item moves it to the new class.
  IOSAccessibility get accessibility => _accessibility ?? defaultAccessibility;

  @override
  IOSOptions merge(CrossvaultOptions? other) {
    if (other is! IOSOptions) return this;
    return IOSOptions(
      service: other._service ?? _service,
      accessGroup: other.accessGroup ?? accessGroup,
      synchronizable: other._synchronizable ?? _synchronizable,
      accessibility: other._accessibility ?? _accessibility,
      requireAuthentication:
          other.requireAuthenticationIfSet ?? requireAuthenticationIfSet,
      authenticationPrompt: mergePrompt(other),
    );
  }

  @override
  Map<String, Object?> toChannelArguments() => {
        CrossvaultChannel.argService: service,
        CrossvaultChannel.argAccessGroup: accessGroup,
        CrossvaultChannel.argAccessibility: accessibility.name,
        CrossvaultChannel.argSynchronizable: synchronizable,
        ...authenticationArguments(),
      };

  @override
  void validate() {
    if (service.isEmpty) {
      throw const CrossvaultException(
        CrossvaultErrorCode.invalidArgument,
        message: 'IOSOptions.service must not be empty.',
      );
    }
    if (synchronizable && accessibility.isThisDeviceOnly) {
      throw CrossvaultException(
        CrossvaultErrorCode.invalidArgument,
        message: 'IOSOptions.synchronizable cannot be combined with '
            '${accessibility.name}.',
      );
    }
    if (synchronizable && requireAuthentication.isRequired) {
      throw const CrossvaultException(
        CrossvaultErrorCode.invalidArgument,
        message: 'IOSOptions.synchronizable cannot be combined with '
            'requireAuthentication: protected items never sync.',
      );
    }
  }

  @override
  bool operator ==(Object other) =>
      other is IOSOptions &&
      other.service == service &&
      other.accessGroup == accessGroup &&
      other.synchronizable == synchronizable &&
      other.accessibility == accessibility &&
      authenticationEquals(other);

  @override
  int get hashCode => Object.hash(
        service,
        accessGroup,
        synchronizable,
        accessibility,
        authenticationHashCode,
      );

  @override
  String toString() => 'IOSOptions(service: $service, '
      'accessGroup: $accessGroup, synchronizable: $synchronizable, '
      'accessibility: ${accessibility.name}$authenticationToString)';
}
