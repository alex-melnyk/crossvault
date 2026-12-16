import 'package:crossvault_platform_interface/crossvault_platform_interface.dart';
import 'package:flutter/foundation.dart';

/// The outcome of `Crossvault.importFromFlutterSecureStorage`.
@immutable
class CrossvaultImportReport {
  /// Creates a report.
  const CrossvaultImportReport({
    this.imported = const [],
    this.skipped = const [],
    this.failed = const {},
    this.sourceDeleted = false,
    this.deleteError,
  });

  /// Keys written to crossvault and read back with the same value.
  final List<String> imported;

  /// Keys left alone because crossvault already had them (only without
  /// `overwrite`).
  final List<String> skipped;

  /// Keys that were not imported, with the reason: the source value could
  /// not be read (for example `authFailed` for a biometric-protected value,
  /// `unsupported` for a Secure Enclave item), the key is not a valid
  /// crossvault key (`invalidArgument`), or writing it failed.
  final Map<String, CrossvaultException> failed;

  /// Whether the imported and skipped values were deleted from
  /// flutter_secure_storage.
  final bool sourceDeleted;

  /// Why deleting the source failed, when `deleteSource` was set, every key
  /// was imported or skipped, and the delete itself failed. The imported
  /// values are safe; the next import skips them and retries the delete.
  final CrossvaultException? deleteError;

  /// Whether every value found was imported or skipped.
  bool get isComplete => failed.isEmpty;

  /// Whether flutter_secure_storage held nothing.
  bool get isEmpty => imported.isEmpty && skipped.isEmpty && failed.isEmpty;

  @override
  String toString() => 'CrossvaultImportReport(imported: ${imported.length}, '
      'skipped: ${skipped.length}, failed: ${failed.keys.toList()}, '
      'sourceDeleted: $sourceDeleted)';
}

const _differs = CrossvaultException(
  CrossvaultErrorCode.dataCorrupted,
  message: 'The value read back from crossvault differs from the '
      'flutter_secure_storage value.',
);

/// The import itself, on [platform]. The caller runs it in the operation
/// queue and maps foreign exceptions.
Future<CrossvaultImportReport> importFlutterSecureStorage(
  CrossvaultPlatform platform, {
  required FlutterSecureStorageSource source,
  required CrossvaultOptions? options,
  required bool overwrite,
  required bool deleteSource,
}) async {
  final data = await platform.readFlutterSecureStorage(source);
  final imported = <String>[];
  final skipped = <String>[];
  final failed = <String, CrossvaultException>{...data.failures};

  // Protected values are checked with one readAll after every write, so
  // the user sees one prompt per protection level instead of one per key.
  final protect = options?.requireAuthentication.isRequired ?? false;
  final written = <String>[];

  final keys = data.values.keys.toList()..sort();
  for (final key in keys) {
    final value = data.values[key]!;
    try {
      CrossvaultPlatform.validateArguments(key: key);
      if (!overwrite && await platform.existsKey(key, options: options)) {
        skipped.add(key);
        continue;
      }
      await platform.setValue(key, value, options: options);
      if (protect) {
        written.add(key);
        continue;
      }
      final back = await platform.getValue(key, options: options);
      if (back != value) throw _differs;
      imported.add(key);
    } on CrossvaultException catch (e) {
      failed[key] = e;
    }
  }

  if (written.isNotEmpty) {
    try {
      final back = await platform.readAll(options: options);
      for (final key in written) {
        if (back[key] == data.values[key]) {
          imported.add(key);
        } else {
          failed[key] = _differs;
        }
      }
    } on CrossvaultException catch (e) {
      // Written but not checked (for example the prompt was cancelled):
      // reported as failed, so the source is not deleted.
      for (final key in written) {
        failed[key] = e;
      }
    }
  }

  var sourceDeleted = false;
  CrossvaultException? deleteError;
  final handled = [...imported, ...skipped];
  if (deleteSource && failed.isEmpty && handled.isNotEmpty) {
    try {
      await platform.deleteFlutterSecureStorage(source, handled);
      sourceDeleted = true;
    } on CrossvaultException catch (e) {
      deleteError = e;
    }
  }

  return CrossvaultImportReport(
    imported: List.unmodifiable(imported),
    skipped: List.unmodifiable(skipped),
    failed: Map.unmodifiable(failed),
    sourceDeleted: sourceDeleted,
    deleteError: deleteError,
  );
}
