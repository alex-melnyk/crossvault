# crossvault_windows

The Windows implementation of [`crossvault`][1].

This package is [endorsed][2]: depend on `crossvault` and it is included
automatically. Add it to your `pubspec.yaml` only if you import it directly.

## How values are stored

By default (`WindowsStorageBackend.dpapiFile`) every value is one file,
encrypted with DPAPI for the current Windows user:

```
%LOCALAPPDATA%\<CompanyName>\<ProductName>\crossvault\<prefix>\<sha256(key)>.cvlt
```

- `CompanyName` and `ProductName` come from your executable's version
  resource (`windows/runner/Runner.rc`). Without them the folder is
  `%LOCALAPPDATA%\<exe name>\crossvault`. Set
  `WindowsOptions.storageDirectory` to use another absolute folder.
- `%LOCALAPPDATA%` does not roam with the user profile, so values stay on
  this PC. The files inherit the profile's permissions: other users cannot
  open them, and even a copy cannot be decrypted by another user or on
  another PC.
- DPAPI (`CryptProtectData`, user scope) is bound to the user's logon
  secret. The entropy is `crossvault:<prefix>`, so a file copied into
  another store does not decrypt.
- Writes go to a temporary file that is flushed and then moved over the old
  one, so a crash never leaves half a value. `setValue` returns after the
  data is on disk.
- Values have no practical size limit (up to 128 MB per value).

The exact format is a stable contract, so C++ code in your app can read the
same files: see [STORAGE_LAYOUT.md][3].

## Options

```dart
await Crossvault.init(
  config: const CrossvaultConfig(
    windows: WindowsOptions(
      prefix: 'myapp',                    // store namespace
      backend: WindowsStorageBackend.dpapiFile,
      migrateFromCredentialManager: true, // move 1.x values
      storageDirectory: null,             // default under %LOCALAPPDATA%
      useTPM: false,
    ),
  ),
);
```

| Option | Default | Notes |
|---|---|---|
| `prefix` | `crossvault` | Store namespace: a sub-folder of the store. Letters, digits, `.`, `_`, `-`. `readAll` and `deleteAll` never cross it. |
| `backend` | `dpapiFile` | `credentialManager` keeps the 1.x format (see below). |
| `migrateFromCredentialManager` | `true` | Moves values written by 1.x into the file store. |
| `storageDirectory` | `null` | Absolute folder for the store. Do not use a roaming folder. |
| `useTPM` | `false` | Also protect values with a TPM key (see below). |
| `persist` | `localMachine` | Credential Manager backend only. `enterprise` is rejected. |

## Upgrading from 1.x

1.x stored each value as a Credential Manager generic credential
`<prefix>:<key>` (or `io.alexmelnyk.crossvault:<key>` when the app passed no
`WindowsOptions`). With `migrateFromCredentialManager: true` (the default):

- `getValue` and `existsKey` look there when the file store has no value.
  `getValue` copies the value into the file store, reads it back, and only
  then deletes the credential.
- `readAll` moves every 1.x value of the store that matches the prefix.
- `setValue`, `deleteValue` and `deleteAll` also remove the 1.x credentials
  of the keys they touch, so an old copy never comes back.
- Values that 1.x protected with the TPM (`crossvault_tpm` credentials) are
  decrypted with the old key and moved the same way. If that key is gone,
  the call throws `keyInvalidated` and the credential is kept.

Credential Manager is per user, not per app: two 1.x apps that used the
same prefix shared their credentials, and the first 2.x app that reads a
key moves it. Give each app its own `prefix` if this matters.

### Staying on Credential Manager

`WindowsOptions(backend: WindowsStorageBackend.credentialManager)` reads
and writes the 1.x format. A credential holds at most 2560 bytes, which is
1280 UTF-16 code units; a larger value throws `valueTooLarge` and nothing is
written. Credentials are visible (by name) in the Windows Credential Manager
UI. `useTPM` is not supported with this backend.

## TPM

`useTPM: true` adds a hardware-bound layer under DPAPI:

- Each store gets its own RSA-2048 key in the Microsoft Platform Crypto
  Provider, named `crossvault:<CompanyName>\<ProductName>:<prefix>`, per
  user. Two apps never share a key.
- Each value is encrypted with a fresh AES-256-GCM key; that key is wrapped
  with RSA-OAEP (SHA-256) by the TPM. The result is then protected with
  DPAPI like any other value, so the size is not limited.
