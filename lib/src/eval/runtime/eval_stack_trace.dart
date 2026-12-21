/// A frame of evaluated code in an [EvalStackTrace].
final class EvalStackFrame {
  const EvalStackFrame(
    this.function, {
    this.library,
    this.uri,
    this.line,
    this.column,
  });

  /// The function's name as the Dart VM prints it, e.g. `Foo.bar`,
  /// `new Foo` or `main.<anonymous closure>`.
  final String function;

  /// URI of the library declaring the function, if known.
  final String? library;

  /// URI of the source file executing in this frame, e.g.
  /// `package:example/main.dart`. Null if the program has no source map.
  final String? uri;

  /// 1-based line number, if [uri] is known.
  final int? line;

  /// 1-based column number, if [uri] is known.
  final int? column;

  /// Whether this frame resolved to a source location.
  bool get hasLocation => uri != null;

  @override
  String toString() => hasLocation
      ? '$function ($uri:$line:$column)'
      : library == null
      ? function
      : '$function ($library)';
}

/// The stack trace of an exception thrown in, or captured by, evaluated
/// code. Frames point at the evaluated program's source and are formatted
/// like a Dart VM stack trace, followed by the host stack trace.
///
/// Where evaluated code was entered from host code more than once, for
/// example a closure called back by a host `List.forEach`, a `<host code>`
/// line separates the frames of each entry.
class EvalStackTrace implements StackTrace {
  EvalStackTrace(List<List<EvalStackFrame>> segments, this.hostTrace)
    : segments = List.unmodifiable([
        for (final segment in segments)
          List<EvalStackFrame>.unmodifiable(segment),
      ]);

  static const hostBoundary = '<host code>';

  /// Frames of each entry into evaluated code, innermost entry first.
  final List<List<EvalStackFrame>> segments;

  /// The frames of evaluated code, innermost first.
  late final List<EvalStackFrame> frames = List.unmodifiable(
    segments.expand((segment) => segment),
  );

  /// The host stack trace where the exception left evaluated code, or where
  /// the trace was captured.
  final StackTrace hostTrace;

  late final String _text = () {
    final buffer = StringBuffer();
    var index = 0;
    for (var i = 0; i < segments.length; i++) {
      if (i > 0) buffer.writeln(hostBoundary);
      for (final frame in segments[i]) {
        buffer.writeln('#${'$index'.padRight(6)} $frame');
        index++;
      }
    }
    buffer.writeln(hostBoundary);
    buffer.write(hostTrace);
    return buffer.toString();
  }();

  @override
  String toString() => _text;
}
