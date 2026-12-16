import 'package:crossvault_platform_interface/src/channel_contract.dart';
import 'package:crossvault_platform_interface/src/options/authentication.dart';
import 'package:flutter/foundation.dart';

/// Base class for platform-specific options.
///
/// Each platform has its own subclass: `IOSOptions`, `MacOSOptions`,
/// `AndroidOptions`, `WindowsOptions`, `LinuxOptions` and `WebOptions`.
///
/// Fields that were not passed to the constructor are "unset": they read as
/// the documented default, and [merge] lets the other side's set fields win
/// while keeping this side's set fields.
///
/// Every subclass carries the authentication fields, [requireAuthentication]
/// and [authenticationPrompt]. `CrossvaultConfig` sets them for every
/// platform at once; a platform's own options override them.
abstract class CrossvaultOptions {
  /// Const constructor for subclasses.
  const CrossvaultOptions({
    CrossvaultAuthentication? requireAuthentication,
    this.authenticationPrompt,
  }) : _requireAuthentication = requireAuthentication;

  final CrossvaultAuthentication? _requireAuthentication;

  /// The authentication a value written with these options needs before it
  /// can be read. Defaults to [CrossvaultAuthentication.none].
  ///
  /// Used by `setValue` only; see [CrossvaultAuthentication].
  CrossvaultAuthentication get requireAuthentication =>
      _requireAuthentication ?? CrossvaultAuthentication.none;

  /// [requireAuthentication] as passed to the constructor, `null` when
  /// unset. For [merge] in subclasses.
  @protected
  CrossvaultAuthentication? get requireAuthenticationIfSet =>
      _requireAuthentication;

  /// The texts of the system prompt shown by calls that need
  /// authentication. `null` uses the [AuthenticationPrompt] defaults.
  final AuthenticationPrompt? authenticationPrompt;

  /// Merges this options with [other].
  ///
  /// Fields set in [other] override fields in this options. Returns this
  /// options unchanged when [other] is `null` or of another platform.
  CrossvaultOptions merge(CrossvaultOptions? other);

  /// The method-channel arguments for these options, with every default
  /// filled in.
  ///
  /// Keys are listed in `CrossvaultChannel`.
  Map<String, Object?> toChannelArguments() => const {};

  /// Throws `CrossvaultException` with `CrossvaultErrorCode.invalidArgument`
  /// when the combination of options is not allowed.
  void validate() {}

  /// The authentication prompt after merging [other]'s over this one's.
  /// For [merge] in subclasses.
  @protected
  AuthenticationPrompt? mergePrompt(CrossvaultOptions other) {
    final mine = authenticationPrompt;
    if (mine == null) return other.authenticationPrompt;
    return mine.merge(other.authenticationPrompt);
  }

  /// The channel arguments of the authentication fields, defaults filled
  /// in. For [toChannelArguments] in subclasses whose platform supports
  /// authentication.
  @protected
  Map<String, Object?> authenticationArguments() {
    final prompt = authenticationPrompt ?? const AuthenticationPrompt();
    return {
      CrossvaultChannel.argRequireAuthentication: requireAuthentication.name,
      CrossvaultChannel.argPromptTitle: prompt.title,
      CrossvaultChannel.argPromptSubtitle: prompt.subtitle,
      CrossvaultChannel.argPromptReason: prompt.reason,
      CrossvaultChannel.argPromptCancel: prompt.cancelLabel,
    };
  }

  /// Whether the authentication fields equal [other]'s. For `==` in
  /// subclasses.
  @protected
  bool authenticationEquals(CrossvaultOptions other) =>
      other.requireAuthentication == requireAuthentication &&
      (other.authenticationPrompt ?? const AuthenticationPrompt()) ==
          (authenticationPrompt ?? const AuthenticationPrompt());

  /// Hash of the authentication fields. For `hashCode` in subclasses.
  @protected
  int get authenticationHashCode => Object.hash(
        requireAuthentication,
        authenticationPrompt ?? const AuthenticationPrompt(),
      );

  /// The authentication fields for `toString` in subclasses, empty when
  /// they are unset.
  @protected
  String get authenticationToString {
    if (_requireAuthentication == null && authenticationPrompt == null) {
      return '';
    }
    return ', requireAuthentication: ${requireAuthentication.name}, '
        'authenticationPrompt: $authenticationPrompt';
  }
}
