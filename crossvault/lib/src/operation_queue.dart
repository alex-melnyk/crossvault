import 'dart:async';

/// Runs asynchronous operations one at a time, in the order they were
/// added.
///
/// A failed operation does not block the ones after it; its error goes only
/// to its own caller.
class OperationQueue {
  Future<void> _tail = Future<void>.value();
  int _pending = 0;

  /// Number of operations added and not yet finished.
  int get pending => _pending;

  /// Adds [operation] to the queue and returns its result.
  ///
  /// [operation] starts after every operation added before it has
  /// finished.
  Future<T> run<T>(FutureOr<T> Function() operation) {
    final completer = Completer<T>();
    final previous = _tail;
    _pending++;
    _tail = completer.future.then<void>((_) {}, onError: (_) {});
    previous.whenComplete(() async {
      try {
        completer.complete(await operation());
      } catch (error, stackTrace) {
        completer.completeError(error, stackTrace);
      } finally {
        _pending--;
      }
    });
    return completer.future;
  }
}
