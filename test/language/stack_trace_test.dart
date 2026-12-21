import 'package:dart_eval/dart_eval.dart';
import 'package:dart_eval/src/eval/runtime/runtime.dart' show RuntimeException;
import 'package:test/test.dart';

// Expected frames are what the Dart VM reports for the same programs.

const _library = 'package:example/main.dart';

Program _compile(Map<String, String> files, {bool emitSourceMap = true}) =>
    (Compiler()..emitSourceMap = emitSourceMap).compile({'example': files});

Iterable<(String, Runtime)> _runtimes(Program program) sync* {
  yield ('fresh', Runtime.ofProgram(program));
  yield ('serialized', Runtime(program.write().buffer));
}

/// The trace a host sees when [runtime]'s `main` throws.
EvalStackTrace _hostTrace(Runtime runtime) {
  try {
    runtime.executeLib(_library, 'main');
  } catch (_, trace) {
    return trace as EvalStackTrace;
  }
  fail('expected main() to throw');
}

List<String> _frames(EvalStackTrace trace) => [
  for (final frame in trace.frames)
    '${frame.function} ${frame.line}:${frame.column}',
];

void _expectFrames(String source, List<String> frames) {
  for (final (kind, runtime) in _runtimes(_compile({'main.dart': source}))) {
    expect(_frames(_hostTrace(runtime)), frames, reason: kind);
  }
}

