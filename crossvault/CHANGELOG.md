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
