## 2.2.0

* `requireAuthentication: biometricOrDeviceCredential` (#20): values are
  sealed with a key derived from the store's Windows Hello key
  (KeyCredentialManager); envelope flag bit 1, see STORAGE_LAYOUT.md.
  Fails closed: no Windows Hello means `keystoreUnavailable`.
  `biometricOnly` is `unsupported`.
* Calls that need the Windows Hello dialog run on a worker thread;
  everything else still runs on the platform thread.
* `authenticationAvailability` through `KeyCredentialManager.IsSupportedAsync`.
* Links windowsapp (C++/WinRT).
* Reads and deletes flutter_secure_storage data for
  `Crossvault.importFromFlutterSecureStorage` (#21): the DPAPI file
  `flutter_secure_storage.dat` of 9.x to 11.x, and the `.secure` files and
  Credential Manager entries of the older native plugin.
* Requires crossvault_platform_interface 2.2.0.

## 2.0.0

* **Breaking:** requires crossvault_platform_interface 2.0.0; the Dart class
  now extends `MethodChannelCrossvault`, sends every option with its
  default and reports errors as `CrossvaultException`.
* Full MIT license text (#13).

* **Breaking:** values are stored as DPAPI-encrypted files under
  `%LOCALAPPDATA%\<CompanyName>\<ProductName>\crossvault\<prefix>`
  (`WindowsStorageBackend.dpapiFile`), one file per key, written atomically.
  No more 2560-byte limit; nothing roams (#9).
* Values written by 1.x to Credential Manager, including TPM-protected
  ones and those under `io.alexmelnyk.crossvault:`, move to the file store
  on first read, after a verified copy (`migrateFromCredentialManager`,
  #9).
* `WindowsStorageBackend.credentialManager` keeps the 1.x format; a value
  over 2560 bytes throws `valueTooLarge` instead of a generic error (#9).
* **Breaking:** `WindowsPersist.enterprise` is rejected (#9).
* TPM rewritten: one key per app and store, a random AES-256-GCM key per
  value wrapped with RSA-OAEP, no size limit. A missing TPM, a lost key or a
  damaged value throws; no silent fallback to DPAPI and never `""` (#10).
* `readAll` and `deleteAll` with a key prefix (#11).
* Errors use the `CrossvaultErrorCode` names with `nativeStatus` and
  `nativeType` (#14).
* Operations are serialized per store across the process, and across
  processes with a lock file (#15).
* The native side reads the store namespace from the `namespace` argument.
* C++ unit tests (GoogleTest), including migration of items written by the
  1.x plugin.

## 1.0.0

* 🎉 Initial stable release
* ✅ Windows Credential Manager integration
* ✅ DPAPI (Data Protection API) encryption
* ✅ Optional TPM (Trusted Platform Module) support for hardware-backed security
* ✅ Multiple persist types (Session, LocalMachine, Enterprise)
* ✅ Automatic fallback from TPM to DPAPI
* ✅ UI integration with Windows Credential Manager
* ✅ Full UTF-8 support
