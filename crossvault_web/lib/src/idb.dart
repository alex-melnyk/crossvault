import 'dart:async';
import 'dart:js_interop';

import 'package:web/web.dart' as web;

/// A failed IndexedDB or Web Crypto call, with the `DOMException` name
/// (for example `QuotaExceededError`).
class JsDomError implements Exception {
  /// Creates an error with the exception [name] and [message].
  const JsDomError(this.name, this.message);

  /// Converts a `DOMException` reported by a request or transaction.
  factory JsDomError.of(web.DOMException? error, String fallback) {
    if (error == null) return JsDomError('AbortError', fallback);
    return JsDomError(error.name, error.message);
  }

  /// Converts anything thrown by a JavaScript call.
  factory JsDomError.from(Object error) {
    if (error is JsDomError) return error;
    try {
      // A JavaScript exception: read its name. A Dart error fails the cast.
      // ignore: invalid_runtime_check_with_js_interop_types
      final js = error as _JsError;
      return JsDomError(js.name ?? 'Error', js.message ?? '$error');
    } catch (_) {
      return JsDomError('Error', '$error');
    }
  }

  /// The `DOMException` name.
  final String name;

  /// The browser's message. Not stable.
  final String message;

  @override
  String toString() => '$name: $message';
}

extension type _JsError._(JSObject _) implements JSObject {
  external String? get name;
  external String? get message;
}

/// Opens version 1 of the database [name], creating [stores] on first use.
Future<web.IDBDatabase> openDatabase(
  web.IDBFactory factory,
  String name,
  List<String> stores,
) {
  final completer = Completer<web.IDBDatabase>();
  final web.IDBOpenDBRequest request;
  try {
    request = factory.open(name, 1);
  } catch (e) {
    return Future.error(JsDomError.from(e));
  }
  request.onupgradeneeded = (web.Event _) {
    final db = request.result as web.IDBDatabase;
    for (final store in stores) {
      if (!db.objectStoreNames.contains(store)) db.createObjectStore(store);
    }
  }.toJS;
  request.onsuccess = (web.Event _) {
    completer.complete(request.result as web.IDBDatabase);
  }.toJS;
  request.onerror = (web.Event event) {
    event.preventDefault();
    if (!completer.isCompleted) {
      completer.completeError(
        JsDomError.of(request.error, 'Opening the database failed.'),
      );
    }
  }.toJS;
  return completer.future;
}

/// Runs one transaction on [stores] and completes when it commits.
///
/// [body] must issue every request synchronously; read the requests'
/// results after the returned future completes. Read-write transactions ask
/// for strict durability, so a commit means the data is on disk.
Future<void> runTransaction(
  web.IDBDatabase db,
  List<String> stores,
  String mode,
  void Function(web.IDBTransaction tx) body,
) {
  final completer = Completer<void>();
  final web.IDBTransaction tx;
  try {
    final names = [for (final s in stores) s.toJS].toJS;
    tx = mode == 'readwrite'
        ? db.transaction(
            names,
            mode,
            web.IDBTransactionOptions(durability: 'strict'),
          )
        : db.transaction(names, mode);
  } catch (e) {
    return Future.error(JsDomError.from(e));
  }
  tx.oncomplete = (web.Event _) {
    if (!completer.isCompleted) completer.complete();
  }.toJS;
  tx.onabort = (web.Event _) {
    if (!completer.isCompleted) {
      completer.completeError(
        JsDomError.of(tx.error, 'The transaction was aborted.'),
      );
    }
  }.toJS;
  try {
    body(tx);
  } catch (e) {
    if (!completer.isCompleted) completer.completeError(JsDomError.from(e));
    try {
      tx.abort();
    } catch (_) {
      // Already finished.
    }
  }
  return completer.future;
}

/// The key range of every string key that starts with [prefix], or `null`
/// (every key) when [prefix] is `null`.
///
/// IndexedDB compares strings by UTF-16 code unit, so the keys that start
/// with `prefix` are those `>= prefix` and `<` the prefix with its last
/// code unit below U+FFFF incremented.
web.IDBKeyRange? prefixRange(String? prefix) {
  if (prefix == null) return null;
  final units = prefix.codeUnits.toList();
  while (units.isNotEmpty && units.last == 0xFFFF) {
    units.removeLast();
  }
  if (units.isEmpty) return web.IDBKeyRange.lowerBound(prefix.toJS);
  units[units.length - 1]++;
  return web.IDBKeyRange.bound(
    prefix.toJS,
    String.fromCharCodes(units).toJS,
    false,
    true,
  );
}
