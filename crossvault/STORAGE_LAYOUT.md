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
  Windows). `readAll` and `deleteAll` never cross a store boundary.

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
| 5 | 1 | flags; bit 0 = value is TPM-wrapped (layout defined with the TPM work) |
| 6 | 4 | key length *n* in bytes |
| 10 | *n* | key, UTF-8 |
| 10 + *n* | rest | value, UTF-8 (when bit 0 is clear) |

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
`UserName` `crossvault_tpm` with an RSA PKCS#1 blob from the machine key
`CrossvaultTPMKey` in the Microsoft Platform Crypto Provider. With
`migrateFromCredentialManager` (default) such entries are copied into the
file store, read back, and then deleted.

## Concurrency

- Dart: calls from all `Crossvault` instances in one isolate run one at a
  time, in call order.
- Native: each implementation serializes operations per store for the whole
  process (all isolates and engines). Windows also locks across processes.
- Each single operation is atomic. There are no transactions across keys;
  `readAll` and `deleteAll` are atomic per store within a process.
