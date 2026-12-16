# crossvault_linux

The Linux implementation of [`crossvault`][1].

This package is [endorsed][2]: depend on `crossvault` and it is included
automatically. Add it to your `pubspec.yaml` only if you import it directly.

## How values are stored

Every value is one item in the Secret Service (the freedesktop.org
`org.freedesktop.secrets` D-Bus API), reached through libsecret. On GNOME
that is GNOME Keyring; on KDE, KWallet with its Secret Service interface
turned on (KeePassXC can provide it too).

| Item | Value |
|---|---|
| Schema (`xdg:schema`) | `io.alexmelnyk.crossvault` |
| Attribute `store` | `LinuxOptions.prefix`, or the application ID when it is `null` |
| Attribute `key` | the key |
| Secret | the value as UTF-8, content type `text/plain` |
| Label | `<store>:<key>` (shown in Seahorse or KWallet Manager) |
| Collection | `LinuxOptions.collection`, default `default` (the login keyring) |

- The keyring is encrypted on disk with the user's password and unlocked at
  login, so values are as safe as the user's keyring. Any application of the
  same user that talks to the Secret Service can read them: Linux has no
  per-app keychain.
- The default `store` is the application ID (`APPLICATION_ID` in
  `linux/CMakeLists.txt`, for example `com.example.my_app`), so two apps never
  share or delete each other's values by accident. If you change the
  application ID, pass the old one as `prefix` to keep the values.
- `setValue` returns after the Secret Service has stored the item.
- There is no size limit beyond the service's own; 1 MB values are tested.

The exact layout is a stable contract, so other code can read the same
items (for example `secret-tool lookup xdg:schema io.alexmelnyk.crossvault
store <store> key <key>`): see [STORAGE_LAYOUT.md][3].

## Options

```dart
await Crossvault.init(
  config: const CrossvaultConfig(
    linux: LinuxOptions(
      prefix: 'myapp',       // store namespace; null = application ID
      collection: 'default', // or 'session', or a collection object path
    ),
  ),
);
```

| Option | Default | Notes |
|---|---|---|
| `prefix` | `null` | Store namespace, the `store` attribute. `null` uses the application ID, else the program name. Letters, digits, `.`, `_`, `-`. `readAll` and `deleteAll` never cross it. |
| `collection` | `default` | The collection that holds the items: the alias `default` (the user's default keyring), `session` (in memory, gone at logout), another alias, or a collection object path such as `/org/freedesktop/secrets/collection/login`. Reads and deletes only look in this collection. |

If the `default` collection does not exist yet, the first `setValue`
creates it; the Secret Service asks the user for a keyring password. Any
other missing collection makes `setValue` throw `invalidArgument` (reads
return nothing).

## Setup

Build machines need the libsecret headers; users need the library and a
running Secret Service:

```bash
sudo apt install libsecret-1-dev   # building (Debian, Ubuntu)
sudo dnf install libsecret-devel   # building (Fedora)
sudo apt install libsecret-1-0     # running; installed on GNOME and KDE desktops
```

List `libsecret-1-0` (or your distribution's name for it) as a dependency
of your `.deb` / `.rpm` package.

### Snap

Add the `password-manager-service` plug to the app and connect it (it is
not connected automatically):

```yaml
apps:
  my-app:
    plugs:
      - password-manager-service
```

```bash
sudo snap connect my-app:password-manager-service
```

### Flatpak

Allow the app to talk to the Secret Service:

```yaml
finish-args:
  - --talk-name=org.freedesktop.secrets
```

crossvault uses the Secret Service D-Bus API directly. It does not use
libsecret's local-file backend for sandboxed apps, so values never end up
in a file inside the sandbox.

## Limits

- A Secret Service must be running in the user's session. Minimal window
  managers, headless sessions, SSH logins and containers often have none:
  every call then throws `keystoreUnavailable`. There is no fallback to plain
  files.
- If the keyring is locked, reads and writes show the service's unlock
  prompt and wait for the user. Refusing it throws `authFailed`.
  `existsKey`, and `getValue` of a missing key, work without unlocking.
- Values are as safe as the user's keyring. A keyring with an empty
  password is stored unencrypted on disk.

## Require authentication

The Secret Service has no per-item authentication prompt.
`setValue` with `requireAuthentication` throws `unsupported` (nothing is
stored), and `authenticationAvailability()` returns `none`.

## Errors

Every failure is a `CrossvaultException`. `nativeType` is the GError domain
(for example `g-dbus-error-quark`) and `nativeStatus` its code.

| Code | When |
|---|---|
| `keystoreUnavailable` | No session bus, no Secret Service on it, or the sandbox does not allow it. Nothing was changed. |
| `authFailed` | The user refused or cancelled the unlock prompt (or the prompt to create the default keyring). |
| `deviceLocked` | The keyring is locked and could not be unlocked, or an item is locked. The value still exists. |
| `dataCorrupted` | A stored secret is not valid UTF-8 (written by another program). `readAll` lists the keys in `unreadableKeys`. |
| `invalidArgument` | Bad key, `prefix` or `collection`, or `setValue` to a collection that does not exist. |
| `unknown` | Any other Secret Service error; see `nativeType` and `nativeStatus`. |

`readAll` never drops a value it cannot read: it throws and lists the keys.

## Concurrency

- All calls of the process run one at a time, in call order, on one worker
  thread (all engines and isolates).
- libsecret's calls block on D-Bus and, for a locked keyring, on the user,
  so they never run on the platform thread; the UI keeps running while the
  unlock prompt is open. Responses are sent back on the platform thread.
- Each operation is atomic in the Secret Service. Other processes are not
  locked out; the Secret Service orders their changes.

## Native unit tests

The C++ tests (GoogleTest) build with the example app:

```bash
cd crossvault/example
flutter build linux --debug
build/linux/x64/debug/plugins/crossvault_linux/crossvault_linux_test
```

Tests against a real Secret Service run with
`CROSSVAULT_TEST_SECRET_SERVICE=1` (they use their own store and clean up).
CI runs them in a throwaway D-Bus session with an unlocked GNOME Keyring:

```bash
dbus-run-session -- bash -c '
  echo -n "test" | gnome-keyring-daemon --unlock --components=secrets
  gnome-keyring-daemon --start --components=secrets
  CROSSVAULT_TEST_SECRET_SERVICE=1 build/linux/x64/debug/plugins/crossvault_linux/crossvault_linux_test'
```

[1]: https://pub.dev/packages/crossvault
[2]: https://flutter.dev/to/endorsed-federated-plugin
[3]: https://github.com/alex-melnyk/crossvault/blob/main/crossvault/STORAGE_LAYOUT.md
