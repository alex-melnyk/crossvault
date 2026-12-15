# crossvault_platform_interface

The common platform interface for the [`crossvault`][1] plugin: the API that
every platform implementation provides, the option classes, the typed
errors, and the method-channel contract.

App code should depend on `crossvault`, not on this package.

## Implementing a platform

Extend [`MethodChannelCrossvault`][3] and return your platform's options
type from `resolveOptions`:

```dart
class CrossvaultMyPlatform extends MethodChannelCrossvault {
  static void registerWith() {
    CrossvaultPlatform.instance = CrossvaultMyPlatform();
  }

  @override
  MyOptions resolveOptions(CrossvaultOptions? options) =>
      options is MyOptions ? options : const MyOptions();
}
```

`MethodChannelCrossvault` validates arguments, sends every option with its
default filled in, and turns every `PlatformException` into a
`CrossvaultException`. A non-method-channel implementation extends
[`CrossvaultPlatform`][2] directly and must follow the same contract.

## Contract

- Methods: `existsKey`, `getValue`, `setValue`, `deleteValue`,
  `readAll({prefix})`, `deleteAll({prefix})`.
- Channel name, method names, argument keys and error detail keys:
  [`CrossvaultChannel`][4].
- Error codes the native side must send: [`CrossvaultErrorCode`][5] (the
  wire string is the enum name, for example `deviceLocked`).
- Semantics (missing vs unreadable, durability, prefix matching, store
  isolation, concurrency): the class documentation of
  [`CrossvaultPlatform`][2].
- On-disk layout: [STORAGE_LAYOUT.md][6].

## Testing

`package:crossvault_platform_interface/testing.dart` provides
`FakeCrossvaultPlatform`, an in-memory implementation that follows the
contract, records calls, and can inject errors and delays.

## Breaking changes

Strongly prefer non-breaking changes (such as adding a method with a default
implementation) over breaking changes for this package. See
https://flutter.dev/go/platform-interface-breaking-changes.

[1]: ../crossvault
[2]: lib/src/crossvault_platform.dart
[3]: lib/src/method_channel_crossvault.dart
[4]: lib/src/channel_contract.dart
[5]: lib/src/crossvault_exception.dart
[6]: ../crossvault/STORAGE_LAYOUT.md
