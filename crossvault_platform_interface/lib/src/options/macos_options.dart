import 'package:crossvault_platform_interface/src/channel_contract.dart';
import 'package:crossvault_platform_interface/src/crossvault_exception.dart';
import 'package:crossvault_platform_interface/src/options/authentication.dart';
import 'package:crossvault_platform_interface/src/options/crossvault_options.dart';
import 'package:crossvault_platform_interface/src/options/macos_accessibility.dart';

/// Options for macOS (Keychain, `kSecClassGenericPassword`).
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
/// | [accessibility] | [MacOSAccessibility.afterFirstUnlockThisDeviceOnly] |
/// | [synchronizable] | `false` |
/// | [useDataProtectionKeychain] | `true` |
/// | [migrateFromFileKeychain] | `true` |
/// | [requireAuthentication] | [CrossvaultAuthentication.none] (needs [useDataProtectionKeychain]) |
/// | [authenticationPrompt] | `null` (the [AuthenticationPrompt] defaults) |
///
/// The data-protection keychain needs a signed app with an application
/// identifier (and `keychain-access-groups` when [accessGroup] is set).
/// Unsigned or ad-hoc signed builds get
/// `CrossvaultErrorCode.missingEntitlement`; crossvault never falls back to
/// the file-based keychain on its own.
class MacOSOptions extends CrossvaultOptions {
  /// Creates macOS options. Omitted fields use the defaults above.
  const MacOSOptions({
    String? service,
    this.accessGroup,
    bool? synchronizable,
    MacOSAccessibility? accessibility,
    bool? useDataProtectionKeychain,
    bool? migrateFromFileKeychain,
    super.requireAuthentication,
    super.authenticationPrompt,
  })  : _service = service,
        _synchronizable = synchronizable,
        _accessibility = accessibility,
        _useDataProtectionKeychain = useDataProtectionKeychain,
        _migrateFromFileKeychain = migrateFromFileKeychain;

  /// Keychain service used when none is given (the 1.x value).
  static const String defaultService = 'io.alexmelnyk.crossvault';

  /// Accessibility used when none is given.
  static const MacOSAccessibility defaultAccessibility =
      MacOSAccessibility.afterFirstUnlockThisDeviceOnly;

  final String? _service;
  final bool? _synchronizable;
  final MacOSAccessibility? _accessibility;
  final bool? _useDataProtectionKeychain;
  final bool? _migrateFromFileKeychain;

  /// The Keychain service (`kSecAttrService`).
  String get service => _service ?? defaultService;

  /// The Keychain access group (`kSecAttrAccessGroup`), including the team
  /// ID prefix, for example `ABCDE12345.com.example.shared`.
  final String? accessGroup;

  /// Whether new writes are synced through iCloud Keychain. Defaults to
  /// `false`. Cannot be combined with a `ThisDeviceOnly` accessibility.
  bool get synchronizable => _synchronizable ?? false;

  /// When the item can be read (`kSecAttrAccessible`).
  MacOSAccessibility get accessibility =>
      _accessibility ?? defaultAccessibility;

  /// Whether to use the data-protection keychain
  /// (`kSecUseDataProtectionKeychain`). Defaults to `true`.
  ///
  /// Set it to `false` only to keep the 1.x file-based keychain, for
  /// example in local unsigned debug builds.
  bool get useDataProtectionKeychain => _useDataProtectionKeychain ?? true;

  /// Whether items still in the file-based keychain (written by 1.x) are
  /// moved into the data-protection keychain when found. Defaults to
  /// `true`. Ignored when [useDataProtectionKeychain] is `false`.
  bool get migrateFromFileKeychain => _migrateFromFileKeychain ?? true;

  @override
  MacOSOptions merge(CrossvaultOptions? other) {
    if (other is! MacOSOptions) return this;
    return MacOSOptions(
      service: other._service ?? _service,
      accessGroup: other.accessGroup ?? accessGroup,
      synchronizable: other._synchronizable ?? _synchronizable,
      accessibility: other._accessibility ?? _accessibility,
      useDataProtectionKeychain:
          other._useDataProtectionKeychain ?? _useDataProtectionKeychain,
      migrateFromFileKeychain:
          other._migrateFromFileKeychain ?? _migrateFromFileKeychain,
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
        CrossvaultChannel.argUseDataProtectionKeychain:
            useDataProtectionKeychain,
        CrossvaultChannel.argMigrateFromFileKeychain: migrateFromFileKeychain,
        ...authenticationArguments(),
      };

  @override
  void validate() {
    if (service.isEmpty) {
      throw const CrossvaultException(
        CrossvaultErrorCode.invalidArgument,
        message: 'MacOSOptions.service must not be empty.',
      );
    }
    if (synchronizable && accessibility.isThisDeviceOnly) {
      throw CrossvaultException(
        CrossvaultErrorCode.invalidArgument,
        message: 'MacOSOptions.synchronizable cannot be combined with '
            '${accessibility.name}.',
      );
    }
    if (synchronizable && !useDataProtectionKeychain) {
      throw const CrossvaultException(
        CrossvaultErrorCode.invalidArgument,
        message: 'MacOSOptions.synchronizable requires '
            'useDataProtectionKeychain.',
      );
    }
    if (requireAuthentication.isRequired && synchronizable) {
      throw const CrossvaultException(
        CrossvaultErrorCode.invalidArgument,
        message: 'MacOSOptions.synchronizable cannot be combined with '
            'requireAuthentication: protected items never sync.',
      );
    }
    if (requireAuthentication.isRequired && !useDataProtectionKeychain) {
      throw const CrossvaultException(
        CrossvaultErrorCode.invalidArgument,
        message: 'MacOSOptions.requireAuthentication needs '
            'useDataProtectionKeychain: the file-based keychain has no '
            'biometric access control.',
      );
    }
  }

  @override
  bool operator ==(Object other) =>
      other is MacOSOptions &&
      other.service == service &&
      other.accessGroup == accessGroup &&
      other.synchronizable == synchronizable &&
      other.accessibility == accessibility &&
      other.useDataProtectionKeychain == useDataProtectionKeychain &&
      other.migrateFromFileKeychain == migrateFromFileKeychain &&
      authenticationEquals(other);

  @override
  int get hashCode => Object.hash(
        service,
        accessGroup,
        synchronizable,
        accessibility,
        useDataProtectionKeychain,
        migrateFromFileKeychain,
        authenticationHashCode,
      );

  @override
  String toString() => 'MacOSOptions(service: $service, '
      'accessGroup: $accessGroup, synchronizable: $synchronizable, '
      'accessibility: ${accessibility.name}, '
      'useDataProtectionKeychain: $useDataProtectionKeychain, '
      'migrateFromFileKeychain: $migrateFromFileKeychain'
      '$authenticationToString)';
}
