import 'dart:async';
import 'dart:isolate';

import 'package:flutter/foundation.dart';

/// How long a debug build waits for a background isolate to start before
/// doing the work itself. Isolates normally start in a few milliseconds.
const _startTimeout = Duration(seconds: 1);

/// Runs [work] in a background isolate, like [Isolate.run].
///
/// Debug builds guard against a debugger bug: VS Code's Dart debugger pauses
/// every new isolate at its start so it can set breakpoints, then resumes it,
/// but an isolate created while the debugger is still attaching (as the
/// library scan is, right at launch) is never resumed, and its result never
/// comes. So the isolate first reports that it started; if it doesn't within
/// [_startTimeout], the work runs here instead and the stuck isolate is left
/// alone. Release builds have no debugger and use [Isolate.run] as is.
///
/// [debugLabel] names the work in that message. [spawn] replaces
/// [Isolate.run] in tests.
Future<R> runInBackground<R>(
  FutureOr<R> Function() work, {
  @visibleForTesting Future<R> Function(FutureOr<R> Function() computation)? spawn,
  @visibleForTesting Duration startTimeout = _startTimeout,
  String? debugLabel,
}) async {
  final run = spawn ?? Isolate.run<R>;
  if (!kDebugMode) return run(work);

  final started = RawReceivePort();
  final startedSignal = Completer<void>();
  started.handler = (_) {
    started.close();
    if (!startedSignal.isCompleted) startedSignal.complete();
  };
  final result = run(_signalStart(started.sendPort, work));

  final didStart = await startedSignal.future.then((_) => true).timeout(startTimeout, onTimeout: () => false);
  if (didStart) return result;

  started.close();
  result.ignore(); // stays pending while the isolate is paused
  debugPrint('Background isolate${debugLabel == null ? '' : ' ($debugLabel)'} did not start within '
      '${startTimeout.inMilliseconds} ms (probably paused by the debugger); running the work on the main isolate.');
  return work();
}

/// Wraps [work] to report the isolate's start first. A separate function so
/// the closure sent to the isolate holds only these two values (a closure
/// made inside [runInBackground] would also carry its unsendable port).
FutureOr<R> Function() _signalStart<R>(SendPort started, FutureOr<R> Function() work) => () {
      started.send(null);
      return work();
    };
