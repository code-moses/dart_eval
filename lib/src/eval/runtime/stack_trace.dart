import 'source_map.dart';

/// A single frame of an [EvalStackTrace].
class EvalStackFrame {
  const EvalStackFrame({
    required this.opIndex,
    this.function,
    this.uri,
    this.line,
    this.column,
  });

  /// Index of the bytecode op that was executing in this frame.
  final int opIndex;

  /// Name of the function, e.g. `Foo.bar` or `main.<anonymous closure>`.
  /// Null if the program was compiled without a source map.
  final String? function;

  /// URI of the source file, e.g. `package:example/main.dart`.
  final String? uri;

  /// 1-based line number.
  final int? line;

  /// 1-based column number.
  final int? column;

  /// Whether this frame could be resolved to a source location.
  bool get hasLocation => uri != null;

  @override
  String toString() => hasLocation
      ? '${function ?? '<unknown>'} ($uri:$line:$column)'
      : '<unknown> (bytecode @$opIndex)';
}

/// A stack trace of code executing inside a dart_eval [Runtime], pointing at
/// source locations of the evaluated program.
///
/// Formatted like a Dart VM stack trace. Where evaluated code was called
/// from host (native Dart) code, e.g. a closure invoked by a bridged
/// `List.forEach`, a `<host code>` line separates the frames.
class EvalStackTrace implements StackTrace {
  /// Create a stack trace from raw op indices, where -1 marks a host code
  /// boundary.
  EvalStackTrace(this._ops, this._sourceMap, {this.hostTrace});

  final List<int> _ops;
  final SourceMap _sourceMap;

  /// The host (native Dart) stack trace at the point the exception left the
  /// evaluated code, if any.
  final StackTrace? hostTrace;

  static const hostBoundary = '<host code>';

  List<Object>? _resolved;

  /// The evaluated-code frames, innermost first. Host code boundaries are
  /// represented by [hostBoundary].
  List<Object> get _entries => _resolved ??= [
    for (final op in _ops)
      if (op == -1) hostBoundary else _resolve(op),
  ];

  /// The frames of this stack trace, innermost first.
  List<EvalStackFrame> get frames =>
      _entries.whereType<EvalStackFrame>().toList();

  EvalStackFrame _resolve(int op) {
    final location = _sourceMap.lookup(op);
    if (location == null) {
      return EvalStackFrame(opIndex: op);
    }
    return EvalStackFrame(
      opIndex: op,
      function: location.function,
      uri: location.uri,
      line: location.line,
      column: location.column,
    );
  }

  /// A copy of this stack trace with [hostTrace] appended.
  EvalStackTrace withHostTrace(StackTrace hostTrace) =>
      EvalStackTrace(_ops, _sourceMap, hostTrace: hostTrace);

  @override
  String toString() {
    final buf = StringBuffer();
    var i = 0;
    for (final entry in _entries) {
      if (entry is EvalStackFrame) {
        buf.writeln('#${'$i'.padRight(6)} $entry');
        i++;
      } else {
        buf.writeln(entry);
      }
    }
    final host = hostTrace;
    if (host != null) {
      buf.writeln(hostBoundary);
      buf.write(host);
    }
    return buf.toString();
  }
}
