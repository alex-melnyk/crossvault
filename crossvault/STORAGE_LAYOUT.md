# Storage layout

This is how crossvault 2.x stores values on each platform. It is a **stable
contract**: native code in the host app (a notification service extension,
a background service, an app extension, a C++ component) can read and
write the same items without going through Flutter. Any change to it is a
breaking change and needs a new major version.

Terms used below:

- **key**: the string passed to `setValue`. Keys are non-empty and contain
  no control characters (U+0000–U+001F, U+007F).
- **value**: the string passed to `setValue`, stored as UTF-8.
- **store**: the set of items selected by the options (service and access
  group on Apple platforms, `sharedPreferencesName` on Android, `prefix` on
  Windows, `prefix` and `collection` on Linux, `prefix` on the web).
  `readAll` and `deleteAll` never cross a store boundary.

## iOS and macOS: Keychain

Each item is one generic password:

| Attribute | Value |
|---|---|
| `kSecClass` | `kSecClassGenericPassword` |
| `kSecAttrService` | `IOSOptions.service` / `MacOSOptions.service`, default `io.alexmelnyk.crossvault` |
| `kSecAttrAccount` | the key |
| `kSecAttrAccessGroup` | `accessGroup` when set, otherwise not set (the app's default group) |
| `kSecValueData` | the value as UTF-8 bytes, nothing added |
| `kSecAttrAccessible` | from `accessibility`, default `kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly` |
| `kSecAttrSynchronizable` | from `synchronizable`, default `false` |
| `kSecUseDataProtectionKeychain` (macOS) | `true` unless `useDataProtectionKeychain: false` |

Rules:

- An item is identified by (service, account, access group). Reads, updates
  and deletes match with `kSecAttrSynchronizable = kSecAttrSynchronizableAny`,
  so there is one item per identity whatever its sync flag.
- A write sets `kSecAttrAccessible` and `kSecAttrSynchronizable` from the
  options, also when it replaces an item written by 1.x or by another
  library.
- macOS with `useDataProtectionKeychain: false` (file-based keychain):
  `kSecUseDataProtectionKeychain`, `kSecAttrAccessible` and
  `kSecAttrSynchronizable` are not set; the file keychain does not support
  them.
- macOS with `migrateFromFileKeychain` (default): an item that is missing in
  the data-protection keychain but exists in the file-based keychain with the
  same service and account is copied to the data-protection keychain, read
  back, then deleted from the file-based keychain.
  `readAll` includes (and moves) such items; `deleteValue` and `deleteAll`
  delete them from both keychains.

Reading from Swift:

```swift
let query: [String: Any] = [
  kSecClass as String: kSecClassGenericPassword,
  kSecAttrService as String: "io.alexmelnyk.crossvault",
  kSecAttrAccount as String: "db_passphrase",
  kSecAttrSynchronizable as String: kSecAttrSynchronizableAny,
  kSecUseDataProtectionKeychain as String: true, // macOS
  kSecReturnData as String: true,
  kSecMatchLimit as String: kSecMatchLimitOne,
]
var result: AnyObject?
let status = SecItemCopyMatching(query as CFDictionary, &result)
let value = (status == errSecSuccess)
  ? String(data: result as! Data, encoding: .utf8) : nil
```

Items written by `flutter_secure_storage` use the same shape with service
`flutter_secure_storage_service`; read them with
`IOSOptions(service: 'flutter_secure_storage_service')`. Its default
accessibility is `kSecAttrAccessibleWhenUnlocked`; the next crossvault write
rewrites it with the configured class.

## Android: Keystore backend (default)

Per store (`sharedPreferencesName`, default `crossvault_secure_storage`):

| Item | Value |
|---|---|
| Keystore key | alias `crossvault:<sharedPreferencesName>` in `AndroidKeyStore`; AES-256, `GCM`, `NoPadding`, purposes encrypt and decrypt, randomized encryption, no user authentication; StrongBox-backed when the device has it |
| Data file | private `SharedPreferences` named `<sharedPreferencesName>_v2` (`shared_prefs/<sharedPreferencesName>_v2.xml`) |
| Entry name | the key, unchanged |
| Entry value | Base64 (`NO_WRAP`) of `0x01 ‖ IV (12 bytes) ‖ ciphertext ‖ GCM tag (16 bytes)` |
| Cipher | `AES/GCM/NoPadding`, 128-bit tag, AAD = the key as UTF-8 |
| Plaintext | the value as UTF-8 |

The first byte is the format version (`0x01`). Writes use `commit()`.
The key is created on the first write to an empty store. `deleteAll()`
without a prefix also deletes the Keystore key (and the legacy file); a
store that has entries but no key is reported as `keyInvalidated` and never
gets a new key until it is emptied.

Key names are stored in clear text in the data file. Do not put personal
data in keys.

Legacy (1.x, `AndroidStorageBackend.encryptedSharedPreferences`):
`EncryptedSharedPreferences` file `shared_prefs/<sharedPreferencesName>.xml`
with master key alias `_androidx_security_master_key_`. With
`migrateFromEncryptedSharedPreferences` (default) every entry is copied into
the Keystore backend, read back, and only then the legacy file is deleted.

**Backup.** Keystore keys are never backed up, so a restored data file can
never be decrypted. Exclude both files from Auto Backup and device
transfer (`full-backup-content` and `data-extraction-rules`); see the
crossvault_android README.

## Windows: DPAPI file backend (default)

Per store (`WindowsOptions.prefix`, default `crossvault`):

| Item | Value |
|---|---|
| Base directory | `WindowsOptions.storageDirectory` when set, otherwise `%LOCALAPPDATA%\<CompanyName>\<ProductName>\crossvault`, with CompanyName and ProductName from the executable's version resource (if either is missing: `%LOCALAPPDATA%\<executable name without extension>\crossvault`) |
| Store directory | `<base directory>\<prefix>\` |
| File per item | `<lowercase hex SHA-256 of the key as UTF-8>.cvlt` |
| File content | `CryptProtectData` output: user scope (no `CRYPTPROTECT_LOCAL_MACHINE`), `CRYPTPROTECT_UI_FORBIDDEN`, no description, entropy = UTF-8 of `crossvault:<prefix>` |
| Protected plaintext | envelope below |

Envelope (all integers little-endian):

| Offset | Size | Field |
|---|---|---|
| 0 | 4 | magic `CVLT` (ASCII) |
| 4 | 1 | format version, `0x01` |
| 5 | 1 | flags; bit 0 = value is TPM-wrapped; other bits are 0 |
| 6 | 4 | key length *n* in bytes |
| 10 | *n* | key, UTF-8 |
| 10 + *n* | rest | value, UTF-8 (bit 0 clear), or the TPM payload (bit 0 set) |

TPM payload (`WindowsOptions.useTPM`):

| Offset | Size | Field |
|---|---|---|
| 0 | 4 | length *m* of the wrapped key |
| 4 | *m* | the 32-byte AES key, encrypted with RSA-OAEP (SHA-256, no label) by the TPM key |
| 4 + *m* | 12 | GCM nonce |
| 16 + *m* | 16 | GCM tag |
| 32 + *m* | rest | the value as UTF-8, encrypted with AES-256-GCM; AAD = the key as UTF-8 |

The TPM key is a persisted RSA-2048 decryption key in the Microsoft
Platform Crypto Provider, per user (no `NCRYPT_MACHINE_KEY_FLAG`), named
`crossvault:<app id>:<prefix>`, where `<app id>` is
`<CompanyName>\<ProductName>` from the version resource, or the executable
name without extension (the same names as the default base directory, also
when `storageDirectory` is set). It is created by the first TPM write. Reads
follow the flag, whatever `useTPM` is set to.

Rules:

- `%LOCALAPPDATA%` does not roam with the user profile. Never use
  `%APPDATA%`.
- A write goes to `<file>.tmp` in the same directory, then
  `MoveFileExW(MOVEFILE_REPLACE_EXISTING | MOVEFILE_WRITE_THROUGH)`.
- Other processes (a second instance of the app) are excluded with a
  `LockFileEx` lock on `<store directory>\.lock` for the duration of each
  operation.
- The key is stored inside the envelope, so `readAll` decrypts each file to
  learn its key.

Legacy (1.x, `WindowsStorageBackend.credentialManager`): one generic
credential per item, target name `<prefix>:<key>`; `UserName` `crossvault`
with the value as UTF-16LE in `CredentialBlob` (at most 2560 bytes), or
`UserName` `crossvault_tpm` with an RSA PKCS#1 v1.5 blob of the UTF-8 value
from the per-user key `CrossvaultTPMKey` in the Microsoft Platform Crypto
Provider. 1.x used the target name `io.alexmelnyk.crossvault:<key>` when the
app passed no `WindowsOptions`, so the default prefix `crossvault` also
looks there (after `crossvault:<key>`). Target names are case-insensitive.

- With `migrateFromCredentialManager` (default) the file store reads such an
  entry when it has no file for the key (`getValue`, `existsKey`, and
  `readAll` for every matching entry), writes it to the file store, reads it
  back, and then deletes the credential. `setValue`, `deleteValue` and
  `deleteAll` delete the credentials of the keys they touch.
- The `credentialManager` backend writes `<prefix>:<key>` with `UserName`
  `crossvault` and UTF-16LE only; a value over 2560 bytes is rejected
  (`valueTooLarge`), never truncated. It reads `crossvault_tpm` entries but
  does not write them.

## Linux: Secret Service

Each item is one Secret Service item (`org.freedesktop.secrets`, through
libsecret) in the collection `LinuxOptions.collection` (default: the alias
`default`, the user's default keyring):

| Property | Value |
|---|---|
| Attribute `xdg:schema` | `io.alexmelnyk.crossvault` |
| Attribute `store` | `LinuxOptions.prefix`; when it is `null`, the application ID of the default `GApplication` (`APPLICATION_ID` in the runner), else the program name (`g_get_prgname()`), else `crossvault` |
| Attribute `key` | the key |
| Secret | the value as UTF-8 bytes, nothing added; content type `text/plain` |
| Label | `<store>:<key>` |

Rules:

- An item is identified by (collection, `xdg:schema`, `store`, `key`).
  Writes use `CreateItem` with `replace = true`; reads and deletes search
  only the configured collection, with exact attribute matches.
- `readAll` and `deleteAll` search by `xdg:schema` and `store`, then filter
  the `key` attribute by prefix.
- A missing `default` collection is created on the first write (the service
  may prompt for a keyring password); a missing collection with another
  alias or path is never created.
- A locked collection is unlocked through the service's prompt before a
  value is read, written or deleted. Attributes are readable while it is
  locked, so `existsKey` never prompts.
- crossvault never stores values anywhere else (no file fallback, no
  libsecret file backend in sandboxes).

Reading from the command line or C:

```bash
secret-tool lookup xdg:schema io.alexmelnyk.crossvault \
  store com.example.my_app key db_passphrase
```

```c
static const SecretSchema schema = {
  "io.alexmelnyk.crossvault", SECRET_SCHEMA_NONE,
  { { "store", SECRET_SCHEMA_ATTRIBUTE_STRING },
    { "key", SECRET_SCHEMA_ATTRIBUTE_STRING },
    { NULL, 0 } }
};
gchar *value = secret_password_lookup_sync (&schema, NULL, &error,
    "store", "com.example.my_app", "key", "db_passphrase", NULL);
```

`secret_password_lookup_sync` searches every unlocked collection; values
containing U+0000 need `secret_password_lookup_binary_sync`.

## Concurrency

- Dart: calls from all `Crossvault` instances in one isolate run one at a
  time, in call order.
- Native: each implementation serializes operations per store for the whole
  process (all isolates and engines). Windows also locks across processes.
  Linux runs every call on one worker thread, in call order.
- Each single operation is atomic. There are no transactions across keys;
  `readAll` and `deleteAll` are atomic per store within a process.

## Web: IndexedDB

Each store is an IndexedDB database of the page's origin, named
`crossvault:<WebOptions.prefix>` (default prefix `crossvault`), with two
object stores:

| Object store | Content |
|---|---|
| `keys` | One AES-256-GCM `CryptoKey` under `aes-gcm`, created with `extractable: false` |
| `values` | One record per item, keyed by the item key |

A record is a `Uint8Array`: a format byte (`1`), a random 12-byte IV, then
the AES-256-GCM ciphertext and 16-byte tag of the UTF-8 value. The item key
is the additional authenticated data. Details are in
[crossvault_web](../crossvault_web/README.md).
