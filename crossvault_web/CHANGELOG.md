## 2.2.0

* `setValue` with `requireAuthentication` throws `unsupported` and stores
  nothing; `authenticationAvailability` returns `none` (#20).
* Reads and deletes flutter_secure_storage's `localStorage` or
  `sessionStorage` entries for `Crossvault.importFromFlutterSecureStorage`
  (#21), with a raw or wrapped (`wrapKey`, `wrapKeyIv`) key.
* Requires crossvault_platform_interface 2.2.0.

## 2.1.0

* Initial release: the web implementation of crossvault (#18).
* Each value is encrypted with AES-256-GCM through Web Crypto, with a fresh
  random IV per write and the item key as additional authenticated data.
* One non-extractable key per store, kept in IndexedDB with the values.
  Each store (`WebOptions.prefix`) is its own database,
  `crossvault:<prefix>`.
* Same contract as the other platforms: `readAll` / `deleteAll` by prefix,
  `null` only for a missing key, typed `CrossvaultException` codes
  (`keyInvalidated`, `dataCorrupted`, `storageFull`, `unsupported`,
  `keystoreUnavailable`).
* Calls run one at a time in the page, and across the origin's tabs through
  the Web Locks API.
* Built on `package:web` and `dart:js_interop`: works with dart2js and
  dart2wasm.
