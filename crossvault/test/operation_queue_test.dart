import 'dart:async';

import 'package:crossvault/src/operation_queue.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('runs operations in order, one at a time', () async {
    final queue = OperationQueue();
    final log = <String>[];
    var running = 0;
    var maxRunning = 0;

    Future<int> op(int i) async {
      running++;
      maxRunning = running > maxRunning ? running : maxRunning;
      log.add('start $i');
      await Future<void>.delayed(Duration(milliseconds: 5 - i % 5));
      log.add('end $i');
      running--;
      return i;
    }

    final results = await Future.wait([
      for (var i = 0; i < 10; i++) queue.run(() => op(i)),
    ]);
    expect(results, List.generate(10, (i) => i));
    expect(maxRunning, 1);
    expect(log, [
      for (var i = 0; i < 10; i++) ...['start $i', 'end $i'],
    ]);
    expect(queue.pending, 0);
  });

  test('errors go to their caller only', () async {
    final queue = OperationQueue();
    final first = queue.run<int>(() => throw StateError('boom'));
    final second = queue.run(() async => 2);
    await expectLater(first, throwsStateError);
    expect(await second, 2);
  });

  test('synchronous results and throws are supported', () async {
    final queue = OperationQueue();
    expect(await queue.run(() => 1), 1);
    await expectLater(
      queue.run<void>(() => throw ArgumentError()),
      throwsArgumentError,
    );
  });

  test('an operation does not start before the previous one ends', () async {
    final queue = OperationQueue();
    final gate = Completer<void>();
    var secondStarted = false;
    final first = queue.run(() => gate.future);
    final second = queue.run(() async => secondStarted = true);
    await Future<void>.delayed(Duration.zero);
    expect(secondStarted, isFalse);
    expect(queue.pending, 2);
    gate.complete();
    await first;
    await second;
    expect(secondStarted, isTrue);
  });
}
