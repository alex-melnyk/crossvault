# crossvault_android

The Android implementation of [`crossvault`][1].

This package is [endorsed][2]: use `crossvault` normally and this package is
added to your app automatically. Add it to your `pubspec.yaml` only if you
import it directly.

## How values are stored

The default backend (`AndroidStorageBackend.keystore`) keeps, per store
(`sharedPreferencesName`, default `crossvault_secure_storage`):

- one AES-256-GCM key in `AndroidKeyStore`, alias
  `crossvault:<sharedPreferencesName>`. The key never leaves the Keystore.
  It is StrongBox-backed when the device has StrongBox, otherwise held by
  the TEE. No user authentication is required to use it.
- one private `SharedPreferences` file `<sharedPreferencesName>_v2` with
  one entry per item: the key in clear text, the value encrypted with a
  random IV (AAD = the key) and Base64-encoded.

Writes use `commit()`: `setValue` returns only after the value is on disk.
Every store has its own background thread, shared by all Flutter engines
in the process; no storage work runs on the main thread.

The exact layout is a stable contract, see
[STORAGE_LAYOUT.md](../crossvault/STORAGE_LAYOUT.md). Key names are not
encrypted, so do not put personal data in keys.

Requirements: `minSdk` 24 (Android 7.0).

## Options

```dart
await Crossvault.init(
  config: const CrossvaultConfig(
    android: AndroidOptions(
      sharedPreferencesName: 'my_store', // each name is its own store and key
      resetOnError: false,               // default: throw, never wipe
      migrateFromEncryptedSharedPreferences: true, // default
    ),
  ),
);
```

## Require authentication

`requireAuthentication` (2.2.0) encrypts the value with a data key per
store and level, wrapped by an Android Keystore key that needs user
authentication for every use. The prompt is `BiometricPrompt` with a
`CryptoObject`, so the key is unlocked by the authentication itself.
Layout: [STORAGE_LAYOUT.md](../crossvault/STORAGE_LAYOUT.md).

- **`MainActivity` must extend `FlutterFragmentActivity`.** BiometricPrompt
  needs a `FragmentActivity`; with a plain `FlutterActivity` protected
  calls throw `unsupported`. With no activity in the foreground they throw
  `authFailed`.
  ```kotlin
  import io.flutter.embedding.android.FlutterFragmentActivity

  class MainActivity : FlutterFragmentActivity()
  ```
  On Android 8.1 and lower, BiometricPrompt also needs an AppCompat theme
  (`Theme.AppCompat...` as the parent of `LaunchTheme` and `NormalTheme`).
- `biometricOrDeviceCredential`: strong biometrics or the screen lock on
  Android 11+; strong biometrics only on Android 7–10, which cannot unlock
  a Keystore key with the screen lock through BiometricPrompt.
- `biometricOnly`: strong biometrics; enrolling a new one invalidates the
  values (`keyInvalidated`).
- Both `getValue`/`readAll` and protected `setValue` prompt (the key
  encrypts too). `readAll` prompts at most once per level. `existsKey`,
  `deleteValue` and `deleteAll` never prompt.
- The prompt uses `AuthenticationPrompt.title`, `subtitle`, `reason`
  (description) and `cancelLabel` (the negative button, shown when the
  screen lock is not allowed).
- No screen lock or no enrolled biometrics: `setValue` throws
  `keystoreUnavailable` and stores nothing.
- Not with `AndroidStorageBackend.encryptedSharedPreferences`
  (`invalidArgument`).
- `resetOnError: true` deletes only the invalidated level's values.
- `authenticationAvailability()` uses `BiometricManager.canAuthenticate`
  and never prompts.

## Errors

Every failure is a `CrossvaultException`. `getValue` returns `null` and
`existsKey` returns `false` only when the key does not exist.

| Code | When | Data on disk |
|---|---|---|
| `keyInvalidated` | The store has data but its Keystore key is gone or permanently invalidated (restore from backup, key deleted, `KeyPermanentlyInvalidatedException`) | kept |
| `dataCorrupted` | A value cannot be decoded or authenticated (`AEADBadTagException`, bad Base64, bad UTF-8) | kept |
| `keystoreUnavailable` | The Keystore failed for another reason (`KeyStoreException`, `ProviderException`); usually transient | kept, never wiped |
| `storageFull` | `commit()` failed and the disk is (nearly) full | unchanged |
| `invalidArgument` | Bad key, store name or backend | unchanged |
| `unknown` | Anything else, for example `commit()` failed with free space left | unchanged |

`CrossvaultException.nativeType` carries the Java exception class.
`readAll` never drops values: if any value in range cannot be read it
throws `dataCorrupted` or `keyInvalidated` and lists them in
`CrossvaultException.unreadableKeys`.

`existsKey` returns `true` for an entry even when its value cannot be
decrypted.

### `resetOnError`

With `resetOnError: false` (the default) the store is never deleted. To
start over after `keyInvalidated`, call `deleteAll()`: it deletes the
store's file, its 1.x file and its Keystore key, and the next `setValue`
creates a new key.

With `resetOnError: true`, a `keyInvalidated` or `dataCorrupted` error
deletes the whole store (file, 1.x file and key) and the call **still
throws** the error with `CrossvaultException.storeReset == true`.
`keystoreUnavailable` never wipes anything.

