import 'package:dart_eval/dart_eval.dart';
import 'package:dart_eval/dart_eval_bridge.dart';
import 'package:test/test.dart';

/// Returns a host value wrapped by [Runtime.wrap] with `recursive: true`, as
/// plugins do to hand JSON-like host data to scripts.
class _HostDataPlugin implements EvalPlugin {
  static const library = 'package:host_data/host.dart';

  @override
  String get identifier => 'host_data';

  @override
  void configureForCompile(BridgeDeclarationRegistry registry) {
    registry.defineBridgeTopLevelFunction(
      const BridgeFunctionDeclaration(
        library,
        'host',
        BridgeFunctionDef(
          returns: BridgeTypeAnnotation(
            BridgeTypeRef(CoreTypes.dynamic),
            nullable: true,
          ),
        ),
      ),
    );
  }

  @override
  void configureForRuntime(Runtime runtime) {
    runtime.registerBridgeFuncRegisters(
      library,
      'host',
      (runtime, r, s, c) => runtime.wrap({
        'map': {'a': 1},
        'list': [1, 2],
      }, recursive: true),
    );
  }
}

Object? _run(String body) {
  final plugin = _HostDataPlugin();
  final compiler = Compiler();
  plugin.configureForCompile(compiler);
  final program = compiler.compile({
    'example': {
      'main.dart':
          "import 'package:host_data/host.dart';\n"
          'dynamic main() { $body }',
    },
  });
  final runtime = Runtime.ofProgram(program)..addPlugin(plugin);
  return runtime.executeLib('package:example/main.dart', 'main');
}

void main() {
  group('Recursively wrapped host collections', () {
    test('accept null map values', () {
      expect(_run("final m = host()['map'] as Map; m['b'] = null; return m;"), {
        'a': 1,
        'b': null,
      });
      expect(_run("final m = host()['map'] as Map; m['a'] = null; return m;"), {
        'a': null,
      });
      expect(
        _run(
          "final m = host()['map'] as Map; m.addAll({'c': null}); return m;",
        ),
        {'a': 1, 'c': null},
      );
      expect(
        _run(
          "final m = host()['map'] as Map; "
          "m.putIfAbsent('d', () => null); return m;",
        ),
        {'a': 1, 'd': null},
      );
    });

    test('accept null list elements', () {
      expect(_run("final l = host()['list'] as List; l[0] = null; return l;"), [
        null,
        2,
      ]);
      expect(_run("final l = host()['list'] as List; l.add(null); return l;"), [
        1,
        2,
        null,
      ]);
    });

    test('accept null values in the outermost map', () {
      expect(
        _run("final h = host() as Map; h['x'] = null; return h['x'];"),
        isNull,
      );
    });
  });
}
