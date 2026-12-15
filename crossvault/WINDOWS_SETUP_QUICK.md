# Windows - Quick Setup

Nothing to set up. Values are encrypted with DPAPI for the current Windows
user and stored as files under `%LOCALAPPDATA%`, which does not roam.

```dart
import 'package:crossvault/crossvault.dart';

final vault = Crossvault();

await vault.setValue('api_token', 'secret_value');
final token = await vault.getValue('api_token'); // null if missing
```

## Where the files are

```
%LOCALAPPDATA%\<CompanyName>\<ProductName>\crossvault\<prefix>\
```

`CompanyName` and `ProductName` come from `windows/runner/Runner.rc`. Set
them to your own values before the first release: changing them later moves
the store to another folder, and the app no longer finds the old values.

To choose the folder yourself:

```dart
await Crossvault.init(
  config: const CrossvaultConfig(
    windows: WindowsOptions(
      prefix: 'myapp',
      storageDirectory: r'D:\Users\me\MyApp\vault', // absolute, per user
    ),
  ),
);
```

Do not put the store in a roaming folder (`%APPDATA%`). The files can only
be decrypted by the same user on the same PC, so a roamed copy is useless.

## Coming from 1.x

1.x stored values in Windows Credential Manager. 2.0 moves each value into
the file store the first time it is read (`migrateFromCredentialManager`,
on by default) and then deletes the credential. No code change is needed.

To keep using Credential Manager:

```dart
const WindowsOptions(backend: WindowsStorageBackend.credentialManager)
```

It holds at most 1280 UTF-16 characters per value; a longer value throws
`CrossvaultErrorCode.valueTooLarge`. `WindowsPersist.enterprise` is rejected
because it roams the secret to other PCs.

## TPM

```dart
const WindowsOptions(useTPM: true)
```

Each value is also encrypted with a key that never leaves the TPM (one key
per app and prefix). Use it only for values you can recreate: if the TPM is
cleared or the PC is replaced, they are gone (`keyInvalidated`). Without a
usable TPM, `setValue` throws `keystoreUnavailable`; it never falls back to
DPAPI alone silently.

DPAPI already protects the values at rest for the user. The TPM adds
protection against someone who has a copy of the user's profile and
password.

Check the TPM in PowerShell:

```powershell
Get-Tpm   # TpmPresent and TpmReady must be True
```

## Errors

```dart
try {
  final token = await vault.getValue('api_token');
} on CrossvaultException catch (e) {
  switch (e.code) {
    case CrossvaultErrorCode.keyInvalidated:
    case CrossvaultErrorCode.dataCorrupted:
      // The value is gone for good; sign in again.
      break;
    case CrossvaultErrorCode.keystoreUnavailable:
      // DPAPI or the TPM failed, or another instance held the store. Retry.
      break;
    default:
      rethrow;
  }
}
```

`e.nativeStatus` has the Win32 error or HRESULT.

## More

- [crossvault_windows README](../crossvault_windows/README.md): options,
  migration details, concurrency.
- [STORAGE_LAYOUT.md](STORAGE_LAYOUT.md): the file format, for C++ code that
  reads the same values.