- Reads follow what is stored: a TPM-protected value is read the same way
  even if `useTPM` is now `false`.
- No silent fallback. Without a usable TPM, `setValue` throws
  `keystoreUnavailable`. If the TPM key is gone (TPM cleared, profile moved
  to another PC), reads throw `keyInvalidated`. A damaged value throws
  `dataCorrupted`. A read never returns `""` for a value it could not
  decrypt.
- The first `setValue` of a store creates the key, which can take a second
  or more on some TPMs. Each TPM read takes a few milliseconds to tens of
  milliseconds.

DPAPI alone already protects the data at rest for the user. Use the TPM
when a copy of the user's profile and password must not be enough to
decrypt the values on another PC. Do not use it for values you cannot
recreate if the TPM is cleared or the PC is replaced.

## Require authentication

`requireAuthentication: biometricOrDeviceCredential` (2.2.0) seals the
value with a key derived from the store's Windows Hello key
(`KeyCredentialManager`): a fixed challenge signed by the Hello key, which
needs the user's PIN, face or fingerprint, and is never stored. Layout:
[STORAGE_LAYOUT.md](../crossvault/STORAGE_LAYOUT.md).

- The user must have set up Windows Hello (Settings > Accounts > Sign-in
  options). Without it, `setValue` throws `keystoreUnavailable` and stores
  nothing; there is no fallback.
- `biometricOnly` throws `unsupported`: Windows Hello always allows the PIN.
- Both `getValue`/`readAll` and protected `setValue` show the Windows Hello
  dialog; `readAll` shows it once. The first protected write of a store also
  creates its Hello key, which can show one more dialog. `existsKey`,
  `deleteValue` and `deleteAll` never prompt.
- Windows shows its own text; `AuthenticationPrompt` is not used.
- A Windows Hello reset deletes the key: the values read as
  `keyInvalidated`; write them again.
- Works with `useTPM` (the TPM payload is sealed inside). Not with the
  `credentialManager` backend (`invalidArgument`).
- The calls that prompt run on a worker thread, so the app's window stays
  responsive.
- `authenticationAvailability()` returns `deviceCredential` when Windows
  Hello is set up, otherwise `none`; it never prompts.

## Errors

Every failure is a `CrossvaultException`. `nativeStatus` carries the Win32
error, HRESULT or NTSTATUS and `nativeType` says which (`Win32`, `HRESULT`,
`NTSTATUS`).

| Code | When |
|---|---|
| `dataCorrupted` | A file or credential cannot be decrypted or decoded (for example it was changed, or copied from another store). |
| `keyInvalidated` | The DPAPI user key or the TPM key that protects the value is gone. |
| `keystoreUnavailable` | DPAPI or the TPM failed, or another process held the store for more than 10 seconds. Nothing was changed; retry. |
| `storageFull` | The disk is full. |
| `valueTooLarge` | Credential Manager backend: the value is over 2560 bytes as UTF-16. |
| `invalidArgument` | Bad key, prefix, `storageDirectory` or `persist: enterprise`. |
| `unsupported` | `useTPM` with the Credential Manager backend, or a value written by a newer crossvault. |

`readAll` never drops a value it cannot read: it throws `dataCorrupted` or
`keyInvalidated` and lists the keys in `unreadableKeys`. The key of a file
that DPAPI cannot decrypt is unknown (it is inside the encrypted data); such
files are counted in the message, and only `deleteAll()` without a prefix
removes them.

## Concurrency

- All calls of the process on one store run one at a time (all engines and
  isolates).
- A second process of the app is excluded with a lock on
  `<store>\.lock` held for each operation.
- Each operation is atomic. `readAll` and `deleteAll` are atomic per store.

Calls run on the platform thread. Each one is a few small file operations
(plus a TPM operation per value with `useTPM`).

## Native unit tests

The C++ tests (GoogleTest) build with the example app:

```powershell
cd crossvault\example
flutter build windows --debug
build\windows\x64\plugins\crossvault_windows\Debug\crossvault_windows_test.exe
```

They include the 1.x plugin source (`windows/test/legacy_v1`) to write real
1.x Credential Manager items and check that 2.x migrates them.

[1]: https://pub.dev/packages/crossvault
[2]: https://flutter.dev/to/endorsed-federated-plugin
[3]: https://github.com/alex-melnyk/crossvault/blob/main/crossvault/STORAGE_LAYOUT.md
