import 'package:dart_eval/dart_eval.dart';
import 'package:dart_eval/stdlib/core.dart';
import 'package:test/test.dart';

/// Run [main] from `package:example/main.dart` and return the stack trace
/// the host receives for the exception it throws.
StackTrace _hostTrace(Runtime runtime) {
  try {
    runtime.executeLib('package:example/main.dart', 'main');
  } catch (e, s) {
    return s;
  }
  fail('expected main() to throw');
}

Matcher _frame(String function, int line, int column) => isA<EvalStackFrame>()
    .having((f) => f.function, 'function', function)
    .having((f) => f.uri, 'uri', 'package:example/main.dart')
    .having((f) => f.line, 'line', line)
    .having((f) => f.column, 'column', column);

void main() {
  group('Stack traces', () {
    late Compiler compiler;

    setUp(() {
      compiler = Compiler();
    });

    test('uncaught exception carries the evaluated code stack trace', () {
      final runtime = compiler.compileWriteAndLoad({
        'example': {
          'main.dart': '''
class Foo {
  Foo(this.x) {
    if (x > 2) {
      throw StateError('bad x');
    }
  }
  final int x;
  int bar(int y) {
    return Foo(y).x;
  }
}

int helper() => Foo(1).bar(5);

int main() {
  return helper();
}
''',
        },
      });
      final trace = _hostTrace(runtime);
      expect(trace, isA<EvalStackTrace>());
      trace as EvalStackTrace;
      expect(trace.frames, [
        _frame('Foo', 4, 7),
        _frame('Foo.bar', 9, 12),
        _frame('helper', 13, 24),
        _frame('main', 16, 10),
      ]);
      final text = trace.toString();
      expect(
        text,
        startsWith(
          '#0      Foo (package:example/main.dart:4:7)\n'
          '#1      Foo.bar (package:example/main.dart:9:12)\n'
          '#2      helper (package:example/main.dart:13:24)\n'
          '#3      main (package:example/main.dart:16:10)\n'
          '<host code>\n',
        ),
      );
      // The host stack trace follows the evaluated code's frames
      expect(trace.hostTrace, isNotNull);
      expect(text, contains('Runtime.executeLib'));
    });

    test('uncaught exception keeps its identity and type', () {
      final runtime = compiler.compileWriteAndLoad({
        'example': {
          'main.dart': '''
void main() {
  throw StateError('bad');
}
''',
        },
      });
      expect(
        () => runtime.executeLib('package:example/main.dart', 'main'),
        throwsA(isA<$StateError>()),
      );
    });

    test('native error points at the failing expression', () {
      final runtime = compiler.compileWriteAndLoad({
        'example': {
          'main.dart': '''
int main() {
  final list = [1, 2, 3];
  return list[10];
}
''',
        },
      });
      try {
        runtime.executeLib('package:example/main.dart', 'main');
        fail('expected main() to throw');
      } on RuntimeException catch (e) {
        expect(e.caughtException, isA<RangeError>());
        expect(e.evalStackTrace!.frames, [_frame('main', 3, 14)]);
        // The previous diagnostic sections are still included
        final text = e.toString();
        expect(text, contains('EVAL STACK TRACE\n#0      main ('));
        expect(text, contains('RUNTIME STATE'));
        expect(text, contains('<<< EXCEPTION'));
      }
    });

    test('getters and operators are named frames', () {
      final runtime = compiler.compileWriteAndLoad({
        'example': {
          'main.dart': '''
class A {
  int get boom {
    throw UnsupportedError('nope');
  }
  int operator +(int o) => boom + o;
}
int main() {
  final a = A();
  return a + 1;
}
''',
        },
      });
      final trace = _hostTrace(runtime) as EvalStackTrace;
      expect(trace.frames, [
        _frame('A.boom', 3, 5),
        _frame('A.+', 5, 28),
        _frame('main', 9, 12),
      ]);
    });

    test('catch (e, s) in evaluated code', () {
      final runtime = compiler.compileWriteAndLoad({
        'example': {
          'main.dart': '''
void fail() {
  throw Exception('x');
}
String main() {
  try {
    fail();
  } catch (e, s) {
    return s.toString();
  }
  return '';
}
''',
        },
      });
      expect(
        runtime.executeLib('package:example/main.dart', 'main'),
        $String(
          '#0      fail (package:example/main.dart:2:3)\n'
          '#1      main (package:example/main.dart:6:5)\n',
        ),
      );
    });

    test('typed catch clauses bind the stack trace', () {
      final runtime = compiler.compileWriteAndLoad({
        'example': {
          'main.dart': '''
String main() {
  try {
    throw FormatException('x');
  } on StateError catch (e, s) {
    return 'state';
  } on FormatException catch (e, s) {
    return 'format ' + s.toString();
  }
}
''',
        },
      });
      expect(
        runtime.executeLib('package:example/main.dart', 'main'),
        $String('format #0      main (package:example/main.dart:3:5)\n'),
      );
    });

    test('rethrow keeps the original stack trace', () {
      final runtime = compiler.compileWriteAndLoad({
        'example': {
          'main.dart': '''
void fail() {
  throw Exception('x');
}
void main() {
  try {
    fail();
  } catch (e) {
    print('caught');
    rethrow;
  }
}
''',
        },
      });
      final trace = _hostTrace(runtime) as EvalStackTrace;
      expect(trace.frames, [_frame('fail', 2, 3), _frame('main', 6, 5)]);
    });

    test('throwing a caught exception again starts a new stack trace', () {
      final runtime = compiler.compileWriteAndLoad({
        'example': {
          'main.dart': '''
void fail() {
  throw Exception('x');
}
void main() {
  try {
    fail();
  } catch (e) {
    throw e;
  }
}
''',
        },
      });
      final trace = _hostTrace(runtime) as EvalStackTrace;
      expect(trace.frames, [_frame('main', 8, 5)]);
    });

    test('exception passing through finally keeps its stack trace', () {
      final runtime = compiler.compileWriteAndLoad({
        'example': {
          'main.dart': '''
void fail() {
  throw Exception('x');
}
void main() {
  try {
    fail();
  } finally {
    print('finally');
  }
}
''',
        },
      });
      final trace = _hostTrace(runtime) as EvalStackTrace;
      expect(trace.frames, [_frame('fail', 2, 3), _frame('main', 6, 5)]);
    });

    test('closures called from host code', () {
      final runtime = compiler.compileWriteAndLoad({
        'example': {
          'main.dart': '''
void main() {
  final list = [1, 2, 3];
  list.forEach((x) {
    if (x == 2) {
      throw Exception('in closure');
    }
  });
}
''',
        },
      });
      final trace = _hostTrace(runtime) as EvalStackTrace;
      expect(trace.frames, [
        _frame('main.<anonymous closure>', 5, 7),
        _frame('main', 3, 8),
      ]);
      expect(
        trace.toString(),
        startsWith(
          '#0      main.<anonymous closure> (package:example/main.dart:5:7)\n'
          '<host code>\n'
          '#1      main (package:example/main.dart:3:8)\n',
        ),
      );
    });

    test('exception from a closure can be caught by its caller', () {
      final runtime = compiler.compileWriteAndLoad({
        'example': {
          'main.dart': '''
String main() {
  try {
    [1].forEach((x) {
      throw Exception('in closure');
    });
  } catch (e, s) {
    return s.toString();
  }
  return '';
}
''',
        },
      });
      expect(
        runtime.executeLib('package:example/main.dart', 'main'),
        $String(
          '#0      main.<anonymous closure> (package:example/main.dart:4:7)\n'
          '<host code>\n'
          '#1      main (package:example/main.dart:3:9)\n',
        ),
      );
    });

    test('local functions', () {
      final runtime = compiler.compileWriteAndLoad({
        'example': {
          'main.dart': '''
void main() {
  void inner() {
    throw Exception('x');
  }
  inner();
}
''',
        },
      });
      final trace = _hostTrace(runtime) as EvalStackTrace;
      expect(trace.frames, [_frame('main.inner', 3, 5), _frame('main', 5, 3)]);
    });

    test('StackTrace.current', () {
      final runtime = compiler.compileWriteAndLoad({
        'example': {
          'main.dart': '''
String inner() {
  return StackTrace.current.toString();
}
String main() {
  return inner();
}
''',
        },
      });
      expect(
        runtime.executeLib('package:example/main.dart', 'main'),
        $String(
          '#0      inner (package:example/main.dart:2:21)\n'
          '#1      main (package:example/main.dart:5:10)\n',
        ),
      );
    });

    test('frames in part files report the part URI', () {
      final runtime = compiler.compileWriteAndLoad({
        'example': {
          'main.dart': '''
part 'package:example/other.dart';
void main() {
  other();
}
''',
          'other.dart': '''
part of 'package:example/main.dart';

void other() {
  throw Exception('in part');
}
''',
        },
      });
      final trace = _hostTrace(runtime) as EvalStackTrace;
      expect(
        trace.frames.first,
        isA<EvalStackFrame>()
            .having((f) => f.uri, 'uri', 'package:example/other.dart')
            .having((f) => f.line, 'line', 4)
            .having((f) => f.column, 'column', 3),
      );
      expect(trace.frames[1], _frame('main', 3, 3));
    });

    test('async function error carries the stack trace', () async {
      final runtime = compiler.compileWriteAndLoad({
        'example': {
          'main.dart': '''
Future<void> f() async {
  await Future.delayed(Duration(milliseconds: 1));
  throw Exception('after await');
}
Future<void> main() async {
  await f();
}
''',
        },
      });
      final result = runtime.executeLib('package:example/main.dart', 'main');
      try {
        await (result as $Future).$value;
        fail('expected main() to throw');
      } catch (e, s) {
        expect(s, isA<EvalStackTrace>());
        expect((s as EvalStackTrace).frames.first, _frame('f', 3, 3));
      }
    });

    test('works with Runtime.ofProgram', () {
      final program = compiler.compile({
        'example': {
          'main.dart': '''
void main() {
  throw Exception('x');
}
''',
        },
      });
      final trace = _hostTrace(Runtime.ofProgram(program)) as EvalStackTrace;
      expect(trace.frames, [_frame('main', 2, 3)]);
    });

    test('without a source map, frames fall back to bytecode offsets', () {
      compiler.emitSourceMap = false;
      final program = compiler.compile({
        'example': {
          'main.dart': '''
int main() {
  try {
    throw Exception('x');
  } catch (e) {
    return 3;
  }
}
''',
        },
      });
      expect(program.sourceMap, isEmpty);
      final runtime = Runtime(program.write().buffer.asByteData());
      expect(runtime.executeLib('package:example/main.dart', 'main'), 3);

      final throwing = compiler.compileWriteAndLoad({
        'example': {
          'main.dart': '''
void main() {
  throw Exception('x');
}
''',
        },
      });
      final trace = _hostTrace(throwing) as EvalStackTrace;
      expect(trace.frames, hasLength(1));
      expect(trace.frames.single.hasLocation, isFalse);
      expect(trace.toString(), startsWith('#0      <unknown> (bytecode @'));
    });
  });
}
