import 'package:crossvault_platform_interface/src/channel_contract.dart';
import 'package:crossvault_platform_interface/src/crossvault_exception.dart';
import 'package:crossvault_platform_interface/src/options/authentication.dart';
import 'package:crossvault_platform_interface/src/options/crossvault_options.dart';
import 'package:crossvault_platform_interface/src/options/storage_backends.dart';
import 'package:crossvault_platform_interface/src/options/windows_persist.dart';

/// Options for Windows.
///
/// A store is identified by [prefix] (the namespace). See STORAGE_LAYOUT.md
/// for file paths and the Credential Manager target names.
///
/// Defaults:
///
/// | Field | Default |
/// |---|---|
/// | [prefix] | `crossvault` ([defaultPrefix], same as 1.x) |
/// | [backend] | [WindowsStorageBackend.dpapiFile] |
/// | [migrateFromCredentialManager] | `true` |
/// | [storageDirectory] | `null`: `%LOCALAPPDATA%\<CompanyName>\<ProductName>\crossvault` |
/// | [persist] | [WindowsPersist.localMachine] (Credential Manager only) |
/// | [useTPM] | `false` |
/// | [requireAuthentication] | [CrossvaultAuthentication.none] (Windows Hello; [backend] `dpapiFile` only; `biometricOnly` is `unsupported`) |
/// | [authenticationPrompt] | `null` (the [AuthenticationPrompt] defaults) |
class WindowsOptions extends CrossvaultOptions {
  /// Creates Windows options. Omitted fields use the defaults above.
  const WindowsOptions({
    String? prefix,
    WindowsPersist? persist,
    bool? useTPM,
    WindowsStorageBackend? backend,
    bool? migrateFromCredentialManager,
    this.storageDirectory,
    super.requireAuthentication,
    super.authenticationPrompt,
  })  : _prefix = prefix,
        _persist = persist,
        _useTPM = useTPM,
        _backend = backend,
        _migrateFromCredentialManager = migrateFromCredentialManager;

  /// Namespace used when none is given (the 1.x value).
  static const String defaultPrefix = 'crossvault';

  final String? _prefix;
  final WindowsPersist? _persist;
  final bool? _useTPM;
  final WindowsStorageBackend? _backend;
  final bool? _migrateFromCredentialManager;

  /// The store namespace.
  ///
  /// DPAPI file backend: the sub-folder of the store. Credential Manager:
  /// the target-name prefix (`<prefix>:<key>`), as in 1.x. Sent on the
  /// channel as `namespace`. Letters, digits, `.`, `_` and `-` only.
  String get prefix => _prefix ?? defaultPrefix;

  /// The storage backend. Defaults to [WindowsStorageBackend.dpapiFile].
  WindowsStorageBackend get backend =>
      _backend ?? WindowsStorageBackend.dpapiFile;

  /// Whether the DPAPI file backend reads 1.x Credential Manager entries
  /// (`<prefix>:<key>`) it does not have yet, moves them into the file
  /// store and deletes the credential after a verified copy. Defaults to
  /// `true`. Ignored by the Credential Manager backend.
  bool get migrateFromCredentialManager =>
      _migrateFromCredentialManager ?? true;

  /// Absolute directory of the DPAPI file store, or `null` for
  /// `%LOCALAPPDATA%\<CompanyName>\<ProductName>\crossvault` (from the
  /// executable's version resource). Must not be a roaming folder.
  final String? storageDirectory;

  /// Credential Manager persistence. Only used by
  /// [WindowsStorageBackend.credentialManager]. Defaults to
  /// [WindowsPersist.localMachine]; `enterprise` is rejected.
  WindowsPersist get persist => _persist ?? WindowsPersist.localMachine;

  /// Whether to protect values with a TPM-bound key in addition to DPAPI.
  /// Defaults to `false`.
  ///
  /// If the TPM is missing or fails, the call throws
  /// `CrossvaultErrorCode.keystoreUnavailable`; there is no silent fallback.
  /// A platform that does not support TPM protection throws
  /// `CrossvaultErrorCode.unsupported`.
  bool get useTPM => _useTPM ?? false;

  @override
  WindowsOptions merge(CrossvaultOptions? other) {
    if (other is! WindowsOptions) return this;
    return WindowsOptions(
      prefix: other._prefix ?? _prefix,
      persist: other._persist ?? _persist,
      useTPM: other._useTPM ?? _useTPM,
      backend: other._backend ?? _backend,
      migrateFromCredentialManager:
          other._migrateFromCredentialManager ?? _migrateFromCredentialManager,
      storageDirectory: other.storageDirectory ?? storageDirectory,
      requireAuthentication:
          other.requireAuthenticationIfSet ?? requireAuthenticationIfSet,
      authenticationPrompt: mergePrompt(other),
    );
  }

  @override
  Map<String, Object?> toChannelArguments() => {
        CrossvaultChannel.argNamespace: prefix,
        CrossvaultChannel.argBackend: backend.name,
        CrossvaultChannel.argMigrateFromCredentialManager:
            migrateFromCredentialManager,
        CrossvaultChannel.argStorageDirectory: storageDirectory,
        CrossvaultChannel.argPersist: persist.name,
        CrossvaultChannel.argUseTPM: useTPM,
        ...authenticationArguments(),
      };

  static final RegExp _validName = RegExp(r'^[A-Za-z0-9._-]+$');
  static final RegExp _absolutePath = RegExp(r'^([A-Za-z]:[\\/]|\\\\)');

  @override
  void validate() {
    if (!_validName.hasMatch(prefix)) {
      throw CrossvaultException(
        CrossvaultErrorCode.invalidArgument,
        message: 'WindowsOptions.prefix "$prefix" must be non-empty and use '
            'only letters, digits, ".", "_" and "-".',
      );
    }
    if (persist.name == 'enterprise') {
      throw const CrossvaultException(
        CrossvaultErrorCode.invalidArgument,
        message: 'WindowsPersist.enterprise roams secrets off the device '
            'and is not supported. Use WindowsPersist.localMachine.',
      );
    }
    final dir = storageDirectory;
    if (dir != null && !_absolutePath.hasMatch(dir)) {
      throw CrossvaultException(
        CrossvaultErrorCode.invalidArgument,
        message: 'WindowsOptions.storageDirectory "$dir" must be an '
            'absolute path.',
      );
    }
    if (requireAuthentication.isRequired &&
        backend != WindowsStorageBackend.dpapiFile) {
      throw const CrossvaultException(
        CrossvaultErrorCode.invalidArgument,
        message: 'WindowsOptions.requireAuthentication needs '
            'WindowsStorageBackend.dpapiFile.',
      );
    }
  }

  @override
  bool operator ==(Object other) =>
      other is WindowsOptions &&
      other.prefix == prefix &&
      other.backend == backend &&
      other.migrateFromCredentialManager == migrateFromCredentialManager &&
      other.storageDirectory == storageDirectory &&
      other.persist == persist &&
      other.useTPM == useTPM &&
      authenticationEquals(other);

  @override
  int get hashCode => Object.hash(
        prefix,
        backend,
        migrateFromCredentialManager,
        storageDirectory,
        persist,
        useTPM,
        authenticationHashCode,
      );

  @override
  String toString() => 'WindowsOptions(prefix: $prefix, '
      'backend: ${backend.name}, '
      'migrateFromCredentialManager: $migrateFromCredentialManager, '
      'storageDirectory: $storageDirectory, persist: ${persist.name}, '
      'useTPM: $useTPM$authenticationToString)';
}
