## 2.2.0

* `CrossvaultAuthentication`, `AuthenticationPrompt` and
  `AuthenticationAvailability` (#20).
* `CrossvaultOptions` (so every platform's options) and `CrossvaultConfig`
  have `requireAuthentication` and `authenticationPrompt`; the config's
  values apply to every platform, a platform's own values win. iOS, macOS,
  Android and Windows options send them as `requireAuthentication`,
  `promptTitle`, `promptSubtitle`, `promptReason` and `promptCancel`.
* Validation: `requireAuthentication` with `synchronizable`, the macOS file
  keychain, or the 1.x Android and Windows backends is `invalidArgument`.
* `CrossvaultPlatform.authenticationAvailability()` (method
  `authenticationAvailability`); the default implementation returns
  `none`, so existing implementations keep compiling.
* `FakeCrossvaultPlatform` simulates protected values: `availability`,
  `authenticate`, `prompts`.
* `FlutterSecureStorageSource`, `FlutterSecureStorageData` and
  `FlutterSecureStorageChannel` (`fssReadAll`, `fssDelete`) for the
  flutter_secure_storage import (#21).
* `CrossvaultPlatform.readFlutterSecureStorage` and
  `deleteFlutterSecureStorage`, implemented by `MethodChannelCrossvault`.
  The default implementation throws `UnimplementedError`.
* `FakeCrossvaultPlatform.flutterSecureStorage` and
  `flutterSecureStorageFailures` hold fake flutter_secure_storage data.

## 2.1.0

* `WebOptions` (`prefix`, the store namespace) and `CrossvaultConfig.web`
  for crossvault_web (#18).
* `CrossvaultConfig.optionsFor` takes `isWeb`: on the web it returns the
  web options whatever the browser's operating system.
* `FakeCrossvaultPlatform` keeps web stores apart by `WebOptions.prefix`.
* `LinuxOptions` (`prefix`, `collection`) for the new Linux implementation,
  `crossvault_linux` (#19). `CrossvaultConfig` gains `linux`, and
  `optionsFor(TargetPlatform.linux)` returns it. Sent on the channel as
  `namespace` (nullable) and the new `collection` key.
* `FakeCrossvaultPlatform` keeps a separate store per Linux prefix and
  collection.

## 2.0.0

* **Breaking:** `CrossvaultPlatform.deleteAll` takes `prefix`; new
  `readAll({prefix})` (#11).
* **Breaking:** `CrossvaultException` and `CrossvaultErrorCode`; the method
  channel implementation maps every `PlatformException` (including the 1.x
  codes) and `MissingPluginException` (#14).
* `CrossvaultChannel` documents the method-channel contract: channel name,
  methods, argument keys and error detail keys.
* `MethodChannelCrossvault` validates arguments, sends every option with
  its default, and has `resolveOptions` for platform packages.
* **Breaking:** option fields that are not set read as defaults and merge
  field by field; `CrossvaultOptions` gains `toChannelArguments` and
  `validate`.
* `IOSOptions` / `MacOSOptions`: `service` (#3); default accessibility
  `afterFirstUnlockThisDeviceOnly`, new `whenPasscodeSetThisDeviceOnly`,
  `always*` deprecated; `synchronizable` with a `ThisDeviceOnly` class is
  rejected (#2). macOS: `useDataProtectionKeychain` and
  `migrateFromFileKeychain` (#4).
* `AndroidOptions`: `resetOnError` defaults to `false` (#6); `backend`
  (`AndroidStorageBackend`) and `migrateFromEncryptedSharedPreferences` (#8).
* `WindowsOptions`: `backend` (`WindowsStorageBackend`),
  `migrateFromCredentialManager`, `storageDirectory` (#9);
  `WindowsPersist.enterprise` deprecated and rejected; the namespace is sent
  as `namespace` on the channel.
* `package:crossvault_platform_interface/testing.dart`:
  `FakeCrossvaultPlatform` for tests.
* Full MIT license text (#13).

## 1.0.0

* 🎉 Initial stable release
* ✅ Platform interface for iOS, macOS, Android, and Windows
* ✅ CrossvaultConfig for unified multi-platform configuration
* ✅ Platform-specific options (IOSOptions, MacOSOptions, AndroidOptions, WindowsOptions)
* ✅ Support for iCloud Keychain sync (iOS/macOS)
* ✅ Support for Android Auto Backup
* ✅ Support for Windows TPM (Trusted Platform Module)
* ✅ Comprehensive options for security and persistence
