## 2.2.0

* Values that need the user to authenticate (#20).
  `CrossvaultConfig.requireAuthentication` (or the same field on any
  platform's options) takes `CrossvaultAuthentication.none` (default),
  `biometricOrDeviceCredential` or `biometricOnly`; `setValue` binds the
  value to it. `getValue` and `readAll` then show Face ID / Touch ID /
  passcode on iOS and macOS, BiometricPrompt on Android and Windows Hello on
  Windows. Linux and web throw `unsupported`.
* `AuthenticationPrompt` (title, subtitle, reason, cancel label) sets the
  prompt text, at start-up or per call.
* `Crossvault.authenticationAvailability()` returns
  `AuthenticationAvailability.none`, `deviceCredential` or `biometric`
  without prompting.
* Error codes: `authFailed` (cancelled or failed prompt),
  `keystoreUnavailable` (no screen lock, biometrics or Windows Hello set
  up), `keyInvalidated` (biometrics or Windows Hello changed).
* A store mixes protected and plain values; `existsKey`, `deleteValue`
  and `deleteAll` never prompt, and `readAll` prompts at most once per
  protection level. See the README, "Require authentication".
* Android apps that use it need `FlutterFragmentActivity`; iOS apps need
  `NSFaceIDUsageDescription`.
* `Crossvault.importFromFlutterSecureStorage()` copies the values of
  flutter_secure_storage 9.x to 11.x into crossvault in one call, on every
  platform, without depending on that plugin (#21). It returns a
  `CrossvaultImportReport` of the imported, skipped and failed keys; it is
  idempotent (existing keys are skipped unless `overwrite: true`), checks
  every write by reading it back, and with `deleteSource: true` deletes the
  source only after every key was imported or skipped.
* `FlutterSecureStorageSource` describes where the data is when the app
  used non-default flutter_secure_storage options.
* FLUTTER_SECURE_STORAGE_FORMATS.md documents every format read, with the
  flutter_secure_storage versions that wrote it.
* The import writes plain values, even when `Crossvault.init` sets
  `requireAuthentication`, so it never prompts on start-up; set
  `requireAuthentication` in its own `config` to protect them. Protected
  imports are checked with one `readAll` (one prompt per level) instead of
  one read per key.
* MIGRATING_FROM_FLUTTER_SECURE_STORAGE.md: API and option mapping, the
  import call, defaults that change behaviour, error handling and a
  checklist for a one-release switch. The README compares crossvault with
  flutter_secure_storage 11.2.0 (#22).
* Requires crossvault_platform_interface 2.2.0 and the 2.2.0 platform
  packages.

## 2.1.0

* Web support through the new endorsed package `crossvault_web`:
  AES-256-GCM with Web Crypto and a non-extractable key in IndexedDB
  (#18). Configure it with `CrossvaultConfig.web` / `WebOptions`. See the
  README for its limits.
* Linux support through the new endorsed package `crossvault_linux`: values
  are Secret Service items (GNOME Keyring, KWallet) stored with libsecret.
  Configure it with `CrossvaultConfig(linux: LinuxOptions(...))` (#19).
* `LinuxOptions` is exported.

## 2.0.0

Breaking release: defaults now keep secrets on the device and never lose
them silently. See [MIGRATION.md](MIGRATION.md).

* **Breaking:** every method throws only `CrossvaultException` with a
  `CrossvaultErrorCode` (#14).
* **Breaking:** `getValue` returns `null` and `existsKey` returns `false`
  only for a missing key; an unreadable value throws.
* **Breaking:** keys must be non-empty and free of control characters.
* **Breaking:** per-call options merge over the global ones field by field.
* **Breaking:** new defaults: iOS/macOS `afterFirstUnlockThisDeviceOnly`,
  no iCloud sync; Android `resetOnError: false`; Windows enterprise
  persistence rejected.
* New `readAll({prefix})` and `deleteAll({prefix})` (#11).
* All calls in an isolate run one at a time, in call order (#15).
* Storage layout documented as a stable contract:
  [STORAGE_LAYOUT.md](STORAGE_LAYOUT.md) (#11).
* Integration tests for the platform contract, run in CI on iOS, macOS,
  Android and Windows (#12).
* Full MIT license text (#13).
* Removed the Secure Enclave, iCloud sync and Auto Backup claims (#2, #7).

<!-- Native changes (#2-#10) are listed in the platform packages. -->

## 1.0.1

* 📝 Updated README.md

## 1.0.0

* 🎉 Initial stable release
* ✅ **iOS**: Keychain with Secure Enclave and iCloud sync
* ✅ **macOS**: Keychain with Secure Enclave and iCloud sync
* ✅ **Android**: EncryptedSharedPreferences with Keystore and Auto Backup
* ✅ **Windows**: Credential Manager with DPAPI and optional TPM
* ✅ Unified CrossvaultConfig for multi-platform configuration
* ✅ Platform-specific options for fine-grained control
* ✅ Comprehensive documentation and setup guides
* ✅ Example app with all platform features
