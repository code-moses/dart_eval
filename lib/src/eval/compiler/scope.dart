import 'package:analyzer/dart/ast/ast.dart';
import 'package:dart_eval/dart_eval_bridge.dart';
import 'package:dart_eval/src/eval/compiler/type.dart';
import 'package:dart_eval/src/eval/compiler/variable.dart';

import 'package:dart_eval/src/eval/runtime/runtime.dart';
import 'context.dart';

int beginMethod(
  CompilerContext ctx,
  AstNode scopeHost,
  int offset,
  String name,
) {
  final position = ctx.out.length;
  ctx.currentSourceNode = scopeHost;
  var op = PushScope.make(ctx.library, offset, name);
  ctx.pushOp(op, PushScope.len(op));
  return position;
}

void setupAsyncFunction(CompilerContext ctx) {
  ctx.pushOp(
    InvokeExternal.make(
      ctx.bridgeStaticFunctionIndices[ctx
          .libraryMap['dart:async']!]!['Completer.']!,
    ),
    InvokeExternal.LEN,
  );
  ctx.pushOp(PushReturnValue.make(), PushReturnValue.LEN);
  ctx.setLocal(
    '#completer',
    Variable.alloc(ctx, AsyncTypes.completer.ref(ctx), boxed: true),
  );
  ctx.nearestAsyncFrame = ctx.locals.length - 1;
}
