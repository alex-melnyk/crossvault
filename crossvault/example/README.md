# Crossvault Example

A comprehensive demo application showcasing all features of the Crossvault plugin.

## Features

- ✅ **Interactive UI** - Modern Material 3 design
- ✅ **Storage Mode Toggle** - Switch between Private and Shared modes
- ✅ **All Operations** - Set, Get, Exists, Delete, Delete All
- ✅ **Error Handling** - Visual feedback for all operations
- ✅ **Quick Examples** - Pre-filled examples for quick testing
- ✅ **Platform Detection** - Shows current platform and version
- ✅ **Modern macOS Window** - Frameless window with traffic light buttons

## Running the Example

### iOS
```bash
flutter run -d ios
```

**Note:** Items stay on the device by default. For access groups and opt-in iCloud Keychain sync, see the [iOS and macOS quick setup](../IOS_MACOS_SETUP_QUICK.md).

### macOS (Modern Frameless Window)
```bash
flutter run -d macos
```

The macOS app features:
- 🎨 Transparent title bar
- 🚦 Traffic light buttons (close, minimize, maximize)
- 📏 Minimum window size: 800x600
- 🎯 Centered on launch
- 🖱️ Draggable by background

**Note:** The data-protection keychain needs a signed build: pick a team in Xcode, or see the [macOS signing notes](../../crossvault_macos/README.md#signing-and-entitlements).

### Integration tests on a signed Mac

CI runs the macOS suite unsigned, against the file-based keychain
(`--dart-define=CROSSVAULT_IT_FILE_KEYCHAIN=true`). To test the default,
the data-protection keychain, sign the build:

1. Create `macos/Runner/Configs/Signing.xcconfig` (git-ignored):

   ```
   DEVELOPMENT_TEAM = ABCDE12345
   CODE_SIGN_IDENTITY = Apple Development
   CROSSVAULT_DEBUG_ENTITLEMENTS = Runner/Signed.entitlements
   ```

   `Runner/Signed.entitlements` is `DebugProfile.entitlements` plus the
   `keychain-access-groups` entitlement the data-protection keychain needs.
   Without this file, Debug and Profile builds keep `DebugProfile.entitlements`,
   because a restricted entitlement can stop an unsigned app from launching.
2. Run the suite without `CROSSVAULT_IT_FILE_KEYCHAIN`:

   ```bash
   flutter test integration_test/plugin_integration_test.dart -d macos
   ```

### Android
```bash
flutter run -d android
```

**Note:** This example excludes the crossvault files from Auto Backup and device transfer (`android/app/src/main/res/xml/`). Do the same in your app; see [ANDROID_SETUP_QUICK.md](../ANDROID_SETUP_QUICK.md).

### Windows
```bash
flutter run -d windows
```

## Testing Storage Modes

### Private Mode (Default)
1. Keep "Private" mode selected
2. Enter a key and value
3. Click "Set Value"
4. Data is stored privately for this app only

### Shared Mode (Platform-Specific)

#### iOS/macOS - Keychain Access Group
1. Configure Keychain Sharing first (see below)
2. Switch to "Shared" mode
3. Enter a key and value
4. Click "Set Value"
5. The item is stored in the shared access group and stays on the device (no iCloud sync unless `synchronizable: true`)

#### Android - Auto Backup
1. Switch to "Shared" mode
2. **Important**: Auto Backup is pre-configured in this example
3. Enter a key and value
4. Click "Set Value"
5. Data backs up automatically to Google Drive (~every 24 hours)
6. Restored automatically when app is reinstalled

#### Windows - Credential Manager
1. Switch to "Shared" mode
2. Enter a key and value
3. Click "Set Value"
4. Data stored in Windows Credential Manager (local machine)

## Configuring Entitlements (for Shared Mode)

### iOS
1. Open `ios/Runner.xcworkspace` in Xcode
2. Select Runner target
3. Go to **Signing & Capabilities**
4. Click **+ Capability** → **Keychain Sharing**
5. Add: `$(AppIdentifierPrefix)io.alexmelnyk.crossvault.shared`

### macOS
1. Open `macos/Runner.xcworkspace` in Xcode
2. Select Runner target
3. Go to **Signing & Capabilities**
4. Click **+ Capability** → **Keychain Sharing**
5. Add: `$(AppIdentifierPrefix)io.alexmelnyk.crossvault.shared`

## Quick Examples

The app includes pre-filled examples:
- **user_token** - JWT token example
- **api_key** - API key example
- **user_email** - Email example

Click the arrow button to auto-fill the fields.

## UI Features

### Platform Information Card
Shows the current platform and version.

### Storage Mode Selector
Toggle between Private and Shared modes with visual indicators.

### Key-Value Input
Enter custom keys and values for testing.

### Operations Buttons
- **Set Value** - Save data
- **Get Value** - Retrieve data
- **Check Exists** - Verify key existence
- **Delete Key** - Remove specific key (orange)
- **Delete All** - Clear all data (red, with confirmation)

### Result Display
Color-coded feedback:
- 🔴 Red - Errors
- 🟢 Green - Success
- 🔵 Blue - Information

## Code Structure

```dart
// Global configuration (optional)
void main() async {
  WidgetsFlutterBinding.ensureInitialized();
  
  await Crossvault.init(
    config: const CrossvaultConfig(
      ios: IOSOptions(accessGroup: 'ABCDE12345.io.alexmelnyk.crossvault.shared'),
    ),
  );
  
  runApp(MyApp());
}

// Per-method configuration
final crossvault = Crossvault();

// Private mode
await crossvault.setValue('key', 'value');

// Shared mode (override)
await crossvault.setValue(
  'key',
  'value',
  config: const CrossvaultConfig(
    ios: IOSOptions(accessGroup: 'ABCDE12345.io.alexmelnyk.crossvault.shared'),
  ),
);
```

## Troubleshooting

### "Keychain operation failed" on iOS/macOS
- Ensure entitlements are configured correctly
- Rebuild the app after changing entitlements
- Check that the access group matches in code and entitlements

### Shared mode not working
- Verify you're using the same Team ID
- Check that both apps have the same access group
- Make sure entitlements file is included in build

### macOS window not frameless
- Clean build: `flutter clean`
- Rebuild: `flutter run -d macos`

## Learn More

- [Crossvault Documentation](../README.md)
- [iOS Setup Guide](../../crossvault_ios/README.md)
- [macOS Setup Guide](../../crossvault_macos/README.md)
