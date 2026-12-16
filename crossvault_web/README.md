# crossvault_web

The web implementation of [`crossvault`][1].

This package is [endorsed][2]: depend on `crossvault` and it is included
automatically. Add it to your `pubspec.yaml` only if you import it directly.

It is written with `package:web` and `dart:js_interop`, so it works with
both dart2js and dart2wasm (`flutter build web --wasm`).

## How values are stored

Each store is an IndexedDB database of the page's origin, named
`crossvault:<prefix>`, with two object stores:

| Object store | Content |
|---|---|
| `keys` | One AES-256-GCM `CryptoKey` under `aes-gcm`, created with `extractable: false` |
| `values` | One record per item, keyed by the item key |

- Each value is encrypted with AES-256-GCM through Web Crypto
  (`crypto.subtle`) with a fresh random 12-byte IV per write. The record is
  a `Uint8Array`: a format byte (`1`), the IV, then the ciphertext and the
  16-byte tag of the UTF-8 value.
- The item key is the additional authenticated data, so a record copied
  under another key does not decrypt.
- The key is non-extractable: script can use it to encrypt and decrypt, but
  can never read its bytes, so it cannot be copied off the device.
- Writes use IndexedDB transactions with strict durability. `setValue`
  returns after the transaction has committed.

## Options

```dart
await Crossvault.init(
  config: const CrossvaultConfig(
    web: WebOptions(prefix: 'myapp'), // store namespace
  ),
);
```

| Option | Default | Notes |
|---|---|---|
| `prefix` | `crossvault` | Store namespace: the database `crossvault:<prefix>`, with its own key. Letters, digits, `.`, `_`, `-`. `readAll` and `deleteAll` never cross it. |

On the web, `Crossvault` uses `CrossvaultConfig.web` whatever the browser's
operating system.

## Limits

Read these before you store secrets in a browser.

- **Protects values at rest and from other origins.** Another site cannot
  read the database, and a copy of the browser profile does not contain the
  key bytes in the clear.
- **No protection against script on the same origin.** Any script that runs
  on your origin (an XSS bug, a compromised dependency, a browser extension
  with access to the page) can call Web Crypto with the stored key and
  decrypt every value. Keep a strict Content Security Policy.
- **The user can delete everything.** Clearing site data, or the browser
  evicting the origin's storage, deletes the values and the key. Private
  or incognito windows lose them when the window closes.
- **Secure context only.** Web Crypto needs HTTPS or `localhost`. On plain
  HTTP every call throws `unsupported`.
- **One origin, one browser.** Values never leave the browser profile; they
  do not sync between browsers or devices.

## Require authentication

Browsers offer no prompt that can guard a stored key. `setValue` with
`requireAuthentication` throws `unsupported` (nothing is stored), and
`authenticationAvailability()` returns `none`.

## Errors

Every failure is a `CrossvaultException`. `getValue` returns `null` and
`existsKey` returns `false` only when the key does not exist.
`nativeType` carries the `DOMException` name when there is one.

| Code | When | Data |
|---|---|---|
| `keyInvalidated` | The store has values but its key is gone or is not a `CryptoKey`. | kept |
| `dataCorrupted` | A value cannot be decrypted or decoded (changed, copied under another key, bad format). | kept |
| `storageFull` | IndexedDB reported `QuotaExceededError`. | unchanged |
| `keystoreUnavailable` | IndexedDB could not be opened or failed (`UnknownError`, `InvalidStateError`, ...), or Web Crypto could not create a key. Usually transient. | unchanged |
| `unsupported` | No secure context, no Web Crypto or no IndexedDB. | unchanged |
| `invalidArgument` | Bad key or prefix. | unchanged |

`readAll` never drops values: if any value in range cannot be read it
throws `dataCorrupted` or `keyInvalidated` and lists the keys in
`CrossvaultException.unreadableKeys`.

To start over after `keyInvalidated`, call `deleteAll()` without a prefix:
it deletes every value of the store and its key, and the next `setValue`
creates a new key. While the store has values but no key, `setValue` throws
`keyInvalidated` too, so no value is written with a key the others do not
share.

## Concurrency

- All calls in the page run one at a time, in call order.
- Calls from other tabs and windows of the origin wait too: each call holds
  the Web Lock `crossvault:<prefix>` while it runs.
- Each operation is one IndexedDB transaction (plus key creation on the
  first write), so it is atomic.

## Tests

The unit tests run in a browser:

```bash
flutter test --platform chrome
```

[1]: https://pub.dev/packages/crossvault
[2]: https://flutter.dev/to/endorsed-federated-plugin
