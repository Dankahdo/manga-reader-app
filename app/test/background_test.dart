import 'dart:async';
import 'dart:isolate';

import 'package:flutter_test/flutter_test.dart';
import 'package:manga_reader/util/background.dart';

void main() {
  test('runs the work in another isolate', () async {
    final mainIsolate = Isolate.current.hashCode;
    final (value, isolate) = await runInBackground(() => (21 * 2, Isolate.current.hashCode));
    expect(value, 42);
    expect(isolate, isNot(mainIsolate));
  });

  test('an isolate that never starts (paused by a debugger) falls back to running here', () async {
    var ranHere = 0;
    final result = await runInBackground(
      () {
        ranHere++;
        return 'done';
      },
      spawn: (_) => Completer<String>().future, // never runs the computation
      startTimeout: const Duration(milliseconds: 50),
    );
    expect(result, 'done');
    expect(ranHere, 1);
  });

  test('slow work that did start is waited for, not run twice', () async {
    var runs = 0;
    final result = await runInBackground(
      () async {
        runs++;
        await Future<void>.delayed(const Duration(milliseconds: 300)); // longer than the start timeout
        return runs;
      },
      // Starts after a short delay, in this isolate so the run count is visible.
      spawn: (computation) async {
        await Future<void>.delayed(const Duration(milliseconds: 10));
        return computation();
      },
      startTimeout: const Duration(milliseconds: 100),
    );
    expect(result, 1);
    expect(runs, 1);
  });

  test('errors from the work reach the caller', () async {
    await expectLater(runInBackground<int>(() => throw StateError('boom')), throwsA(isA<StateError>()));
  });
}
