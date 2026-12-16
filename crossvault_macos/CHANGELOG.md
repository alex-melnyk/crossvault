## 2.2.0

* `requireAuthentication` (#20): protected items get a `SecAccessControl`
  (`.userPresence` or `.biometryCurrentSet`) and the marker
  `kSecAttrDescription = crossvault:<level>`. Reads prompt with the
  `AuthenticationPrompt` reason and cancel label, once per `readAll`;
  `existsKey`, `deleteValue` and `deleteAll` never prompt.
* `authenticationAvailability` through `LAContext.canEvaluatePolicy`.
* Links LocalAuthentication. Needs the data-protection keychain.
* Reads and deletes flutter_secure_storage Keychain items for
  `Crossvault.importFromFlutterSecureStorage` (#21), in both the
  data-protection and the file-based keychain, without showing a prompt.
  Secure Enclave items (`useSecureEnclave`) are reported as unsupported.
* Requires crossvault_platform_interface 2.2.0.

## 2.0.1

* Fixes data loss when migrating 1.x items from the file keychain on macOS:
  the migrated copy could be deleted with the legacy one. Every
  file-keychain query now sets `kSecUseDataProtectionKeychain: false`;
  file-keychain items are deleted one by one by persistent reference, never
  one the data-protection keychain also returns; the migration deletes only
  the 1.x item it found before writing the copy, and checks the copy is
  still there afterwards.
* With `useDataProtectionKeychain: false`, deletes no longer reach
  data-protection items of the same service.

## 2.0.0

* **Breaking:** requires crossvault_platform_interface 2.0.0; the Dart class
  now extends `MethodChannelCrossvault`, sends every option with its
  default and reports errors as `CrossvaultException`.
* Full MIT license text (#13).
* **Breaking:** uses the data-protection keychain
  (`useDataProtectionKeychain: true`); the app must be signed with a team.
  Unsigned builds get `missingEntitlement` (#4, #5).
* Items written by 1.x are moved from the file keychain on first read
  (`migrateFromFileKeychain: true`): copied, read back, then deleted (#4).
* **Breaking:** items are written with the configured `accessibility`
  (default `afterFirstUnlockThisDeviceOnly`) and `synchronizable` (default
  `false`), on add and on update (#2).
* `service` option; read flutter_secure_storage items with
  `service: 'flutter_secure_storage_service'` (#3).
* `readAll` and `deleteAll` with a key prefix (#11).
* A write over a synchronizable item, or one hit by `errSecDuplicateItem`,
  replaces it instead of failing (#5).
* Keychain statuses map to `CrossvaultErrorCode` with `nativeStatus`;
  `existsKey` throws `deviceLocked` instead of returning `false` (#2, #14).
* Keychain calls run on one serial background queue, not the main thread
  (#15).
* Requires macOS 10.15.
* README: signing, entitlements and unsigned debug builds (#5).
* Removed the Secure Enclave and iCloud sync claims (#2).

## 1.0.0

* 🎉 Initial stable release
* ✅ macOS Keychain integration with Secure Enclave support
* ✅ iCloud Keychain synchronization
* ✅ Access groups for sharing between apps
* ✅ Multiple accessibility levels
* ✅ Automatic error handling
* ✅ Full UTF-8 support
