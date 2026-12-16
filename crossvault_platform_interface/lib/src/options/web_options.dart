import 'package:crossvault_platform_interface/src/channel_contract.dart';
import 'package:crossvault_platform_interface/src/crossvault_exception.dart';
import 'package:crossvault_platform_interface/src/options/crossvault_options.dart';

/// Options for the web.
///
/// A store is identified by [prefix] (the namespace): each store is its own
/// IndexedDB database, `crossvault:<prefix>`, with its own encryption key.
///
/// | Field | Default |
/// |---|---|
/// | [prefix] | `crossvault` ([defaultPrefix]) |
class WebOptions extends CrossvaultOptions {
  /// Creates web options. Omitted fields use the defaults above.
  const WebOptions({String? prefix}) : _prefix = prefix;

  /// Namespace used when none is given.
  static const String defaultPrefix = 'crossvault';

  final String? _prefix;

  /// The store namespace. Letters, digits, `.`, `_` and `-` only.
  String get prefix => _prefix ?? defaultPrefix;

  @override
  WebOptions merge(CrossvaultOptions? other) {
    if (other is! WebOptions) return this;
    return WebOptions(prefix: other._prefix ?? _prefix);
  }

  @override
  Map<String, Object?> toChannelArguments() => {
        CrossvaultChannel.argNamespace: prefix,
      };

  static final RegExp _validName = RegExp(r'^[A-Za-z0-9._-]+$');

  @override
  void validate() {
    if (!_validName.hasMatch(prefix)) {
      throw CrossvaultException(
        CrossvaultErrorCode.invalidArgument,
        message: 'WebOptions.prefix "$prefix" must be non-empty and use '
            'only letters, digits, ".", "_" and "-".',
      );
    }
  }

  @override
  bool operator ==(Object other) =>
      other is WebOptions && other.prefix == prefix;

  @override
  int get hashCode => prefix.hashCode;

  @override
  String toString() => 'WebOptions(prefix: $prefix)';
}
