# Migrating from flutter_secure_storage

This guide moves an app from
[flutter_secure_storage](https://pub.dev/packages/flutter_secure_storage)
(9.x to 11.x) to crossvault 2.2 in one release. The users keep their
values: crossvault copies them on the first start of the new version.

For a side-by-side comparison, see
[crossvault vs flutter_secure_storage](README.md#crossvault-vs-flutter_secure_storage).

## 1. API mapping

```dart
// Before
const storage = FlutterSecureStorage();
// After
final vault = Crossvault();
```

| flutter_secure_storage | crossvault | Notes |
|---|---|---|
| `write(key: k, value: v)` | `setValue(k, v)` | |
| `write(key: k, value: null)` | `deleteValue(k)` | `setValue` takes a non-null `String` |
| `read(key: k)` | `getValue(k)` | `null` only when `k` does not exist; see [4](#4-error-handling) |
| `containsKey(key: k)` | `existsKey(k)` | Never prompts, even for a protected value |
| `delete(key: k)` | `deleteValue(k)` | |
| `readAll()` | `readAll()` | Optional `prefix:` |
| `deleteAll()` | `deleteAll()` | Optional `prefix:` |
| `registerListener` / `unregisterListener` | None | Notify your own listeners after `setValue` / `deleteValue` |
| `isCupertinoProtectedDataAvailable()` | None | A locked device makes reads throw `deviceLocked` |

Options are set once with `Crossvault.init(config: ...)`, or per call with
`config:`. A per-call config is merged field by field over the global one.

| flutter_secure_storage option | crossvault |
|---|---|
| `IOSOptions` / `MacOsOptions` `accountName` | `IOSOptions` / `MacOSOptions` `service` |
| `groupId` | `accessGroup` |
| `accessibility: KeychainAccessibility.first_unlock_this_device` (and the others) | `accessibility: IOSAccessibility.afterFirstUnlockThisDeviceOnly` (same names in camelCase) |
| `synchronizable: true` | `synchronizable: true` (needs an accessibility that is not `ThisDeviceOnly`) |
| `accessControlFlags: [userPresence]` | `requireAuthentication: CrossvaultAuthentication.biometricOrDeviceCredential` |
| `accessControlFlags: [biometryCurrentSet]` | `requireAuthentication: CrossvaultAuthentication.biometricOnly` |
| `useSecureEnclave: true` | None |
| `MacOsOptions(usesDataProtectionKeychain: false)` | `MacOSOptions(useDataProtectionKeychain: false)` (no `requireAuthentication` there) |
| `AndroidOptions(resetOnError: ...)` | `AndroidOptions(resetOnError: ...)`, default `false` |
| `AndroidOptions.biometric(enforceBiometrics: true)` | `requireAuthentication: CrossvaultAuthentication.biometricOrDeviceCredential` (or `biometricOnly`) |
| `biometricPromptTitle`, `biometricPromptSubtitle`, `biometricPromptNegativeButton` | `authenticationPrompt: AuthenticationPrompt(title:, subtitle:, cancelLabel:)`, plus `reason` (used on iOS and macOS too) |
| `storageNamespace`, `preferencesKeyPrefix` | `AndroidOptions(sharedPreferencesName: ...)` picks the store |
| `WindowsOptions` | `WindowsOptions(prefix: ...)` picks the store; Windows Hello through `requireAuthentication` |
| `LinuxOptions` | `LinuxOptions(collection:, prefix:)` |
| `WebOptions(dbName:, publicKey:, wrapKey:, useSessionStorage:)` | `WebOptions(prefix: ...)`; the key is a non-extractable Web Crypto key in IndexedDB, there is nothing to pass |

These options pick where crossvault keeps its own data. Where the old
flutter_secure_storage data is read from is set separately, with
`FlutterSecureStorageSource` (next section).

## 2. Import the old values

Call `importFromFlutterSecureStorage` once at start-up, before the first
read. It reads flutter_secure_storage's data natively on every platform,
so the app does not need that plugin any more.

```dart
Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  final vault = Crossvault();
  try {
    final report = await vault.importFromFlutterSecureStorage(
      deleteSource: true,
    );
    if (!report.isComplete) {
      // report.failed: key -> CrossvaultException. The source is kept, and
      // the next start tries again.
    }
  } on CrossvaultException catch (e) {
    // The source could not be read at all (for example a locked keyring).
    // Try again on the next start.
  }
  runApp(const MyApp());
}
```

* It is safe on every start: keys crossvault already has are skipped, so
  later starts do nothing (`report.isEmpty` once the source is deleted).
* `deleteSource: true` deletes the old values only when every key was
  imported or skipped. Leave it out for a release or two if you want a way
  back.
* If the app gave flutter_secure_storage non-default options, describe them:

  ```dart
  await vault.importFromFlutterSecureStorage(
    source: const FlutterSecureStorageSource(
      accountName: 'my_service',       // IOSOptions / MacOsOptions accountName
      groupId: 'ABCDE12345.com.example', // groupId
      storageNamespace: 'legacy',      // AndroidOptions storageNamespace
    ),
  );
  ```

* Imported values are plain, even when `Crossvault.init` sets
  `requireAuthentication`, so the import never prompts. To protect them,
  pass `requireAuthentication` in the import's own `config`; see the
  README, [Import from flutter_secure_storage](README.md#import-from-flutter_secure_storage).
* Not imported: Secure Enclave items, Android values behind a biometric
  prompt (`authFailed` in `report.failed`), and Linux values in a Flatpak
  or Snap file backend. The app has to ask the user for those again.

Every format read is in
[FLUTTER_SECURE_STORAGE_FORMATS.md](FLUTTER_SECURE_STORAGE_FORMATS.md).

## 3. Defaults that change behaviour

| | flutter_secure_storage 11.x | crossvault |
|---|---|---|
| iOS / macOS accessibility | `unlocked`: unreadable while the phone is locked, moves to a new phone through an encrypted backup | `afterFirstUnlockThisDeviceOnly`: readable in the background after the first unlock, never leaves the device. A user who restores a backup to a new phone signs in again |
| Android unreadable value | Deleted (`resetOnError: true`), read returns `null` | Kept, read throws (`resetOnError: false`) |
| Android backup | Backed up unless the app opts out; a restored copy cannot be decrypted | The same platform rule: exclude the crossvault files from backup (see the README, "Platform setup"). A restored copy throws `keyInvalidated` |
| Windows | One DPAPI file for all values in the app support folder | One DPAPI file per key under `%LOCALAPPDATA%`; nothing roams |
| Web | AES-GCM key stored next to the data in `localStorage` (unless wrapped) | Non-extractable key in IndexedDB; values in IndexedDB |

If the app needs the old iOS behaviour, set it explicitly:

```dart
await Crossvault.init(
  config: const CrossvaultConfig(
    ios: IOSOptions(accessibility: IOSAccessibility.whenUnlocked),
  ),
);
```

## 4. Error handling

flutter_secure_storage throws `PlatformException` with each platform's own
codes. crossvault throws only `CrossvaultException`, and `code` means the
same on every platform:

```dart
// Before
try {
  token = await storage.read(key: 'token');
} on PlatformException catch (e) {
  token = null; // often: delete everything and sign in again
}

// After
try {
  token = await vault.getValue('token');
} on CrossvaultException catch (e) {
  switch (e.code) {
    case CrossvaultErrorCode.deviceLocked:
      // The value is still there. Try again after the user unlocks.
      break;
    case CrossvaultErrorCode.keyInvalidated:
    case CrossvaultErrorCode.dataCorrupted:
      // The value is lost. Delete it and sign in again.
      await vault.deleteValue('token');
      break;
    case CrossvaultErrorCode.authFailed:
      // A protected value and the user cancelled the prompt.
      break;
    default:
      rethrow;
  }
}
```

* `getValue` returns `null` only when the key does not exist. Code that
  treated `null` as "missing or broken" must now also handle the exception.
* `readAll` throws when any matching value cannot be read and lists the
  keys in `e.unreadableKeys`; nothing is dropped silently.
* Keys must not be empty or contain control characters
  (`invalidArgument`). The import reports such keys in `report.failed`.

## 5. Checklist for a one-release switch

- [ ] Add `crossvault: ^2.2.0` and remove `flutter_secure_storage` from
      `pubspec.yaml`.
- [ ] Move the options to `Crossvault.init(config: ...)` (section 1).
- [ ] Replace every call (section 1) and every `on PlatformException`
      around them (section 4).
- [ ] Call `importFromFlutterSecureStorage()` at start-up, before the first
      read, with a `FlutterSecureStorageSource` if the old options were not
      the defaults.
- [ ] Decide on `deleteSource: true` now or in a later release.
- [ ] Check the changed defaults (section 3): iOS accessibility, Android
      `resetOnError`, Android backup rules.
- [ ] Protected values: `FlutterFragmentActivity` on Android,
      `NSFaceIDUsageDescription` on iOS (README, "Platform setup").
- [ ] Tests: use `FakeCrossvaultPlatform` from
      `package:crossvault_platform_interface/testing.dart`; its
      `flutterSecureStorage` map holds fake old data for the import.
- [ ] Test the upgrade on a real device of each platform you ship: install
      the old version, save values, install the new one, check
      `report.imported`.
