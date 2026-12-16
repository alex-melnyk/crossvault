## 2.2.0

* `requireAuthentication` (#20): protected items get a `SecAccessControl`
  (`.userPresence` or `.biometryCurrentSet`) and the marker
  `kSecAttrDescription = crossvault:<level>`. Reads prompt with the
  `AuthenticationPrompt` reason and cancel label, once per `readAll`;
  `existsKey`, `deleteValue` and `deleteAll` never prompt.
* `authenticationAvailability` through `LAContext.canEvaluatePolicy`.
* Links LocalAuthentication. Apps need `NSFaceIDUsageDescription`.
* Reads and deletes flutter_secure_storage Keychain items for
  `Crossvault.importFromFlutterSecureStorage` (#21), by service
  (`accountName`) and access group (`groupId`), without showing a prompt.
  Secure Enclave items (`useSecureEnclave`) are reported as unsupported.
* Requires crossvault_platform_interface 2.2.0.

## 2.0.0

* **Breaking:** requires crossvault_platform_interface 2.0.0; the Dart class
  now extends `MethodChannelCrossvault`, sends every option with its
  default and reports errors as `CrossvaultException`.
* Full MIT license text (#13).
* **Breaking:** items are written with the configured `accessibility`
  (default `afterFirstUnlockThisDeviceOnly`) and `synchronizable` (default
  `false`), on add and on update. 1.x always wrote `afterFirstUnlock` (#2).
* `service` option; read flutter_secure_storage items with
  `service: 'flutter_secure_storage_service'` (#3).
* `readAll` and `deleteAll` with a key prefix (#11).
* Reads, updates and deletes match items whatever their sync flag; a write
  over a synchronizable item, or one hit by `errSecDuplicateItem`, replaces
  it instead of failing (#2, #5).
* Keychain statuses map to `CrossvaultErrorCode` with `nativeStatus`;
  `existsKey` throws `deviceLocked` on a locked device instead of returning
  `false` (#2, #14).
* Keychain calls run on one serial background queue, not the main thread
  (#15).
* Removed the Secure Enclave and iCloud sync claims (#2).

## 1.0.0

* 🎉 Initial stable release
* ✅ iOS Keychain integration with Secure Enclave support
* ✅ iCloud Keychain synchronization
* ✅ Access groups for sharing between apps
* ✅ Multiple accessibility levels
* ✅ Automatic error handling
* ✅ Full UTF-8 support
