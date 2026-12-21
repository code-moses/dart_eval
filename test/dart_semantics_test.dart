import 'package:dart_eval/dart_eval.dart';
import 'package:dart_eval/stdlib/core.dart';
import 'package:test/test.dart';

/// Edge-case tests verifying that evaluated code matches real Dart semantics.
/// Each test's expectation is what the equivalent native Dart program
/// produces.
void main() {
  late Compiler compiler;

  setUp(() {
    compiler = Compiler();
  });

  dynamic run(String source) {
    final runtime = compiler.compileWriteAndLoad({
      'example': {'main.dart': source},
    });
    return runtime.executeLib('package:example/main.dart', 'main');
  }

  group('Number semantics', () {
    test('Truncating division and euclidean modulo', () {
      expect(
        run('''
          String main() {
            return [7 ~/ 2, -7 ~/ 2, 7 % -2, -7 % 2, 7 % 2].join(',');
          }
        '''),
        $String('3,-3,1,1,1'),
      );
    });

    test('Double precision and int/double equality', () {
      expect(
        run('''
          String main() {
            final sum = 0.1 + 0.2;
            return [sum == 0.3, 1 == 1.0, sum.toStringAsFixed(1)].join(',');
          }
        '''),
        $String('false,true,0.3'),
      );
    });

    test('NaN is not equal to itself, division by zero yields infinity', () {
      expect(
        run('''
          String main() {
            final nan = 0 / 0;
            final inf = 1 / 0;
            return [nan == nan, nan.isNaN, inf.isInfinite, inf > 0].join(',');
          }
        '''),
        $String('false,true,true,true'),
      );
    });

    test('Bitwise and shift operators', () {
      expect(
        run('''
          String main() {
            return [1 << 3, 16 >> 2, 5 & 3, 5 | 2, 5 ^ 3].join(',');
          }
        '''),
        $String('8,4,1,7,6'),
      );
    });

    test('Integer parsing and radix conversion', () {
      expect(
        run('''
          String main() {
            return [int.parse('-42'), 255.toRadixString(16), int.parse('ff', radix: 16)].join(',');
          }
        '''),
        $String('-42,ff,255'),
      );
    });

    test('num method results: abs, clamp, floor/ceil/round on negatives', () {
      expect(
        run('''
          String main() {
            return [(-5).abs(), 7.clamp(1, 5), (-2.5).round(), (-2.5).floor(), (-2.5).ceil(), 2.5.round()].join(',');
          }
        '''),
        $String('5,5,-3,-3,-2,3'),
      );
    });
  });

  group('String semantics', () {
    test('Adjacent literals, raw strings and escapes', () {
      expect(
        run(r'''
          String main() {
            final adj = 'a' 'b';
            final raw = r'a\nb';
            return [adj, raw.length, 'A', '\x41'].join(',');
          }
        '''),
        $String('ab,4,A,A'),
      );
    });

    test('Indexing, substring edge cases and code units', () {
      expect(
        run('''
          String main() {
            final s = 'hello';
            return [s[1], s.substring(2, 2).isEmpty, s.codeUnitAt(0), s.substring(3)].join(',');
          }
        '''),
        $String('e,true,104,lo'),
      );
    });

    test('Nested interpolation and expression interpolation', () {
      expect(
        run(r'''
          String main() {
            final x = 3;
            return '${'inner ${x * 2}'} outer ${x + 1}';
          }
        '''),
        $String('inner 6 outer 4'),
      );
    });

    test('split/join round trip, replaceAll, padding and trim', () {
      expect(
        run('''
          String main() {
            return [
              'a,b,c'.split(',').join('-'),
              'banana'.replaceAll('a', 'o'),
              '5'.padLeft(3, '0'),
              ' hi '.trim(),
              'abc'.indexOf('z'),
            ].join('|');
          }
        '''),
        $String('a-b-c|bonono|005|hi|-1'),
      );
    });

    test('compareTo, startsWith, endsWith and contains', () {
      expect(
        run('''
          String main() {
            return [
              'a'.compareTo('b'),
              'b'.compareTo('a'),
              'a'.compareTo('a'),
              'dart'.startsWith('da'),
              'dart'.endsWith('rt'),
              'dart'.contains('ar'),
            ].join(',');
          }
        '''),
        $String('-1,1,0,true,true,true'),
      );
    });
  });

  group('Null safety semantics', () {
    test('?? and ??= evaluate the right operand only when needed', () {
      expect(
        run('''
          var log = '';
          int effect(int v) { log = log + 'e\$v;'; return v; }
          String main() {
            int? a;
            final r1 = a ?? effect(1);
            int? b = 5;
            final r2 = b ?? effect(2);
            b ??= effect(3);
            return [r1, r2, b, log].join(',');
          }
        '''),
        $String('1,5,5,e1;'),
      );
    });

    test('?. short-circuits on null and returns null', () {
      expect(
        run('''
          String main() {
            String? s;
            final r = s?.toUpperCase();
            String? t = 'ok';
            final u = t?.toUpperCase();
            return [r == null, u].join(',');
          }
        '''),
        $String('true,OK'),
      );
    });

    test('Chained null-aware access on nullable class fields', () {
      expect(
        run('''
          class Node {
            Node? next;
            int value;
            Node(this.value);
          }
          String main() {
            final a = Node(1);
            a.next = Node(2);
            return [a.next?.value, a.next?.next?.value == null].join(',');
          }
        '''),
        $String('2,true'),
      );
    });

    test('Null-shorting: a null receiver skips the rest of the chain', () {
      expect(
        run('''
          class Node {
            Node? next;
            int value;
            Node(this.value);
          }
          String main() {
            final m = <String, dynamic>{'k': ' v '};
            String? s;
            List<int>? l;
            final a = Node(1);
            return [
              m['x']?.toString().trim(),
              m['k']?.toString().trim(),
              s?.trim().length,
              'ab'.substring(0)?.toUpperCase().length,
              l?.first.toString(),
              a.next?.value.toString(),
              a.next?.next?.value.toString(),
            ].join(',');
          }
        '''),
        $String('null,v,null,2,null,null,null'),
      );
    });

    test(
      'Null-shorting evaluates the receiver once, and only the guarded part',
      () {
        expect(
          run('''
          var calls = 0;
          String? source(String? v) { calls++; return v; }
          String main() {
            final a = source(' x ')?.trim().toUpperCase();
            final b = source(null)?.trim().toUpperCase();
            final c = (source(null)?.trim())?.length;
            return [a, b, c, calls].join(',');
          }
        '''),
          $String('X,null,null,3'),
        );
      },
    );

    test('Null-shorting through several null-aware links', () {
      expect(
        run('''
          class Box {
            Box? inner;
            String? label;
            Box({this.inner, this.label});
          }
          String main() {
            final full = Box(inner: Box(label: ' deep '));
            final noLabel = Box(inner: Box());
            final empty = Box();
            String? f(Box b) => b.inner?.label?.trim().toUpperCase();
            return [f(full), f(noLabel), f(empty)].join(',');
          }
        '''),
        $String('DEEP,null,null'),
      );
    });

    test('! on a dynamic operand tests for bool at runtime', () {
      expect(
        run('''
          String main() {
            dynamic yes = true;
            dynamic no = false;
            dynamic number = 1;
            var threw = false;
            try {
              !number;
            } catch (e) {
              threw = true;
            }
            return [!yes, !no, !!yes, threw].join(',');
          }
        '''),
        $String('false,true,true,true'),
      );
    });
  });

  group('Control flow semantics', () {
    test('Short-circuit && and || skip right operand side effects', () {
      expect(
        run('''
          var log = '';
          bool effect(bool v, String tag) { log = log + tag; return v; }
          String main() {
            final a = effect(false, 'a') && effect(true, 'b');
            final b = effect(true, 'c') || effect(true, 'd');
            return [a, b, log].join(',');
          }
        '''),
        $String('false,true,ac'),
      );
    });

    test('do-while runs at least once; while false never runs', () {
      expect(
        run('''
          String main() {
            var log = '';
            do { log = log + 'once;'; } while (false);
            while (false) { log = log + 'never;'; }
            var i = 0;
            do { i++; } while (i < 3);
            return [log, i].join(',');
          }
        '''),
        $String('once;,3'),
      );
    });

    test('for loop with multiple declarations and updaters', () {
      expect(
        run('''
          int main() {
            var total = 0;
            for (var i = 0, j = 10; i < j; i++, j--) {
              total += j - i;
            }
            return total;
          }
        '''),
        30,
      );
    });

    test('break and continue interact correctly in nested loops', () {
      expect(
        run('''
          String main() {
            var log = '';
            for (var i = 0; i < 3; i++) {
              for (var j = 0; j < 3; j++) {
                if (j == 2) break;
                if (i == 1) continue;
                log = log + '\$i\$j;';
              }
            }
            return log;
          }
        '''),
        $String('00;01;20;21;'),
      );
    });

    test('Nested ternary expressions associate correctly', () {
      expect(
        run('''
          String main() {
            String grade(int s) => s > 89 ? 'A' : s > 79 ? 'B' : s > 69 ? 'C' : 'F';
            return [grade(95), grade(85), grade(72), grade(12)].join(',');
          }
        '''),
        $String('A,B,C,F'),
      );
    });

    test('switch on strings with grouped cases and default', () {
      expect(
        run('''
          String classify(String s) {
            switch (s) {
              case 'a':
              case 'e':
              case 'i':
              case 'o':
              case 'u':
                return 'vowel';
              case 'z':
                return 'rare';
              default:
                return 'consonant';
            }
          }
          String main() {
            return [classify('a'), classify('z'), classify('k')].join(',');
          }
        '''),
        $String('vowel,rare,consonant'),
      );
    });
  });

  group('Function and closure semantics', () {
    test('Local functions keep their declared return type', () {
      expect(
        run('''
          String main() {
            bool isSet(dynamic v) => v != null && v.toString().isNotEmpty;
            String label(int n) { return 'n' * n; }
            int? maybe(bool b) => b ? 1 : null;
            double half(int n) => n / 2;
            return [
              !isSet(null),
              !isSet('x') || isSet(''),
              label(3).length,
              maybe(false) ?? 7,
              half(3) + 1,
            ].join(',');
          }
        '''),
        $String('true,false,3,7,2.5'),
      );
    });

    test('Async local functions keep their declared return type', () async {
      expect(
        await run('''
          Future<String> main() async {
            Future<bool> ready() async => false;
            return (!(await ready())).toString();
          }
        '''),
        $String('true'),
      );
    });

    test('Currying: closures over closures', () {
      expect(
        run('''
          int main() {
            final mul = (int a) => (int b) => a * b;
            final triple = mul(3);
            return triple(4) + mul(2)(5);
          }
        '''),
        22,
      );
    });

    test('Closures share mutable captured state', () {
      expect(
        run('''
          String main() {
            var count = 0;
            final inc = () { count++; };
            final dec = () { count--; };
            inc(); inc(); inc(); dec();
            return [count].join('');
          }
        '''),
        $String('2'),
      );
    });

    test('Optional positional and named parameter defaults', () {
      expect(
        run('''
          String pos(int a, [int b = 2, int c = 3]) => '\$a\$b\$c';
          String named(int a, {int x = 7, int? y}) => '\$a\$x\${y ?? 0}';
          String main() {
            return [pos(1), pos(1, 9), pos(1, 9, 8), named(1), named(1, y: 5), named(1, x: 2, y: 3)].join(',');
          }
        '''),
        $String('123,193,198,170,175,123'),
      );
    });

    test('Local function recursion and mutual recursion', () {
      expect(
        run('''
          bool isEven(int n) => n == 0 ? true : isOdd(n - 1);
          bool isOdd(int n) => n == 0 ? false : isEven(n - 1);
          int main() {
            int fact(int n) => n <= 1 ? 1 : n * fact(n - 1);
            return fact(5) + (isEven(10) ? 1 : 0) + (isOdd(7) ? 1 : 0);
          }
        '''),
        122,
      );
    });

    test('Immediately invoked function expression', () {
      expect(
        run('''
          int main() {
            return (() => 5)() + ((int x) => x * 2)(10);
          }
        '''),
        25,
      );
    });

    test('Function passed as argument and invoked by callee', () {
      expect(
        run('''
          int apply(int Function(int) f, int v) => f(v);
          int addOne(int x) => x + 1;
          int main() {
            return apply(addOne, 1) + apply((x) => x * 10, 2);
          }
        '''),
        22,
      );
    });
  });

  group('Increment, decrement and compound assignment', () {
    test('Postfix returns old value, prefix returns new value', () {
      expect(
        run('''
          String main() {
            var i = 5;
            final post = i++;
            final pre = ++i;
            var j = 5;
            final postD = j--;
            final preD = --j;
            return [post, pre, i, postD, preD, j].join(',');
          }
        '''),
        $String('5,7,7,5,3,3'),
      );
    });

    test('Compound assignment on locals, fields, and list elements', () {
      expect(
        run('''
          class Counter { int n = 10; }
          String main() {
            var x = 8;
            x ~/= 3;
            x *= 5;
            x -= 1;
            x %= 6;
            final c = Counter();
            c.n += 5;
            final list = [1, 2, 3];
            list[1] += 10;
            return [x, c.n, list[1]].join(',');
          }
        '''),
        $String('3,15,12'),
      );
    });
  });

  group('Class semantics', () {
    test('Virtual dispatch with super call chains', () {
      expect(
        run('''
          class A { String m() => 'A'; }
          class B extends A { String m() => 'B>' + super.m(); }
          class C extends B { String m() => 'C>' + super.m(); }
          String main() {
            final A obj = C();
            return obj.m();
          }
        '''),
        $String('C>B>A'),
      );
    });

    test('Getters and setters behave like computed properties', () {
      expect(
        run('''
          class Celsius {
            double degrees;
            Celsius(this.degrees);
            double get fahrenheit => degrees * 1.8 + 32;
            set fahrenheit(double f) => degrees = (f - 32) / 1.8;
          }
          String main() {
            final t = Celsius(100.0);
            final boiling = t.fahrenheit;
            t.fahrenheit = 32.0;
            return [boiling, t.degrees].join(',');
          }
        '''),
        $String('212.0,0.0'),
      );
    });

    test('Static state is shared across instances', () {
      expect(
        run('''
          class Registry {
            static int count = 0;
            static int bump() => ++count;
            Registry() { bump(); }
          }
          int main() {
            Registry(); Registry(); Registry();
            Registry.bump();
            return Registry.count;
          }
        '''),
        4,
      );
    });

    test('Operator overloads compose with compound assignment', () {
      expect(
        run('''
          class Vec {
            final int x, y;
            Vec(this.x, this.y);
            Vec operator +(Vec o) => Vec(x + o.x, y + o.y);
            Vec operator *(int k) => Vec(x * k, y * k);
          }
          String main() {
            var v = Vec(1, 2);
            v += Vec(3, 4);
            final w = v * 2;
            return [v.x, v.y, w.x, w.y].join(',');
          }
        '''),
        $String('4,6,8,12'),
      );
    });

    test('Cascades apply mutations to the same target and return it', () {
      expect(
        run('''
          class Box { int a = 0; int b = 0; }
          String main() {
            final box = Box()
              ..a = 1
              ..b = 2;
            final list = [3, 1, 2]
              ..sort()
              ..add(9);
            return [box.a, box.b, list.join('')].join(',');
          }
        '''),
        $String('1,2,1239'),
      );
    });

    test('Initializer lists run before the constructor body', () {
      expect(
        run('''
          class P {
            final int doubled;
            int tracked = 0;
            P(int v) : doubled = v * 2 {
              tracked = doubled + 1;
            }
          }
          String main() {
            final p = P(21);
            return [p.doubled, p.tracked].join(',');
          }
        '''),
        $String('42,43'),
      );
    });

    test('Factory constructor can return a cached instance', () {
      expect(
        run('''
          class Singleton {
            static Singleton? _instance;
            int hits = 0;
            Singleton._();
            factory Singleton() {
              final inst = _instance ??= Singleton._();
              inst.hits++;
              return inst;
            }
          }
          int main() {
            Singleton();
            Singleton();
            return Singleton().hits;
          }
        '''),
        3,
      );
    });

    test('implements satisfies is-checks and dispatches to implementation', () {
      expect(
        run('''
          abstract class Shape { int area(); }
          class Square implements Shape {
            final int side;
            Square(this.side);
            int area() => side * side;
          }
          String main() {
            final Shape s = Square(4);
            return [s.area(), s is Shape, s is Square].join(',');
          }
        '''),
        $String('16,true,true'),
      );
    });
  });

  group('Enum semantics', () {
    test('values order, index, name and identity equality', () {
      expect(
        run('''
          enum Direction { north, east, south, west }
          String main() {
            final d = Direction.south;
            return [
              d.index,
              d.name,
              Direction.values.length,
              d == Direction.south,
              d == Direction.north,
              Direction.values[1].name,
            ].join(',');
          }
        '''),
        $String('2,south,4,true,false,east'),
      );
    });

    test('switch over enum values', () {
      expect(
        run('''
          enum Signal { red, yellow, green }
          String act(Signal s) {
            switch (s) {
              case Signal.red: return 'stop';
              case Signal.yellow: return 'slow';
              case Signal.green: return 'go';
            }
          }
          String main() => [act(Signal.red), act(Signal.green)].join(',');
        '''),
        $String('stop,go'),
      );
    });
  });

  group('Collection semantics', () {
    test('Lists are aliased references, not copies', () {
      expect(
        run('''
          String main() {
            final a = [1, 2, 3];
            final b = a;
            b[0] = 9;
            b.add(4);
            return [a[0], a.length].join(',');
          }
        '''),
        $String('9,4'),
      );
    });

    test('Iterable chains: map/where/fold/any/every/take/skip', () {
      expect(
        run('''
          String main() {
            final nums = [1, 2, 3, 4, 5, 6];
            return [
              nums.where((n) => n % 2 == 0).map((n) => n * 10).join('-'),
              nums.fold(0, (a, b) => a + b),
              nums.any((n) => n > 5),
              nums.every((n) => n > 0),
              nums.take(2).join(''),
              nums.skip(4).join(''),
            ].join('|');
          }
        '''),
        $String('20-40-60|21|true|true|12|56'),
      );
    });

    test('Map putIfAbsent, update, containsValue and entry iteration', () {
      expect(
        run('''
          String main() {
            final m = {'a': 1, 'b': 2};
            m.putIfAbsent('c', () => 3);
            m.putIfAbsent('a', () => 99);
            m.update('b', (v) => v * 10);
            var acc = '';
            for (final k in m.keys) { acc = acc + '\$k\${m[k]};'; }
            return [acc, m.containsValue(20), m.length].join('|');
          }
        '''),
        $String('a1;b20;c3;|true|3'),
      );
    });

    test('Set deduplicates and preserves membership semantics', () {
      expect(
        run('''
          String main() {
            final s = <int>{1, 2, 2, 3};
            final added = s.add(3);
            final addedNew = s.add(4);
            return [s.length, added, addedNew, s.contains(2), s.contains(9)].join(',');
          }
        '''),
        $String('4,false,true,true,false'),
      );
    });

    test('Spread and collection-if/for compose in a single literal', () {
      expect(
        run('''
          String main() {
            final base = [2, 3];
            final flag = true;
            final list = [1, ...base, if (flag) 4, for (var i = 5; i < 7; i++) i];
            return list.join('');
          }
        '''),
        $String('123456'),
      );
    });

    test('Nested collections: map of lists supports deep mutation', () {
      expect(
        run('''
          String main() {
            final m = <String, List<int>>{'a': [1], 'b': [2, 3]};
            m['a']!.add(10);
            m['b']![0] = 20;
            return [m['a']!.join('-'), m['b']!.join('-')].join(',');
          }
        '''),
        $String('1-10,20-3'),
      );
    });

    test('List.generate and sort with custom comparator', () {
      expect(
        run('''
          String main() {
            final squares = List.generate(4, (i) => i * i);
            final words = ['bb', 'a', 'ccc'];
            words.sort((a, b) => a.length.compareTo(b.length));
            return [squares.join(','), words.join(',')].join('|');
          }
        '''),
        $String('0,1,4,9|a,bb,ccc'),
      );
    });
  });

  group('Record and pattern semantics', () {
    test('Record field access and positional/named mixing', () {
      expect(
        run(r'''
          (int, {String tag}) build() => (42, tag: 'x');
          String main() {
            final r = build();
            return '${r.$1},${r.tag}';
          }
        '''),
        $String('42,x'),
      );
    });

    test('Destructuring declarations for records and lists', () {
      expect(
        run('''
          String main() {
            final (a, b) = (1, 'two');
            final [x, y, z] = [10, 20, 30];
            return [a, b, x + y + z].join(',');
          }
        '''),
        $String('1,two,60'),
      );
    });

    test('if-case with map pattern and guard', () {
      expect(
        run('''
          String main() {
            final data = {'kind': 'circle', 'radius': 5};
            var out = 'none';
            if (data case {'kind': 'circle', 'radius': int r} when r > 3) {
              out = 'big circle \$r';
            }
            return out;
          }
        '''),
        $String('big circle 5'),
      );
    });

    test('switch expression with relational and wildcard patterns', () {
      expect(
        run('''
          String size(int n) => switch (n) {
            < 0 => 'negative',
            0 => 'zero',
            > 0 && < 10 => 'small',
            _ => 'large',
          };
          String main() {
            return [size(-5), size(0), size(3), size(99)].join(',');
          }
        '''),
        $String('negative,zero,small,large'),
      );
    });
  });

  group('Exception semantics', () {
    test('finally runs on the return path and preserves the return value', () {
      expect(
        run('''
          var log = '';
          String f() {
            try {
              log = log + 'try;';
              return 'fromTry';
            } finally {
              log = log + 'finally;';
            }
          }
          String main() {
            final r = f();
            return [r, log].join('|');
          }
        '''),
        $String('fromTry|try;finally;'),
      );
    });

    test('First matching on-clause wins and rethrow escalates', () {
      expect(
        run('''
          String main() {
            var log = '';
            try {
              try {
                throw FormatException('bad');
              } on StateError {
                log = log + 'state;';
              } on FormatException {
                log = log + 'format;';
                rethrow;
              }
            } catch (e) {
              log = log + 'outer;';
            }
            return log;
          }
        '''),
        $String('format;outer;'),
      );
    });

    test('Thrown non-Exception values are caught by untyped catch', () {
      expect(
        run('''
          String main() {
            try {
              throw 'plain string';
            } catch (e) {
              return 'caught: \$e';
            }
          }
        '''),
        $String('caught: plain string'),
      );
    });

    test('finally runs when an exception propagates through', () {
      expect(
        run('''
          var log = '';
          void inner() {
            try {
              throw StateError('x');
            } finally {
              log = log + 'innerFinally;';
            }
          }
          String main() {
            try {
              inner();
            } catch (e) {
              log = log + 'caught;';
            }
            return log;
          }
        '''),
        $String('innerFinally;caught;'),
      );
    });

    test('try/finally without catch whose body completes normally', () {
      expect(
        run('''
          int main() {
            var r = 0;
            try {
              r = 1;
            } finally {
              final a = 5;
              final b = a * 2;
              r = r + b;
            }
            return r;
          }
        '''),
        11,
      );
    });

    test('an exception through a finally does not leak into a later one', () {
      expect(
        run('''
          String main() {
            var log = '';
            try {
              try {
                throw 'A';
              } finally {
                log = log + 'f1;';
              }
            } catch (e) {
              log = log + 'caught;';
            }
            try {
              log = log + 'ok;';
            } finally {
              log = log + 'f2;';
            }
            return log;
          }
        '''),
        $String('f1;caught;ok;f2;'),
      );
    });

    test('try/finally inside a finally with a pending exception', () {
      expect(
        run('''
          String main() {
            var log = '';
            try {
              try {
                throw 'A';
              } finally {
                try {
                  log = log + 'in;';
                } finally {
                  log = log + 'inner;';
                }
                log = log + 'rest;';
              }
            } catch (e) {
              log = log + 'caught \$e;';
            }
            return log;
          }
        '''),
        $String('in;inner;rest;caught A;'),
      );
    });

    test('try/finally inside a finally with a pending return', () {
      expect(
        run('''
          var log = '';
          int f() {
            try {
              return 1;
            } finally {
              try {
                log = log + 'in;';
              } finally {
                log = log + 'inner;';
              }
            }
          }
          String main() {
            final r = f();
            return '\$r|\$log';
          }
        '''),
        $String('1|in;inner;'),
      );
    });

    test('exception thrown from a finally entered normally propagates', () {
      expect(
        run('''
          String main() {
            var log = '';
            try {
              try {
                log = log + 'try;';
              } finally {
                log = log + 'finally;';
                throw 'B';
              }
            } catch (e) {
              log = log + 'caught \$e;';
            }
            return log;
          }
        '''),
        $String('try;finally;caught B;'),
      );
    });

    test('a completed try/finally does not catch later exceptions', () {
      expect(
        run('''
          String main() {
            var log = '';
            try {
              try {
                log = log + 'try;';
              } finally {
                log = log + 'finally;';
              }
              throw 'X';
            } catch (e) {
              log = log + 'caught;';
            }
            return log;
          }
        '''),
        $String('try;finally;caught;'),
      );
    });

    test('returning from a try keeps the caller\'s locals intact', () {
      expect(
        run('''
          int f() {
            try {
              return 1;
            } catch (e) {
              return 2;
            }
          }
          int g() {
            final p = 5;
            try {
              return 1;
            } finally {
              final z = 3;
            }
          }
          int main() {
            final a = 10;
            final b = f();
            final c = g();
            final d = 20;
            return a + b + c + d;
          }
        '''),
        32,
      );
    });

    test('a function with try/finally works after it has thrown', () {
      expect(
        run('''
          var log = '';
          int f(int n) {
            try {
              if (n > 0) return n;
              throw 'negative';
            } finally {
              log = log + 'f;';
            }
          }
          String main() {
            var s = 0;
            try {
              f(-1);
            } catch (e) {
              s = s + 100;
            }
            s = s + f(2);
            s = s + f(3);
            return '\$s|\$log';
          }
        '''),
        $String('105|f;f;f;'),
      );
    });
  });

  group('break and continue across try statements', () {
    test('break out of a try/catch unregisters its catch', () {
      expect(
        run(r'''
          String main() {
            var log = '';
            try {
              for (var i = 0; i < 3; i++) {
                try { if (i == 1) break; log += 'b$i;'; } catch (e) { return 'stale'; }
              }
              throw 'X';
            } catch (e) { log += 'outer;'; }
            return log;
          }
        '''),
        $String('b0;outer;'),
      );
    });

    test('break out of a try/finally runs the finally', () {
      expect(
        run(r'''
          String main() {
            var log = '';
            for (var i = 0; i < 3; i++) {
              try { if (i == 1) break; log += 'b$i;'; } finally { log += 'f$i;'; }
            }
            return log + 'done';
          }
        '''),
        $String('b0;f0;f1;done'),
      );
    });

    test('continue inside a try/finally runs the finally', () {
      expect(
        run(r'''
          String main() {
            var log = '';
            for (var i = 0; i < 3; i++) {
              try { if (i == 1) continue; log += 'b$i;'; } finally { log += 'f$i;'; }
            }
            return log + 'done';
          }
        '''),
        $String('b0;f0;f1;b2;f2;done'),
      );
    });

    test('continue inside a try/catch, then an exception', () {
      expect(
        run(r'''
          String main() {
            var log = '';
            for (var i = 0; i < 4; i++) {
              try { if (i.isOdd) continue; log += 'b$i;'; if (i == 2) throw 'T'; } catch (e) { log += 'c$i;'; }
            }
            return log;
          }
        '''),
        $String('b0;b2;c2;'),
      );
    });

    test('break inside a catch block', () {
      expect(
        run(r'''
          String main() {
            var log = '';
            for (var i = 0; i < 3; i++) {
              try { throw 'E$i'; } catch (e) { log += 'c$e;'; if (i == 1) break; }
            }
            final after = 'after';
            return log + after;
          }
        '''),
        $String('cE0;cE1;after'),
      );
    });

    test('continue inside a catch block runs the finally', () {
      expect(
        run(r'''
          String main() {
            var log = '';
            for (var i = 0; i < 3; i++) {
              try { throw 'E'; } catch (e) { if (i == 1) continue; log += 'c$i;'; } finally { log += 'f$i;'; }
            }
            return log;
          }
        '''),
        $String('c0;f0;f1;c2;f2;'),
      );
    });

    test('break through nested try/finally runs both finally blocks', () {
      expect(
        run(r'''
          String main() {
            var log = '';
            for (var i = 0; i < 3; i++) {
              try {
                final a = 'x';
                try { if (i == 1) break; } finally { log += 'in$i;'; }
                log += a;
              } finally { log += 'out$i;'; }
            }
            final z = 7;
            return log + '|$z';
          }
        '''),
        $String('in0;xout0;in1;out1;|7'),
      );
    });

    test('return in finally overrides a pending break', () {
      expect(
        run(r'''
          String f() {
            for (var i = 0; i < 3; i++) {
              try { break; } finally { return 'fromFinally'; }
            }
            return 'afterLoop';
          }
          String main() => f();
        '''),
        $String('fromFinally'),
      );
    });

    test('break inside finally drops the pending exception', () {
      expect(
        run(r'''
          String main() {
            var log = '';
            for (var i = 0; i < 3; i++) {
              try { throw 'E'; } finally { log += 'f$i;'; break; }
            }
            return log + 'done';
          }
        '''),
        $String('f0;done'),
      );
    });

    test('break out of try/finally keeps locals intact', () {
      expect(
        run(r'''
          int main() {
            var n = 0;
            var sum = 0;
            while (true) {
              final k = n * 2;
              try {
                final j = k + 1;
                if (n == 3) break;
                sum += j;
              } finally {
                n++;
              }
            }
            final tail = 100;
            return sum + tail + n;
          }
        '''),
        113,
      );
    });

    test('continue in try and catch of a for-in loop', () {
      expect(
        run(r'''
          String main() {
            var log = '';
            for (final x in [1, 2, 3, 4]) {
              try {
                if (x == 2) continue;
                if (x == 3) throw 'three';
                log += 'b$x;';
              } catch (e) {
                log += 'c$x;';
                continue;
              } finally {
                log += 'f$x;';
              }
              log += 'tail$x;';
            }
            return log;
          }
        '''),
        $String('b1;f1;tail1;f2;c3;f3;b4;f4;tail4;'),
      );
    });

    test('break out of try/finally in a do-while loop', () {
      expect(
        run(r'''
          String main() {
            var log = '';
            var i = 0;
            do {
              try { if (i == 2) break; log += 'b$i;'; } finally { log += 'f$i;'; }
              i++;
            } while (i < 5);
            return log;
          }
        '''),
        $String('b0;f0;b1;f1;f2;'),
      );
    });

    test('function breaking out of try/finally can be called again', () {
      expect(
        run(r'''
          int f(int n) {
            var s = 0;
            for (var i = 0; i < n; i++) {
              try { if (i == 2) break; s += i; } finally { s += 10; }
            }
            return s;
          }
          int main() {
            final a = 1;
            final b = f(5);
            final c = f(1);
            return a + b + c;
          }
        '''),
        42,
      );
    });

    test('a finally left by break does not catch later exceptions', () {
      expect(
        run(r'''
          String main() {
            var log = '';
            try {
              for (var i = 0; i < 3; i++) {
                try { break; } finally { log += 'f;'; }
              }
              throw 'later';
            } catch (e) { log += 'caught $e;'; }
            return log;
          }
        '''),
        $String('f;caught later;'),
      );
    });

    test('catch sees locals boxed before the throw', () {
      expect(
        run(r'''
          String main() {
            var i = 1; var d = 1.5; var b = true; var s = 'x'; var l = [1, 2]; var m = {'a': 1};
            try { final t = '$i $d $b $s $l $m'; l.add(3); throw t; }
            catch (e) { i = i + 1; d = d * 2; b = !b; s = s + 'y'; l.add(i); m['b'] = i; }
            return '$i $d $b $s $l $m';
          }
        '''),
        $String('2 3.0 false xy [1, 2, 3, 2] {a: 1, b: 2}'),
      );
    });

    test('finally changing outer locals with continue', () {
      expect(
        run(r'''
          String main() {
            var n = 0; var total = 0.0;
            for (var k = 0; k < 4; k++) {
              try { if (k == 2) continue; n = n + k; }
              finally { total = total + n / 2; final msg = 'k=$k n=$n'; if (msg.isEmpty) return 'never'; }
            }
            return '$n $total';
          }
        '''),
        $String('4 3.0'),
      );
    });

    test('break leaves only the inner loop and its try', () {
      expect(
        run(r'''
          String main() {
            var log = '';
            for (var i = 0; i < 3; i++) {
              try {
                for (var j = 0; j < 3; j++) {
                  try { if (j == 1) break; log += '$i$j;'; } finally { log += 'f$i$j;'; }
                }
                if (i == 1) continue;
                log += 'end$i;';
              } finally { log += 'F$i;'; }
            }
            return log;
          }
        '''),
        $String('00;f00;f01;end0;F0;10;f10;f11;F1;20;f20;f21;end2;F2;'),
      );
    });

    test('break and continue in typed catch clauses', () {
      expect(
        run(r'''
          String main() {
            var log = '';
            for (var i = 0; i < 5; i++) {
              try {
                if (i == 1) throw FormatException('f');
                if (i == 2) throw StateError('s');
                if (i == 4) throw ArgumentError('a');
                log += 'ok$i;';
              } on FormatException catch (e) { log += 'fmt;'; continue; }
              on StateError catch (e, st) { log += 'state;'; if (st.toString().isEmpty) break; continue; }
              catch (e) { log += 'other;'; break; }
              finally { log += 'f$i;'; }
              log += 'tail$i;';
            }
            return log;
          }
        '''),
        $String('ok0;f0;tail0;fmt;f1;state;f2;ok3;f3;tail3;other;f4;'),
      );
    });

    test('closures created in a try left by break', () {
      expect(
        run(r'''
          String main() {
            final fns = <String Function()>[];
            for (var i = 0; i < 4; i++) {
              try { final v = i * 10; fns.add(() => 'v$v'); if (i == 2) break; }
              finally { fns.add(() => 'f$i'); }
            }
            return fns.map((f) => f()).join(',');
          }
        '''),
        $String('v0,f0,v10,f1,v20,f2'),
      );
    });

    test('return through nested finally blocks in a loop', () {
      expect(
        run(r'''
          int f() {
            var acc = 0;
            for (var i = 0; i < 10; i++) {
              try { try { if (i == 3) return acc; acc += i; } finally { acc += 100; } }
              finally { acc += 1000; }
            }
            return -1;
          }
          String main() { final a = 5; final r = f(); return '$a $r'; }
        '''),
        $String('5 3303'),
      );
    });

    test('continue from try and catch in a while loop', () {
      expect(
        run(r'''
          int main() {
            var i = 0; var errors = 0; var sum = 0;
            while (i < 10) {
              i++;
              try { if (i % 3 == 0) throw 'skip'; if (i % 2 == 0) continue; sum += i; }
              catch (e) { errors++; continue; }
              finally { sum += 1000; }
              sum += 1;
            }
            return sum + errors * 1000000;
          }
        '''),
        3010016,
      );
    });

    test('catch and finally see numeric locals changed in try', () {
      expect(
        run(r'''
          String main() {
            num x = 1; int y = 2;
            try { x = x + 0.5; y = y * 3; if (x > 1) throw 'boom'; }
            catch (e) { x = x * 2; y = y + 1; }
            finally { y = y + 100; }
            return '$x $y';
          }
        '''),
        $String('3.0 107'),
      );
    });

    test('rethrow out of a loop through finally', () {
      expect(
        run(r'''
          String main() {
            var log = '';
            try {
              for (var i = 0; i < 3; i++) {
                try { if (i == 1) throw 'E$i'; }
                catch (e) { log += 'c$e;'; rethrow; }
                finally { log += 'f$i;'; }
              }
            } catch (e) { log += 'outer$e;'; }
            return log;
          }
        '''),
        $String('f0;cE1;f1;outerE1;'),
      );
    });

    test('break in an else branch inside try/finally', () {
      expect(
        run(r'''
          String main() {
            var log = '';
            for (var i = 0; i < 4; i++) {
              try {
                if (i < 2) { log += 'a$i;'; } else { log += 'b$i;'; break; }
                final t = 't$i;';
                log += t;
              } finally { log += 'f$i;'; }
            }
            final done = 'done';
            return log + done;
          }
        '''),
        $String('a0;t0;f0;a1;t1;f1;b2;f2;done'),
      );
    });
  });

  group('break and continue in branches', () {
    test('break in an else branch', () {
      expect(
        run(r'''
          String main() {
            var log = '';
            for (var i = 0; i < 3; i++) {
              final s = 'v$i';
              if (i < 1) {
                log += 'then;';
              } else {
                log += 'else;';
                break;
              }
              final t = 'tail$i';
              log += t;
            }
            final after = true;
            return '$log|$after';
          }
        '''),
        $String('then;tail0else;|true'),
      );
    });

    test('continue in an else branch', () {
      expect(
        run(r'''
          String main() {
            var log = '';
            for (var i = 0; i < 3; i++) {
              final s = 'v$i';
              if (i != 1) {
                log += 'then$s;';
              } else {
                final u = 'u';
                log += 'else$u;';
                continue;
              }
              final t = 'tail$i;';
              log += t;
            }
            return log;
          }
        '''),
        $String('thenv0;tail0;elseu;thenv2;tail2;'),
      );
    });
  });

  group('Type test semantics', () {
    test('is/is! respect the class hierarchy and num supertypes', () {
      expect(
        run('''
          class Animal {}
          class Dog extends Animal {}
          String main() {
            final Animal a = Dog();
            final Object n = 3;
            return [a is Dog, a is Animal, n is num, n is int, n is double, 'x' is! int].join(',');
          }
        '''),
        $String('true,true,true,true,false,true'),
      );
    });

    test('dynamic values keep their runtime type for is-checks', () {
      expect(
        run('''
          String main() {
            dynamic d = 'text';
            final wasString = d is String;
            d = 42;
            final wasInt = d is int;
            return [wasString, wasInt].join(',');
          }
        '''),
        $String('true,true'),
      );
    });

    test('bare as-List cast (no type args) supports boxing and members', () {
      // Regression: a cast to `List` without type arguments produced a type
      // with empty specifiedTypeArgs, which crashed boxIfNeeded when the
      // value was subsequently boxed (e.g. by string interpolation).
      expect(
        run(r'''
          dynamic make() => [1, 2, 3];
          String main() {
            final l = make() as List;
            return '${l.length}:$l';
          }
        '''),
        $String('3:[1, 2, 3]'),
      );
    });
  });

  group('Async semantics', () {
    test(
      'await preserves sequential ordering across async boundaries',
      () async {
        final result = await run('''
        Future<String> step(String log, String tag) async => log + tag;
        Future<String> main() async {
          var log = 'start;';
          log = await step(log, 'one;');
          log = await step(log, 'two;');
          return log;
        }
      ''');
        expect(result.$reified, 'start;one;two;');
      },
    );

    test('try/catch captures errors thrown after await', () async {
      final result = await run('''
        Future<int> boom() async {
          throw StateError('kaboom');
        }
        Future<String> main() async {
          try {
            await boom();
            return 'no error';
          } catch (e) {
            return 'caught';
          }
        }
      ''');
      expect(result.$reified, 'caught');
    });
  });
}
