## 2.0.0

* **Breaking:** requires crossvault_platform_interface 2.0.0; the Dart class
  now extends `MethodChannelCrossvault`, sends every option with its
  default and reports errors as `CrossvaultException`.
* Full MIT license text (#13).

<!-- Native changes for #6, #7, #8 are added with the native work. -->

## 1.0.0

* 🎉 Initial stable release
* ✅ EncryptedSharedPreferences with AES-256-GCM encryption
* ✅ Android Keystore integration (hardware-backed when available)
* ✅ Auto Backup to Google Drive
* ✅ Automatic error recovery
* ✅ Custom SharedPreferences names
* ✅ Full UTF-8 support
