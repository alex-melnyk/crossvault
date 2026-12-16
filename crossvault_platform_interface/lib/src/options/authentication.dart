/// What the user must do before a value written with it can be read.
///
/// Set it with `CrossvaultConfig.requireAuthentication` (every platform) or
/// the `requireAuthentication` field of one platform's options. It is read
/// by `setValue` only: the protection is bound to the item when it is
/// written, and later reads follow the item, whatever the read's config
/// says.
///
/// | Value | iOS / macOS | Android | Windows | Linux, web |
/// |---|---|---|---|---|
/// | [none] | plain item | store key | DPAPI only | plain item |
/// | [biometricOrDeviceCredential] | `.userPresence` | Class 3 biometric or screen lock (API 30+; biometric only on API 24-29) | Windows Hello (PIN, face or fingerprint) | `unsupported` |
/// | [biometricOnly] | `.biometryCurrentSet` | Class 3 biometric | `unsupported` | `unsupported` |
enum CrossvaultAuthentication {
  /// No user authentication. The default.
  none,

  /// Biometrics, or the device passcode / PIN / pattern / password.
  ///
  /// Survives biometric enrollment changes.
  biometricOrDeviceCredential,

  /// Biometrics only (Face ID, Touch ID, Class 3 biometrics).
  ///
  /// Adding or removing a fingerprint or face invalidates the value for good:
  /// reads then throw `CrossvaultErrorCode.keyInvalidated`.
  biometricOnly;

  /// Whether a value written with this setting needs authentication.
  bool get isRequired => this != none;
}

/// What user authentication the device offers right now.
///
/// Returned by `Crossvault.authenticationAvailability()`. The levels are
/// ordered: a device with [biometric] also has a device credential.
enum AuthenticationAvailability {
  /// No authentication can protect a value here: no passcode or screen lock
  /// is set, Windows Hello is not set up, or the platform does not support
  /// it (Linux, web). Writes with `requireAuthentication` fail.
  none,

  /// A device credential (passcode, PIN, pattern, password, Windows Hello)
  /// is set, but no biometric is enrolled or usable.
  /// [CrossvaultAuthentication.biometricOrDeviceCredential] works;
  /// [CrossvaultAuthentication.biometricOnly] does not.
  deviceCredential,

  /// A biometric is enrolled. Both [CrossvaultAuthentication] levels work.
  biometric;

  /// Whether a value can be written with [requirement] on this device.
  bool supports(CrossvaultAuthentication requirement) {
    switch (requirement) {
      case CrossvaultAuthentication.none:
        return true;
      case CrossvaultAuthentication.biometricOrDeviceCredential:
        return this != none;
      case CrossvaultAuthentication.biometricOnly:
        return this == biometric;
    }
  }

  /// Maps the method-channel value to an [AuthenticationAvailability].
  /// Unknown values map to [none].
  static AuthenticationAvailability fromWire(Object? value) {
    for (final level in values) {
      if (level.name == value) return level;
    }
    return none;
  }
}

/// Texts of the system authentication prompt, per call.
///
/// Fields that are not set read as the defaults below, and [merge] keeps
/// this prompt's set fields where [other] has none, so a call can change
/// only the reason.
///
/// | Field | Default | Shown on |
/// |---|---|---|
/// | [title] | `Authentication required` ([defaultTitle]) | Android (title) |
/// | [subtitle] | none | Android (subtitle) |
/// | [reason] | `Unlock your saved data.` ([defaultReason]) | iOS, macOS (`localizedReason`), Android (description), Windows (message) |
/// | [cancelLabel] | `Cancel` ([defaultCancelLabel]) | iOS, macOS (`localizedCancelTitle`), Android (negative button, biometric-only prompts) |
///
/// Face ID also shows `NSFaceIDUsageDescription` from the app's Info.plist.
class AuthenticationPrompt {
  /// Creates prompt texts. Omitted fields use the defaults above.
  const AuthenticationPrompt({
    String? title,
    this.subtitle,
    String? reason,
    String? cancelLabel,
  })  : _title = title,
        _reason = reason,
        _cancelLabel = cancelLabel;

  /// Title used when none is given.
  static const String defaultTitle = 'Authentication required';

  /// Reason used when none is given.
  static const String defaultReason = 'Unlock your saved data.';

  /// Cancel label used when none is given.
  static const String defaultCancelLabel = 'Cancel';

  final String? _title;
  final String? _reason;
  final String? _cancelLabel;

  /// The prompt title.
  String get title => _title ?? defaultTitle;

  /// An optional second line under the title (Android).
  final String? subtitle;

  /// Why the app asks: the main text of the prompt.
  String get reason => _reason ?? defaultReason;

  /// The label of the cancel button.
  String get cancelLabel => _cancelLabel ?? defaultCancelLabel;

  /// This prompt with the fields set in [other] replacing its own.
  AuthenticationPrompt merge(AuthenticationPrompt? other) {
    if (other == null) return this;
    return AuthenticationPrompt(
      title: other._title ?? _title,
      subtitle: other.subtitle ?? subtitle,
      reason: other._reason ?? _reason,
      cancelLabel: other._cancelLabel ?? _cancelLabel,
    );
  }

  @override
  bool operator ==(Object other) =>
      other is AuthenticationPrompt &&
      other.title == title &&
      other.subtitle == subtitle &&
      other.reason == reason &&
      other.cancelLabel == cancelLabel;

  @override
  int get hashCode => Object.hash(title, subtitle, reason, cancelLabel);

  @override
  String toString() => 'AuthenticationPrompt(title: $title, '
      'subtitle: $subtitle, reason: $reason, cancelLabel: $cancelLabel)';
}
