# Android - Quick Setup

crossvault needs no setup on Android, except one thing: **exclude its files
from Auto Backup and device transfer.** Keystore keys never leave the
device, so a restored crossvault file can never be decrypted (crossvault
then throws `keyInvalidated`), and secrets should not leave the device
anyway.

Requires `minSdk` 24.

## 1. Point the manifest at your backup rules

`android/app/src/main/AndroidManifest.xml`:

```xml
<application
    android:fullBackupContent="@xml/backup_rules"
    android:dataExtractionRules="@xml/data_extraction_rules">
</application>
```

## 2. backup_rules.xml (Android 11 and lower)

`android/app/src/main/res/xml/backup_rules.xml`:

```xml
<?xml version="1.0" encoding="utf-8"?>
<full-backup-content>
    <exclude domain="sharedpref" path="crossvault_secure_storage_v2.xml"/>
    <exclude domain="sharedpref" path="crossvault_secure_storage.xml"/>
</full-backup-content>
```

## 3. data_extraction_rules.xml (Android 12+)

`android/app/src/main/res/xml/data_extraction_rules.xml`:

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

If your app already has these files, add the `<exclude>` lines to them.
Never `<include>` a crossvault file.

## Custom store names

Each `sharedPreferencesName` is a separate store with two files. For

```dart
AndroidOptions(sharedPreferencesName: 'my_store')
```

exclude both in every section above:

```xml
<exclude domain="sharedpref" path="my_store_v2.xml"/>
<exclude domain="sharedpref" path="my_store.xml"/>
```

(`<name>_v2.xml` is the current store; `<name>.xml` is the 1.x file, kept
until it is migrated.)

## Check it

```bash
adb shell bmgr backupnow <your.package.name>
adb shell pm clear <your.package.name>
adb shell bmgr restore <your.package.name>
adb shell run-as <your.package.name> ls shared_prefs   # no crossvault_* file
```

More: [crossvault_android README](../crossvault_android/README.md) and
[STORAGE_LAYOUT.md](STORAGE_LAYOUT.md).
