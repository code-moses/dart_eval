import 'package:dart_eval/dart_eval.dart';
import 'package:dart_eval/dart_eval_bridge.dart';
import 'package:dart_eval/stdlib/core.dart';
import 'package:test/test.dart';

/// Bridges declared to return a nullable `Future<int>?`. Results of an async
/// entrypoint arrive boxed.
class _NullableFuturePlugin implements EvalPlugin {
  static const library = 'package:nullable_future/host.dart';

  @override
  String get identifier => 'nullable_future';

  @override
  void configureForCompile(BridgeDeclarationRegistry registry) {
    for (final name in ['future', 'absent']) {
      registry.defineBridgeTopLevelFunction(
        BridgeFunctionDeclaration(
          library,
          name,
          const BridgeFunctionDef(
            returns: BridgeTypeAnnotation(
              BridgeTypeRef(CoreTypes.future, [
                BridgeTypeAnnotation(BridgeTypeRef(CoreTypes.int)),
              ]),
              nullable: true,
            ),
          ),
        ),
      );
    }
  }

  @override
  void configureForRuntime(Runtime runtime) {
    runtime.registerBridgeFuncRegisters(
      library,
      'future',
      (runtime, r, s, c) => $Future.wrap(Future.value($int(42))),
    );
    runtime.registerBridgeFuncRegisters(
      library,
      'absent',
      (runtime, r, s, c) => null,
    );
  }
}

Future<Object?> _run(String body) {
  final plugin = _NullableFuturePlugin();
  final compiler = Compiler();
  plugin.configureForCompile(compiler);
  final program = compiler.compile({
    'example': {
      'main.dart':
          "import 'package:nullable_future/host.dart';\n"
          'Future<dynamic> main() async { $body }',
    },
  });
  final runtime = Runtime.ofProgram(program)..addPlugin(plugin);
  return runtime.executeLib('package:example/main.dart', 'main') as Future;
}

void main() {
  group('await on a bridge declared to return Future<T>?', () {
    test('awaits the returned future', () async {
      expect(await _run('final v = await future(); return v;'), $int(42));
      expect(await _run('return (await future())! + 1;'), $int(43));
    });

    test('evaluates to null when no future is returned', () async {
      expect(await _run('return await absent();'), isNull);
    });

    test('keeps the future when it is not awaited', () async {
      expect(
        await _run('final f = future(); return f is Future<int>;'),
        $bool(true),
      );
    });
  });
}
