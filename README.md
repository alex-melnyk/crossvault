<div align="center">
  <img src="crossvault/logo.svg" alt="Crossvault Logo" width="160"/>

  # Crossvault

  **Secure storage for Flutter on iOS, macOS, Android, Windows, Linux and web**

  [![pub package](https://img.shields.io/pub/v/crossvault.svg)](https://pub.dev/packages/crossvault)
  [![CI](https://github.com/alex-melnyk/crossvault/actions/workflows/ci.yml/badge.svg)](https://github.com/alex-melnyk/crossvault/actions/workflows/ci.yml)
  [![License: MIT](https://img.shields.io/badge/License-MIT-blue.svg)](LICENSE)
</div>

---

Crossvault stores small secrets (tokens, keys, database passphrases) in each
platform's own key store. Values stay on the device by default, and a value
is never lost without the app being told.

| Platform | Where values live | What that means |
|---|---|---|
| iOS | Keychain | Readable after the first unlock since the phone last restarted, including in the background. Never leaves the phone: not synced, not restored to a new phone, so the app signs in again there. |
| macOS | Data-protection Keychain | Same as iOS. Needs a signed app. |
| Android | Encrypted with a key held in Android Keystore | The key can't leave the device's secure hardware. Excluded from backups, so a new phone starts empty. |
| Windows | Encrypted files under the user's profile | Only this Windows user on this PC can decrypt them. They don't roam to other PCs. |
| Linux | The desktop keyring (GNOME Keyring or KWallet) | Unlocked when the user logs in. Not available without a desktop keyring. |
| Web | Encrypted in the browser's IndexedDB storage | Safe from other sites and from copies of the disk, but not from scripts running on your own site. Clearing site data deletes everything. |

How a call flows:

```mermaid
flowchart LR
  App["Your app<br/>Crossvault().setValue('token', v)"] --> Q["crossvault<br/>one call at a time,<br/>CrossvaultException"]
  Q --> PI["platform interface<br/>options for this platform"]
  PI --> iOS["iOS / macOS<br/>Keychain"]
  PI --> And["Android<br/>AES-GCM, key in Keystore"]
  PI --> Win["Windows<br/>DPAPI files"]
  PI --> Lin["Linux<br/>Secret Service keyring"]
  PI --> Web["Web<br/>Web Crypto + IndexedDB"]
```

```yaml
dependencies:
  crossvault: ^2.1.0
```

```dart
final vault = Crossvault();
await vault.setValue('api_token', token);
final value = await vault.getValue('api_token'); // null if missing
```

What `getValue` returns:

```mermaid
flowchart TD
  G["getValue(key)"] --> K{"Key stored?"}
  K -- no --> N["returns null"]
  K -- yes --> L{"Device locked?<br/>iOS/macOS before first unlock,<br/>Linux keyring locked"}
  L -- yes --> DL["throws deviceLocked<br/>The value is still there. Retry later."]
  L -- no --> S{"Key store usable?"}
  S -- "not available" --> KU["throws keystoreUnavailable / unsupported"]
  S -- "key gone or invalidated" --> KI["throws keyInvalidated<br/>The value is gone. Sign in again."]
  S -- usable --> D{"Value can be decrypted<br/>and decoded?"}
  D -- no --> DC["throws dataCorrupted"]
  D -- yes --> V["returns the value"]
```

**Full documentation:** [crossvault/README.md](crossvault/README.md).
Coming from 1.x? Read [MIGRATION.md](crossvault/MIGRATION.md).

## Packages

This repository is a federated plugin. Apps depend only on `crossvault`; the
platform packages are pulled in automatically.

| Package | pub.dev | What it is |
|---|---|---|
| [crossvault](crossvault) | [![pub](https://img.shields.io/pub/v/crossvault.svg)](https://pub.dev/packages/crossvault) | App-facing API |
| [crossvault_platform_interface](crossvault_platform_interface) | [![pub](https://img.shields.io/pub/v/crossvault_platform_interface.svg)](https://pub.dev/packages/crossvault_platform_interface) | Shared interface, options, errors, in-memory fake for tests |
| [crossvault_android](crossvault_android) | [![pub](https://img.shields.io/pub/v/crossvault_android.svg)](https://pub.dev/packages/crossvault_android) | Android implementation |
| [crossvault_ios](crossvault_ios) | [![pub](https://img.shields.io/pub/v/crossvault_ios.svg)](https://pub.dev/packages/crossvault_ios) | iOS implementation |
| [crossvault_macos](crossvault_macos) | [![pub](https://img.shields.io/pub/v/crossvault_macos.svg)](https://pub.dev/packages/crossvault_macos) | macOS implementation |
| [crossvault_windows](crossvault_windows) | [![pub](https://img.shields.io/pub/v/crossvault_windows.svg)](https://pub.dev/packages/crossvault_windows) | Windows implementation |
| [crossvault_web](crossvault_web) | [![pub](https://img.shields.io/pub/v/crossvault_web.svg)](https://pub.dev/packages/crossvault_web) | Web implementation |
| [crossvault_linux](crossvault_linux) | [![pub](https://img.shields.io/pub/v/crossvault_linux.svg)](https://pub.dev/packages/crossvault_linux) | Linux implementation |

## Guides

- [Storage layout](crossvault/STORAGE_LAYOUT.md): where each platform keeps
  the values, so native code in the host app can read them.
- Platform setup: [iOS and macOS](crossvault/IOS_MACOS_SETUP_QUICK.md),
  [Android](crossvault/ANDROID_SETUP_QUICK.md),
  [Windows](crossvault/WINDOWS_SETUP_QUICK.md),
  [Linux](crossvault_linux/README.md#setup).
- [Changelog](crossvault/CHANGELOG.md).

## Development

```bash
bash tool/link_local_packages.sh   # use the packages from this checkout
cd crossvault && flutter test
cd example && flutter test integration_test -d <device>
```

CI ([ci.yml](.github/workflows/ci.yml)) runs analysis and unit tests for
every package, and integration tests on an Android emulator, an iOS
simulator, macOS, Windows, Linux (GNOME Keyring in a throwaway D-Bus
session) and Chrome.

On a pull request only the jobs for the packages you changed run. A change
in `crossvault_platform_interface`, `tool/` or `.github/workflows/` runs
everything. A change in `crossvault` (including `example/`) runs its package
job and every integration job. A change in `crossvault_<platform>` runs that
package job and that platform's integration job. Pushes to `main` and
`develop` and manual runs always run everything.

## License

MIT, see [LICENSE](LICENSE).
