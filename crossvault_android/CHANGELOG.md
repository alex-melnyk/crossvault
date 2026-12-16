## 2.2.0

* `requireAuthentication` (#20): protected values are encrypted with a data
  key per store and level, wrapped by an auth-bound Android Keystore key
  and unlocked through BiometricPrompt with a `CryptoObject`. One prompt per
  call and level; `existsKey`, `deleteValue` and `deleteAll` never prompt.
  New file `<sharedPreferencesName>_v2_auth`; see STORAGE_LAYOUT.md.
* The app's activity must be a `FragmentActivity`
  (`FlutterFragmentActivity`); otherwise protected calls throw
  `unsupported`.
* `resetOnError` deletes only the invalidated level's values.
* `authenticationAvailability` through `BiometricManager`.
* Depends on androidx.biometric 1.1.0.
* Reads and deletes flutter_secure_storage 9.x to 11.x data for
  `Crossvault.importFromFlutterSecureStorage` (#21): RSA (PKCS#1 or OAEP)
  wrapped AES-CBC and AES-GCM keys, the biometric cipher when it needs no
  prompt, EncryptedSharedPreferences (9.x), custom file names, prefixes
  and storage namespaces.
* Requires crossvault_platform_interface 2.2.0.

## 2.0.0

* **Breaking:** requires crossvault_platform_interface 2.0.0; the Dart class
  now extends `MethodChannelCrossvault`, sends every option with its
  default and reports errors as `CrossvaultException`.
* **Breaking:** new default backend `keystore`: one AES-256-GCM key per
  store in AndroidKeyStore (StrongBox when available), values in a plain
  `SharedPreferences` file `<sharedPreferencesName>_v2`. Layout in
  STORAGE_LAYOUT.md (#8).
* 1.x `EncryptedSharedPreferences` data is migrated on first use of each
  store, verified, and only then deleted
  (`migrateFromEncryptedSharedPreferences`, default `true`). The 1.x format
  stays available as the opt-in `encryptedSharedPreferences` backend (#8).
* **Breaking:** `resetOnError` defaults to `false`. Keystore and decryption
  failures throw `keyInvalidated`, `dataCorrupted` or `keystoreUnavailable`
  with the Java exception class in `nativeType`; nothing is wiped. With
  `resetOnError: true` the store is wiped and the call still throws with
  `storeReset: true` (#6, #14).
* Each `sharedPreferencesName` is its own store; the first name no longer
  wins for the whole process (#6).
* `setValue` fails instead of reporting success when the store cannot be
  opened, and returns only after `commit()` succeeded (#6).
* New `readAll(prefix)` and `deleteAll(prefix)`; `readAll` lists unreadable
  keys in `unreadableKeys` (#11).
* All storage work runs on one background thread per store, shared by every
  engine in the process; replies are sent on the main thread (#15).
* A file restored from backup (its Keystore key is gone) throws
  `keyInvalidated` instead of crashing or being wiped. Removed the shipped
  `backup_rules.xml` that included the store; the README now documents the
  `full-backup-content` and `data-extraction-rules` exclusions (#7).
* Full MIT license text (#13).

## 1.0.0

* 🎉 Initial stable release
* ✅ EncryptedSharedPreferences with AES-256-GCM encryption
* ✅ Android Keystore integration (hardware-backed when available)
* ✅ Auto Backup to Google Drive
* ✅ Automatic error recovery
* ✅ Custom SharedPreferences names
* ✅ Full UTF-8 support
