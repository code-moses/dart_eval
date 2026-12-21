import 'package:dart_eval/dart_eval.dart';
import 'package:dart_eval/src/eval/compiler/errors.dart';
import 'package:dart_eval/src/eval/runtime/runtime.dart' show RuntimeException;
import 'package:test/test.dart';

const _library = 'package:soft_null/main.dart';

/// Helpers returning nullable values, so flow analysis can't promote them.
const _helpers = '''
  String? ns(String? v) => v;
  int? ni(int? v) => v;
  double? nd(double? v) => v;
  bool? nb(bool? v) => v;
  List<int>? nl(List<int>? v) => v;
''';

Program _compile(String source, {bool softNullSafety = true}) {
  final compiler = Compiler()..softNullSafety = softNullSafety;
  return compiler.compile({
    'soft_null': {'main.dart': '$_helpers\n$source'},
  });
}

Iterable<(String, Runtime)> _runtimes(String source) sync* {
  final program = _compile(source);
  yield ('fresh', Runtime.ofProgram(program));
  yield ('serialized', Runtime(program.write().buffer));
}

void _expectResult(String source, Object? expected) {
  for (final (kind, runtime) in _runtimes(source)) {
    expect(runtime.executeLib(_library, 'main'), expected, reason: kind);
  }
}

final _throwsTypeError = throwsA(
  isA<RuntimeException>().having(
    (e) => e.caughtException,
    'caughtException',
    isA<TypeError>(),
  ),
);

void main() {
  group('softNullSafety', () {
    test('accepts nullable values in assignment positions', () {
      _expectResult('''
        class Box {
          String value = '';
          final String fixed;
          Box(String? v) : fixed = v;
        }
        String take(String s, {required String named}) => s + named;
        String main() {
          String local = ns('a');
          local = ns('b');
          final box = Box(ns('c'))..value = ns('d');
          final list = <String>[ns('e')];
          final map = <String, int>{'f': ni(1)};
          final m = {'g': 'h'};
          String fromMap = m['g'];
          return [
            local,
            box.fixed,
            box.value,
            ...list,
            map['f'],
            fromMap,
            take(ns('i'), named: ns('j')),
          ].join(',');
        }
      ''', 'b,c,d,e,1,h,ij');
    });

    test('accepts nullable values as return values', () async {
      _expectResult('''
        String main() => ns('sync');
      ''', 'sync');
      for (final (kind, runtime) in _runtimes('''
        Future<String> main() async => ns('async');
      ''')) {
        // Async entry points complete with the wrapped value.
        final result = await runtime.executeLib(_library, 'main');
        expect(result.$value, 'async', reason: kind);
      }
    });

    test('accepts nullable operands of operators', () {
      _expectResult('''
        String main() {
          var counter = ni(1);
          counter += 1;
          final list = nl([5, 6]);
          list[0] = ni(7);
          return [
            ns('a') + ';',
            ni(1) + 1,
            1 + ni(2),
            ni(1) + nd(0.5),
            ni(3) > 2,
            -ni(4),
            -nd(1.5),
            ~ni(0),
            counter,
            list[ni(0)],
          ].join(',');
        }
      ''', 'a;,2,3,1.5,true,-4,-1.5,-1,2,7');
    });

    test('accepts nullable conditions', () {
      _expectResult('''
        String main() {
          var i = 0;
          while (nb(i < 3)) i++;
          final out = [i];
          if (nb(true)) out.add(1);
          out.add(nb(false) ? 1 : 0);
          out.add(nb(true) && !nb(false) ? 1 : 0);
          return out.join(',');
        }
      ''', '3,1,0,1');
    });

    test('accepts nullable iterables', () {
      _expectResult('''
        String main() {
          var sum = 0;
          for (final x in nl([1, 2, 3])) sum += x;
          return [sum, ...nl([4])].join(',');
        }
      ''', '6,4');
    });

    test('throws a TypeError where a null value is used', () {
      for (final source in [
        "String main() => ns(null) + ';';",
        'int main() { int value = ni(null); return value; }',
        'String take(String s) => s; String main() => take(ns(null));',
        "String main() { if (nb(null)) return 'y'; return 'n'; }",
        'int main() { for (final x in nl(null)) return x; return 0; }',
      ]) {
        for (final (kind, runtime) in _runtimes(source)) {
          expect(
            () => runtime.executeLib(_library, 'main'),
            _throwsTypeError,
            reason: '$kind: $source',
          );
        }
      }
    });

    test('the TypeError points at the implicit check', () {
      for (final (kind, runtime) in _runtimes('''
        String take(String s) => s;
        String main() {
          return take(ns(null));
        }
      ''')) {
        expect(
          () => runtime.executeLib(_library, 'main'),
          throwsA(
            isA<RuntimeException>().having(
              (e) => e.stackTrace.toString(),
              'stackTrace',
              startsWith('#0      main ($_library:9:'),
            ),
          ),
          reason: kind,
        );
      }
    });

    test('keeps null-aware operators and null tests intact', () {
      _expectResult('''
        String main() => [
          ni(null) ?? 5,
          ni(null)?.abs(),
          ni(null) == null,
          ns(null) != null,
          [...?nl(null)].length,
        ].join(',');
      ''', '5,null,true,false,0');
    });

    test('still rejects downcasts and type parameter mismatches', () {
      for (final source in [
        "String main() { Object? o = 'a'; String s = o; return s; }",
        'T pick<T>(T? v) => v; int main() => pick(1);',
        "int main() => ns('a');",
      ]) {
        expect(
          () => _compile(source),
          throwsA(isA<CompileError>()),
          reason: source,
        );
      }
    });

    test('is off by default', () {
      for (final source in [
        "String main() => ns('a');",
        'int main() => ni(1) + 1;',
        "String main() { if (nb(true)) return 'y'; return 'n'; }",
        'int main() { var t = 0; for (final x in nl([1])) t += x; return t; }',
      ]) {
        expect(
          () => _compile(source, softNullSafety: false),
          throwsA(isA<CompileError>()),
          reason: source,
        );
      }
    });
  });
}
