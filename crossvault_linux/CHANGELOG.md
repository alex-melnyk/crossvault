## 2.2.0

* `setValue` with `requireAuthentication` throws `unsupported` and stores
  nothing; `authenticationAvailability` returns `none` (#20).
* Reads and deletes flutter_secure_storage's Secret Service items for
  `Crossvault.importFromFlutterSecureStorage` (#21), including items
  written with a wrong `xdg:schema` by flutter_secure_storage_linux before
  4.0.
* Requires crossvault_platform_interface 2.2.0.

## 2.1.0

* Initial release: Linux implementation of crossvault (#19).
* Values are Secret Service items (GNOME Keyring, KWallet) stored through
  libsecret, schema `io.alexmelnyk.crossvault` with the attributes `store`
  and `key`; see STORAGE_LAYOUT.md.
* `LinuxOptions.prefix` selects the store (default: the application ID) and
  `LinuxOptions.collection` the collection (default: `default`).
* No silent fallback to plain files: no Secret Service throws
  `keystoreUnavailable`, a refused unlock prompt `authFailed`, a locked
  keyring `deviceLocked`.
* Calls run one at a time on a worker thread, so an unlock prompt never
  blocks the platform thread.
* Values travel as UTF-8 bytes on the method channel, so values with U+0000
  round-trip.
* C++ unit tests (GoogleTest) and integration tests in CI against GNOME
  Keyring.
