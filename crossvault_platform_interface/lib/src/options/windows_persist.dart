/// Windows Credential Manager persistence (`CRED_PERSIST_*`).
///
/// Only used by `WindowsStorageBackend.credentialManager`. The default
/// DPAPI file backend ignores it.
enum WindowsPersist {
  /// `CRED_PERSIST_SESSION`: deleted when the user logs off.
  session,

  /// `CRED_PERSIST_LOCAL_MACHINE`: kept across logon sessions for the
  /// current user on this computer. Does not roam. The default.
  localMachine,

  /// `CRED_PERSIST_ENTERPRISE`: roams with the user's domain profile, so
  /// the secret leaves the device.
  ///
  /// Rejected with `CrossvaultErrorCode.invalidArgument` since 2.0.0.
  @Deprecated(
    'Roams the secret off the device. Rejected since 2.0.0; '
    'use localMachine.',
  )
  enterprise,
}