## Migration from 1.x (EncryptedSharedPreferences)

crossvault 1.x stored values with `EncryptedSharedPreferences` in
`shared_prefs/<sharedPreferencesName>.xml`. With
`migrateFromEncryptedSharedPreferences: true` (the default), the first call
on a store that still has that file:

1. decrypts every 1.x entry;
2. writes each one into the Keystore store (an entry that already exists
   there wins), in one `commit()`;
3. reads every copied value back and compares it;
4. only then deletes the 1.x file.

If any step fails, the 1.x file is kept, nothing half-copied stays in the
new store, the call throws, and the next call tries again. A 1.x file that
cannot be decrypted (for example restored from a backup) throws
`keyInvalidated` until the app calls `deleteAll()` or uses
`resetOnError: true`. A 1.x file with no entries is deleted without being
opened. New installs never create a 1.x file.

The `_androidx_security_master_key_` Keystore key is shared with other
users of `EncryptedSharedPreferences` in the app, so crossvault leaves it in
place.

To keep the 1.x format for now, use
`AndroidOptions(backend: AndroidStorageBackend.encryptedSharedPreferences)`.
That backend uses the deprecated `androidx.security:security-crypto`
library and will be removed in a later major version.

## Backup: exclude the store

Keystore keys are never backed up or transferred to another device. A
crossvault file restored by Auto Backup or device-to-device transfer can
therefore never be decrypted: crossvault reports it as `keyInvalidated`
(it never crashes and never wipes silently). Secrets should not leave the
device anyway, so **exclude the crossvault files** from backup.

A library cannot add backup rules to an app (they are attributes of the
app's `<application>`), so add them to your app. Exclude, for every
`sharedPreferencesName` you use (default `crossvault_secure_storage`):

- `<name>_v2.xml`: the Keystore backend file;
- `<name>.xml`: the 1.x file (until it is migrated).

`android/app/src/main/AndroidManifest.xml`:

```xml
<application
    android:fullBackupContent="@xml/backup_rules"
    android:dataExtractionRules="@xml/data_extraction_rules"
    ...>
```

`android/app/src/main/res/xml/backup_rules.xml` (Android 11 and lower, and
apps that target API 30 or lower):

```xml
<?xml version="1.0" encoding="utf-8"?>
<full-backup-content>
    <exclude domain="sharedpref" path="crossvault_secure_storage_v2.xml"/>
    <exclude domain="sharedpref" path="crossvault_secure_storage.xml"/>
</full-backup-content>
```

`android/app/src/main/res/xml/data_extraction_rules.xml` (Android 12+):

```xml
<?xml version="1.0" encoding="utf-8"?>
<data-extraction-rules>
    <cloud-backup>
        <exclude domain="sharedpref" path="crossvault_secure_storage_v2.xml"/>
        <exclude domain="sharedpref" path="crossvault_secure_storage.xml"/>
    </cloud-backup>
    <device-transfer>
        <exclude domain="sharedpref" path="crossvault_secure_storage_v2.xml"/>
        <exclude domain="sharedpref" path="crossvault_secure_storage.xml"/>
    </device-transfer>
</data-extraction-rules>
```

Notes:

- Only `<exclude>` lines: once a section has an `<include>`, everything
  not included is excluded, so keep your own rules as they are and add
  these lines. If your app already has these files, add the lines to them.
- With a custom `sharedPreferencesName`, add both lines for each name.
- `android:allowBackup="false"` also works, but turns off backup for the
  whole app.
- Check it with `adb shell bmgr backupnow <package>`, then
  `adb shell pm clear <package>` and `adb shell bmgr restore <package>`:
  no `crossvault_*` file should come back in `shared_prefs/`.

## Reading a value from Kotlin

Native code in the app (a service, a broadcast receiver) can read the same
items, see [STORAGE_LAYOUT.md](../crossvault/STORAGE_LAYOUT.md). Run it off
the main thread; crossvault does not lock against such readers, so do not
write from native code while Flutter may write the same store.

```kotlin
fun readCrossvault(context: Context, key: String, store: String = "crossvault_secure_storage"): String? {
    val stored = context.getSharedPreferences("${store}_v2", Context.MODE_PRIVATE)
        .getString(key, null) ?: return null
    val bytes = Base64.decode(stored, Base64.NO_WRAP)
    require(bytes[0].toInt() == 1) { "unknown format" }
    val keyStore = KeyStore.getInstance("AndroidKeyStore").apply { load(null) }
    val secretKey = keyStore.getKey("crossvault:$store", null) as SecretKey
    val cipher = Cipher.getInstance("AES/GCM/NoPadding")
    cipher.init(Cipher.DECRYPT_MODE, secretKey, GCMParameterSpec(128, bytes, 1, 12))
    cipher.updateAAD(key.toByteArray(Charsets.UTF_8))
    return String(cipher.doFinal(bytes, 13, bytes.size - 13), Charsets.UTF_8)
}
```

## Learn more

- [Android Keystore system](https://developer.android.com/privacy-and-security/keystore)
- [Auto Backup](https://developer.android.com/identity/data/autobackup)
- [Backup and restore on Android 12](https://developer.android.com/about/versions/12/behavior-changes-12#backup-restore)

[1]: ../crossvault
[2]: https://flutter.dev/to/endorsed-federated-plugin
