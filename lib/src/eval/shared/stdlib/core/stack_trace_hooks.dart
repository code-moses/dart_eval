import 'package:dart_eval/dart_eval_bridge.dart';
import 'package:dart_eval/src/eval/runtime/typed/typed_exception_state.dart';

import 'stack_trace.dart';

/// `StackTrace.current` reports the evaluated code's frames, not the
/// interpreter's.
$Value? stackTraceCurrent(Runtime runtime, $Value? _, List<$Value?> args) =>
    $StackTrace.wrap(TypedExceptions.currentTrace());
