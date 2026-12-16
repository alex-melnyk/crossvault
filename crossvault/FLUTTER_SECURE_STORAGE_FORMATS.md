# flutter_secure_storage storage formats

`Crossvault.importFromFlutterSecureStorage()` reads what
[flutter_secure_storage](https://pub.dev/packages/flutter_secure_storage)
(FSS below) stored, natively, without depending on that plugin. This page
describes the formats it reads, per platform, and the FSS versions that
wrote them. It was written from the FSS sources (BSD-3-Clause), versions
9.0 to 11.2; it describes formats only and contains no FSS code.

"Option" below means the FSS option the app passed; the import takes the
same value in `FlutterSecureStorageSource`.

## iOS and macOS: Keychain

Unchanged from 5.x to 11.x (`flutter_secure_storage` iOS / macOS code up to
9.x, `flutter_secure_storage_darwin` from 10.0).

Each value is one generic password:

| Attribute | Value |
|---|---|
| `kSecClass` | `kSecClassGenericPassword` |
| `kSecAttrService` | option `accountName`, default `flutter_secure_storage_service` |
| `kSecAttrAccount` | the key, as written by the app (no prefix) |
| `kSecAttrAccessGroup` | option `groupId` when set. 10.x and 11.x apply it on iOS only; 9.x also on macOS |
| `kSecValueData` | the value as UTF-8 bytes |
| `kSecAttrAccessible` | option `accessibility`, default `kSecAttrAccessibleWhenUnlocked` |
| `kSecAttrSynchronizable` | option `synchronizable`, default not set (`false`) |
| `kSecUseDataProtectionKeychain` (macOS) | option `usesDataProtectionKeychain` (9.x: `useDataProtectionKeyChain`), default `true` |

Variants written by 10.x and 11.x, read the same way because the import
matches on service, account and access group only:

- Items with `kSecAttrAccessControl` (option `accessControlFlags`), and
  items written before `flutter_secure_storage_darwin` 0.3.0, which always
  carried an access-control object.
- Items under any `kSecAttrAccessible` class.

Not importable:

- **Secure Enclave items** (option `useSecureEnclave`, 10.x/11.x): the
  value is `nonce (12 bytes) ‖ AES-256-GCM ciphertext ‖ tag (16 bytes)`
  under a per-item key, and the key, wrapped by a Secure Enclave EC key
  tagged `fss.enclave.<service>`, sits in a companion item with account
  `fss.wrapped.<key>`. Unwrapping needs that private key and usually user
  presence. Such keys are reported as failed with `unsupported`; the
  companion items are never imported as values.
- Items protected by user presence or biometrics cannot be read without a
  prompt; the import never shows one, so they fail with `authFailed` or
  `deviceLocked`.

On macOS the import reads both the data-protection keychain and the
file-based login keychain, so it finds items written with either setting.

## Android: SharedPreferences

### Names

| What | Name |
|---|---|
| Data file | option `storageNamespace` when set (10.1+), otherwise option `sharedPreferencesName`, default `FlutterSecureStorage` |
| Entry name of a value | `<preferencesKeyPrefix>_<key>`; the default prefix is `VGhpcyBpcyB0aGUgcHJlZml4IGZvciBhIHNlY3VyZSBzdG9yYWdlCg` |
| Entry value | Base64 (Android `Base64.DEFAULT`, so it may contain line breaks) of `IV ‖ ciphertext` |
| Wrapped-key file | `FlutterSecureKeyStorage`, or `FlutterSecureKeyStorage:<storageNamespace>` (10.1+) |
| Algorithm markers | entries `FlutterSecureSAlgorithmKey` and `FlutterSecureSAlgorithmStorage` (enum names below) |
| Marker file | 9.x: the data file itself. 10.0: `FlutterSecureStorageConfiguration`. 10.1+: `FlutterSecureStorageConfiguration:<data file name>`, falling back to `FlutterSecureStorageConfiguration` |
| Keystore key aliases | `<applicationId>.FlutterSecureStoragePluginKeyOAEP<suffix>` (RSA, OAEP) and `<applicationId>.FlutterSecureStoragePluginKey<suffix>` (RSA, PKCS#1 v1.5; or, for the biometric cipher, an AES key). `<suffix>` is `.<storageNamespace>` when set (10.1+), otherwise empty |

Other entries in the data file (algorithm markers in 9.x, `*_BACKUP`
copies and `FlutterSecureStorageBackupStatus` written by `migrateWithBackup`
in 11.x, EncryptedSharedPreferences keysets) are not values and are never
imported.

### Value ciphers

A random AES key encrypts every value of a data file. It is stored
wrapped in the wrapped-key file, under an entry name that tells the
cipher:

| Storage cipher (marker) | Wrapped-key entry | Key | Value encryption | Written by |
|---|---|---|---|---|
| `AES_CBC_PKCS7Padding` | `VGhpcyBpcyB0aGUga2V5IGZvciBhIHNlY3VyZSBzdG9yYWdlIEFFUyBLZXkK` | AES-128 | AES-CBC, PKCS#7, IV 16 bytes | 9.x default; 10.x when chosen or not yet re-encrypted. 11.x cannot read it |
| `AES_GCM_NoPadding` (9.x) | `VGhpcyBpcyB0aGUga2V5IGZvcihBIHNlY3XyZZBzdG9yYWdlIEFFUyBLZXkK` | AES-128 | AES-GCM, IV 12 bytes, tag 128 bits | 9.x when chosen |
| `AES_GCM_NoPadding` (10.x, 11.x) | `AESVGhpcyBpcyB0aGUga2V5IGZvciBhIHNlY3VyZSBzdG9yYWdlIEFFUyBLZXkK` | AES-128 | AES-GCM, IV 12 bytes, tag 128 bits | 10.x and 11.x default |

The wrapped-key entry is `Base64.DEFAULT` of the AES key encrypted with
the RSA key pair in Android Keystore:

| Key cipher (marker) | Alias | RSA padding | Written by |
|---|---|---|---|
| `RSA_ECB_PKCS1Padding` | `...FlutterSecureStoragePluginKey<suffix>` | PKCS#1 v1.5 | 9.x default; 10.x until re-encrypted. Removed in 11.x |
| `RSA_ECB_OAEPwithSHA_256andMGF1Padding` | `...FlutterSecureStoragePluginKeyOAEP<suffix>` | OAEP, SHA-256 digest, MGF1 with SHA-1 | 9.x when chosen; 10.x and 11.x default |

Without markers, 9.x and 10.x assume PKCS#1 + CBC, and 11.x assumes OAEP +
GCM. 10.x re-encrypts a 9.x store to OAEP + GCM on first use (with
`migrateOnAlgorithmChange`, default `true`); 11.x declares PKCS#1 and CBC
data unreadable. The import does not rely on the markers: it unwraps every
wrapped key it finds with each alias and keeps, for each value, the key
and cipher that authenticate it (GCM) or decrypt it to valid UTF-8 (CBC),
trying the cipher named by the markers first. So it also reads a 9.x or
10.x store that 11.x refuses.

### Biometric cipher (10.x, 11.x)

With the key cipher `AES_GCM_NoPadding` (10.0: `AES_GCM_NoPadding_BIOMETRIC`;
options `enforceBiometrics` and the biometric prompt options):

- The Keystore holds an AES-256 key at
  `<applicationId>.FlutterSecureStoragePluginKey<suffix>`. When the device
  has a lock screen, it requires user authentication for every use.
- The wrapped-key file holds the app key (32 random bytes) encrypted with
  that Keystore key with AES-GCM, as Base64 under
  `BVGhpcyBpcyB0aGUga2V5IGZvciBhIHNlY3VyZSBzdG9yYWdlIEFFUyBLZXkK`, and
  the GCM IV under `KeyStoreIV1`.
- Values are AES-256-GCM under the app key, laid out as above.

The import tries the Keystore key without a prompt. On a device without
a lock screen this works and the values are imported; otherwise Android
refuses (`UserNotAuthenticatedException`) and every value fails with
`authFailed`.

### EncryptedSharedPreferences (9.x opt-in)

With the 9.x option `encryptedSharedPreferences: true`, values went
through Jetpack Security `EncryptedSharedPreferences`, in the same data
file name:

- Entry names are AES-256-SIV encrypted, entry values AES-256-GCM
  encrypted, with Tink keysets stored in the file under
  `__androidx_security_crypto_encrypted_prefs_key_keyset__` and
  `__androidx_security_crypto_encrypted_prefs_value_keyset__`.
- The keysets are encrypted with the master key `_androidx_security_master_key_`
  (AES-256-GCM in Android Keystore).
- The decrypted entry names carry the same `<preferencesKeyPrefix>_` prefix;
  the values are plain strings.

10.x reads this format and moves the values into the custom-cipher
format; 11.x dropped it. The import reads it with Jetpack Security, which
crossvault_android already depends on for its own 1.x migration. A file
that mixes both formats (a 10.x migration interrupted half way) cannot be
read by Jetpack Security; the import then fails with `dataCorrupted` and
leaves the file alone.

## Windows

### DPAPI file (flutter_secure_storage_windows 3.0+, FSS 9.0 to 11.x)

| What | Value |
|---|---|
| File | `flutter_secure_storage.dat` in `getApplicationSupportDirectory()` of path_provider: `%APPDATA%\<CompanyName>\<ProductName>` from the executable's version resource (language 0409, code page 04e4 then 04b0). Characters `<>:"/\|?*` become `_`, trailing spaces and dots are removed; without a company name the folder is only `<ProductName>`; without a product name, the executable name without extension |
| Content | `CryptProtectData` (current user, no entropy, no description, no flags) of the UTF-8 JSON object `{"key": "value", ...}` |

### Legacy native formats (flutter_secure_storage_windows 1.x and 2.x, FSS 8.x and older)

FSS 9.0 to 11.x still read these through their native fallback
(`useBackwardCompatibility`, default `true`) and move each value into the
DPAPI file when it is read, so they survive in apps that upgraded and never
read some keys.

`<prefix>` is `<BINARY_NAME>_VGhpcyBpcyB0aGUgcHJlZml4IGZv_`, where
`BINARY_NAME` is the CMake binary name of the app (normally the executable
name), or `<STORAGE_PREFIX>_VGhpcyBpcyB0aGUgcHJlZml4IGZv_` when the app's
CMake defined `STORAGE_PREFIX`.

- **2.x files:** one file `<prefix><key>.secure` per value, holding
  `nonce (12 bytes) ‖ tag (16 bytes) ‖ ciphertext`. The native code builds
  its own directory, `%APPDATA%\<CompanyName>\<ProductName>` from the
  version resource (language 0409, code page 04e4 then 04b0; characters
  `\/:?"<>|` become `_`, trailing whitespace is removed), with
  `placeholder_company` / `placeholder_product` for a missing value; the
  import looks there and in the path_provider directory above. The file
  name is the UTF-8 bytes of `<prefix><key>`, each widened to a UTF-16
  unit as a signed char. The cipher is AES-128-GCM over the value's bytes
  followed by one NUL byte. The 16-byte key is the blob of the generic
  credential `key_<prefix>` in Credential Manager.
- **1.x credentials:** one generic credential per value, target name
  `<prefix><key>`, blob = the value's bytes (sometimes followed by a NUL).

The import reads all three. When a key exists in several, the DPAPI file
wins, then the `.secure` file, then the credential, as in FSS. Deleting
the source removes the key from all three and leaves the `key_<prefix>`
credential in place.

## Linux: Secret Service

FSS 9.0 to 11.x (flutter_secure_storage_linux 1.x to 4.x) keep all values
in one Secret Service item in the default collection:

| What | Value |
|---|---|
| Schema name / label | `<APPLICATION_ID>/FlutterSecureStorage`, with `APPLICATION_ID` the app's CMake application ID |
| Attributes | `account` = `<APPLICATION_ID>.secureStorage`, plus libsecret's `xdg:schema` = the schema name |
| Secret | UTF-8 JSON object `{"key": "value", ...}` (text/plain) |

Before flutter_secure_storage_linux 4.0, the `xdg:schema` attribute could
hold garbage (a dangling pointer), so the import, like FSS 11.2, searches
by the `account` attribute only and merges every item it finds, preferring
the one with the correct schema. The application ID is taken from the
running `GApplication`, which the Flutter runner sets from the same CMake
value; pass `linuxApplicationId` when they differ.

Deleting the source rewrites each item without the deleted keys, and
deletes an item left empty.

Not importable: in a Flatpak or Snap sandbox without access to
`org.freedesktop.secrets`, libsecret's simple API, which FSS uses, keeps
the item in a portal-encrypted file instead of the Secret Service. The
import talks to the Secret Service only, like crossvault_linux itself, and
does not find such items.

## Web: localStorage

Unchanged in format from flutter_secure_storage_web 1.x (FSS 9.x) to 2.x
(FSS 10.x and 11.x), which added the wrap key and session storage:

| What | Value |
|---|---|
| Storage | `window.localStorage`, or `sessionStorage` with option `useSessionStorage` (2.x) |
| Key entry | name = option `publicKey`, default `FlutterSecureStorage`; value = Base64 of the raw AES-256 key, or of the key wrapped with AES-GCM by option `wrapKey` (Base64 raw key) and `wrapKeyIv` (Base64 IV) when they are set |
| Value entry | name = `<publicKey>.<key>`; value = `Base64(IV, 12 bytes) + "." + Base64(AES-256-GCM ciphertext ‖ tag)` of the UTF-8 value |

The key is readable by any script of the origin, so these values were
never better protected than plain localStorage. The import moves them into
crossvault's non-extractable IndexedDB key; delete the source to remove
the readable copy.
