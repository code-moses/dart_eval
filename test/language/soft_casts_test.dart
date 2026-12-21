import 'package:dart_eval/dart_eval.dart';
import 'package:dart_eval/src/eval/runtime/runtime.dart' show RuntimeException;
import 'package:test/test.dart';

const _library = 'package:soft_casts/main.dart';

Iterable<(String, Runtime)> _runtimes(
  String source, {
  bool softNullableCasts = false,
  bool softNumericCasts = false,
}) sync* {
  final compiler = Compiler()
    ..softNullableCasts = softNullableCasts
    ..softNumericCasts = softNumericCasts;
  final program = compiler.compile({
    'soft_casts': {'main.dart': source},
  });
  yield ('fresh', Runtime.ofProgram(program));
  yield ('serialized', Runtime(program.write().buffer));
}

void main() {
  group('softNullableCasts', () {
    const source = '''
      String main() {
        final m = <String, Object?>{'a': null, 'b': 'text', 'c': 42};
        final out = <Object?>[
          // A value of another type casts to null instead of throwing.
          m['c'] as String?,
          (m['c'] as String?) ?? 'fallback',
          // Values of the type and null keep their value.
          m['b'] as String?,
          (m['b'] as String?)?.length,
          m['a'] as String?,
        ];
        // Casts to non-nullable types stay strict.
        try {
          m['c'] as String;
          out.add('no throw');
        } on TypeError {
          out.add('strict throw');
        }
        return out.join(',');
      }
    ''';

    test('a failed cast to a nullable type yields null', () {
      for (final (kind, runtime) in _runtimes(
        source,
        softNullableCasts: true,
      )) {
        expect(
          runtime.executeLib(_library, 'main'),
          'null,fallback,text,4,null,strict throw',
          reason: kind,
        );
      }
    });

    test('is off by default', () {
      for (final (kind, runtime) in _runtimes(source)) {
        expect(
          () => runtime.executeLib(_library, 'main'),
          throwsA(
            isA<RuntimeException>().having(
              (e) => e.caughtException,
              'caughtException',
              isA<TypeError>(),
            ),
          ),
          reason: kind,
        );
      }
    });

    test('does not promote the operand', () {
      for (final (kind, runtime) in _runtimes('''
        String main() {
          Object? value = 42;
          final cast = value as String?;
          return '\$cast \${value is int}';
        }
      ''', softNullableCasts: true)) {
        expect(runtime.executeLib(_library, 'main'), 'null true', reason: kind);
      }
    });
  });

  group('softNumericCasts', () {
    test('numeric values convert instead of throwing', () {
      for (final (kind, runtime) in _runtimes('''
        String main() {
          int i = 3;
          double d = 2.5;
          num n = 4.7;
          dynamic dyn = 5;
          final out = <Object?>[
            // Statically numeric values convert.
            i as double,
            d as int,
            n as int,
            n as double,
            (i as double) + 0.25,
            // Values held as dynamic convert at runtime.
            dyn as double,
          ];
          dyn = 1.9;
          out.add(dyn as int);
          Object? boxed = 7;
          out.add(boxed as double);
          // Casting to num needs no conversion.
          out.add(i as num);
          // Nullable targets convert nums and accept null.
          out.add(i as double?);
          dyn = null;
          out.add(dyn as double?);
          return out.join(',');
        }
      ''', softNumericCasts: true)) {
        expect(
          runtime.executeLib(_library, 'main'),
          '3.0,2,4,4.7,3.25,5.0,1,7.0,3,3.0,null',
          reason: kind,
        );
      }
    });

    test('null and non-numeric values still throw', () {
      for (final (kind, runtime) in _runtimes('''
        String main() {
          final out = <String>[];
          dynamic dyn;
          try {
            dyn as double;
          } on TypeError {
            out.add('null throw');
          }
          dyn = 'text';
          try {
            dyn as int;
          } on TypeError {
            out.add('string throw');
          }
          try {
            dyn as int?;
          } on TypeError {
            out.add('nullable string throw');
          }
          return out.join(',');
        }
      ''', softNumericCasts: true)) {
        expect(
          runtime.executeLib(_library, 'main'),
          'null throw,string throw,nullable string throw',
          reason: kind,
        );
      }
    });

    test('combined with softNullableCasts', () {
      for (final (kind, runtime) in _runtimes(
        '''
        String main() {
          dynamic dyn = 4;
          final out = <Object?>[
            // The numeric conversion applies first.
            dyn as double?,
          ];
          dyn = 'text';
          // Other values soft-cast to null.
          out.add(dyn as double?);
          // Non-nullable targets stay strict.
          try {
            dyn as double;
            out.add('no throw');
          } on TypeError {
            out.add('strict throw');
          }
          return out.join(',');
        }
      ''',
        softNullableCasts: true,
        softNumericCasts: true,
      )) {
        expect(
          runtime.executeLib(_library, 'main'),
          '4.0,null,strict throw',
          reason: kind,
        );
      }
    });

    test('is off by default', () {
      for (final (kind, runtime) in _runtimes('''
        double main() {
          dynamic dyn = 5;
          return dyn as double;
        }
      ''')) {
        expect(
          () => runtime.executeLib(_library, 'main'),
          throwsA(
            isA<RuntimeException>().having(
              (e) => e.caughtException,
              'caughtException',
              isA<TypeError>(),
            ),
          ),
          reason: kind,
        );
      }
    });
  });
}
