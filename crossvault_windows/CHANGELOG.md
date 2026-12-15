## 2.0.0

* **Breaking:** requires crossvault_platform_interface 2.0.0; the Dart class
  now extends `MethodChannelCrossvault`, sends every option with its
  default and reports errors as `CrossvaultException`.
* Full MIT license text (#13).

<!-- Native changes for #9, #10 are added with the native work. -->

## 1.0.0

* 🎉 Initial stable release
* ✅ Windows Credential Manager integration
* ✅ DPAPI (Data Protection API) encryption
* ✅ Optional TPM (Trusted Platform Module) support for hardware-backed security
* ✅ Multiple persist types (Session, LocalMachine, Enterprise)
* ✅ Automatic fallback from TPM to DPAPI
* ✅ UI integration with Windows Credential Manager
* ✅ Full UTF-8 support