void main() {
  group('Stack traces', () {
    test('an uncaught exception carries source locations', () {
      final program = _compile({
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
      });
      for (final (kind, runtime) in _runtimes(program)) {
        final trace = _hostTrace(runtime);
        expect(_frames(trace), [
          'new Foo 4:7',
          'Foo.bar 9:12',
          'helper 13:24',
          'main 16:10',
        ], reason: kind);
        expect(
          trace.frames.first,
          isA<EvalStackFrame>()
              .having((f) => f.uri, 'uri', _library)
              .having((f) => f.library, 'library', _library),
          reason: kind,
        );
        expect(
          trace.toString(),
          startsWith(
            '#0      new Foo ($_library:4:7)\n'
            '#1      Foo.bar ($_library:9:12)\n'
            '#2      helper ($_library:13:24)\n'
            '#3      main ($_library:16:10)\n'
            '<host code>\n',
          ),
          reason: kind,
        );
        expect(trace.toString(), contains('Runtime.executeLib'), reason: kind);
      }
    });

    test('an uncaught exception keeps its identity and type', () {
      final program = _compile({
        'main.dart': '''
void main() {
  throw StateError('bad');
}
''',
      });
      for (final (kind, runtime) in _runtimes(program)) {
        expect(
          () => runtime.executeLib(_library, 'main'),
          throwsA(isA<StateError>()),
          reason: kind,
        );
      }
    });

    test('a host error points at the failing expression', () {
      _expectFrames(
        '''
int main() {
  final list = [1, 2, 3];
  return list[10];
}
''',
        ['main 3:14'],
      );
      _expectFrames(
        '''
Object value() => 'text';

int main() {
  final v = value();
  return (v as int) + 1;
}
''',
        ['main 5:13'],
      );
      _expectFrames(
        '''
String? name() => null;

int main() {
  final n = name();
  return n!.length;
}
''',
        ['main 5:11'],
      );
      _expectFrames(
        '''
class Parser {
  static int parse(String s) => int.parse(s);
}

int main() {
  return Parser.parse('x1');
}
''',
        ['Parser.parse 2:37', 'main 6:17'],
      );
    });

    test('a runtime exception carries the evaluated stack trace', () {
      final program = _compile({
        'main.dart': '''
int main() {
  final list = [1, 2, 3];
  return list[10];
}
''',
      });
      for (final (kind, runtime) in _runtimes(program)) {
        try {
          runtime.executeLib(_library, 'main');
          fail('expected main() to throw');
        } on RuntimeException catch (e, trace) {
          expect(e.caughtException, isA<RangeError>(), reason: kind);
          expect(identical(e.stackTrace, trace), isTrue, reason: kind);
          expect(e.toString(), contains('main ($_library:3:14)'));
        }
      }
    });

    test('getters and operators are named frames', () {
      _expectFrames(
        '''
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
        ['A.boom 3:5', 'A.+ 6:28', 'main 11:12'],
      );
    });

    test('closures and local functions are named like the Dart VM does', () {
      _expectFrames(
        '''
void main() {
  final list = [1, 2, 3];
  list.forEach((x) {
    if (x == 2) {
      throw Exception('in closure');
    }
  });
}
''',
        ['main.<anonymous closure> 5:7', 'main 3:8'],
      );
      _expectFrames(
        '''
void main() {
  void inner() {
    throw Exception('x');
  }

  inner();
}
''',
        ['main.inner 3:5', 'main 6:3'],
      );
    });

    test('rethrow keeps the original stack trace', () {
      _expectFrames(
        '''
void fail() {
  throw Exception('x');
}

void main() {
  try {
    fail();
  } catch (e) {
    rethrow;
  }
}
''',
        ['fail 2:3', 'main 7:5'],
      );
    });

    test('throwing a caught exception again starts a new stack trace', () {
      _expectFrames(
        '''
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
        ['main 9:5'],
      );
    });

    test('an exception passing through finally keeps its stack trace', () {
      _expectFrames(
        '''
void fail() {
  throw Exception('x');
}

void main() {
  try {
    fail();
  } finally {
    [].clear();
  }
}
''',
        ['fail 2:3', 'main 7:5'],
      );
    });

    test('catch (e, s) receives the evaluated stack trace', () {
      final program = _compile({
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
      });
      for (final (kind, runtime) in _runtimes(program)) {
        expect(
          runtime.executeLib(_library, 'main'),
          startsWith(
            '#0      main.<anonymous closure> ($_library:4:7)\n'
            '#1      main ($_library:3:9)\n'
            '<host code>\n',
          ),
          reason: kind,
        );
      }
    });

    test('StackTrace.current reports the evaluated frames', () {
      final program = _compile({
        'main.dart': '''
String inner() {
  return StackTrace.current.toString();
}

String main() {
  return inner();
}
''',
      });
      for (final (kind, runtime) in _runtimes(program)) {
        expect(
          runtime.executeLib(_library, 'main'),
          startsWith(
            '#0      inner ($_library:2:21)\n'
            '#1      main ($_library:6:10)\n'
            '<host code>\n',
          ),
          reason: kind,
        );
      }
    });

    test('frames in part files report the part URI', () {
      final program = _compile({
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
      });
      for (final (kind, runtime) in _runtimes(program)) {
        final trace = _hostTrace(runtime);
        expect(
          trace.frames.first,
          isA<EvalStackFrame>()
              .having((f) => f.function, 'function', 'other')
              .having((f) => f.uri, 'uri', 'package:example/other.dart')
              .having((f) => f.library, 'library', _library)
              .having((f) => f.line, 'line', 4)
              .having((f) => f.column, 'column', 3),
          reason: kind,
        );
        expect(_frames(trace)[1], 'main 4:3', reason: kind);
      }
    });

    test('an async function error carries the stack trace', () async {
      final program = _compile({
        'main.dart': '''
Future<void> f() async {
  await Future.delayed(Duration(milliseconds: 1));
  throw Exception('after await');
}

Future<void> main() async {
  await f();
}
''',
      });
      for (final (kind, runtime) in _runtimes(program)) {
        try {
          await (runtime.executeLib(_library, 'main') as Future);
          fail('expected main() to throw');
        } catch (_, trace) {
          expect(trace, isA<EvalStackTrace>(), reason: kind);
          expect(_frames(trace as EvalStackTrace), [
            'f 3:3',
            'main 7:3',
          ], reason: kind);
        }
      }
    });

    test('without a source map, frames name only the function', () {
      final source = {
        'main.dart': '''
void main() {
  throw Exception('x');
}
''',
      };
      final program = _compile(source, emitSourceMap: false);
      expect(program.typedProgram.sourceMap.isEmpty, isTrue);
      expect(_compile(source).typedProgram.sourceMap.isEmpty, isFalse);
      for (final (kind, runtime) in _runtimes(program)) {
        final trace = _hostTrace(runtime);
        expect(trace.frames.single.hasLocation, isFalse, reason: kind);
        expect(
          trace.toString(),
          startsWith('#0      main ($_library)\n<host code>\n'),
          reason: kind,
        );
      }
    });
  });
}
