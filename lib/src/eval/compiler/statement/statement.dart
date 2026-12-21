import 'package:analyzer/dart/ast/ast.dart';
import 'package:dart_eval/dart_eval_bridge.dart';
import 'package:dart_eval/src/eval/compiler/builtins.dart';
import 'package:dart_eval/src/eval/compiler/context.dart';
import 'package:dart_eval/src/eval/compiler/errors.dart';
import 'package:dart_eval/src/eval/compiler/expression/expression.dart';
import 'package:dart_eval/src/eval/compiler/expression/function.dart';
import 'package:dart_eval/src/eval/compiler/statement/assert.dart';
import 'package:dart_eval/src/eval/compiler/statement/break.dart';
import 'package:dart_eval/src/eval/compiler/statement/continue.dart';
import 'package:dart_eval/src/eval/compiler/statement/do.dart';
import 'package:dart_eval/src/eval/compiler/statement/for.dart';
import 'package:dart_eval/src/eval/compiler/statement/if.dart';
import 'package:dart_eval/src/eval/compiler/statement/pattern_variable_declaration.dart';
import 'package:dart_eval/src/eval/compiler/statement/return.dart';
import 'package:dart_eval/src/eval/compiler/statement/switch.dart';
import 'package:dart_eval/src/eval/compiler/statement/try.dart';
import 'package:dart_eval/src/eval/compiler/statement/variable_declaration.dart';
import 'package:dart_eval/src/eval/compiler/statement/while.dart';
import 'package:dart_eval/src/eval/compiler/type.dart';
import 'package:dart_eval/src/eval/runtime/runtime.dart';

import 'block.dart';

StatementInfo compileStatement(
  Statement s,
  AlwaysReturnType? expectedReturnType,
  CompilerContext ctx, {
  bool skipClassBoxing = false,
}) {
  final previousSourceNode = ctx.currentSourceNode;
  ctx.currentSourceNode = s;
  try {
    return _compileStatement(
      s,
      expectedReturnType,
      ctx,
      skipClassBoxing: skipClassBoxing,
    );
  } finally {
    ctx.currentSourceNode = previousSourceNode;
  }
}

StatementInfo _compileStatement(
  Statement s,
  AlwaysReturnType? expectedReturnType,
  CompilerContext ctx, {
  bool skipClassBoxing = false,
}) {
  try {
    if (s is Block) {
      return compileBlock(
        s,
        expectedReturnType,
        ctx,
        skipClassBoxing: skipClassBoxing,
      );
    } else if (s is VariableDeclarationStatement) {
      return compileVariableDeclarationStatement(s, ctx);
    } else if (s is ExpressionStatement) {
      final V = compileExpressionAndDiscardResult(s.expression, ctx);
      if (V != null && V.type == CoreTypes.never.ref(ctx)) {
        return StatementInfo(-1, willAlwaysThrow: true);
      }
      return StatementInfo(-1);
    } else if (s is ReturnStatement) {
      return compileReturn(
        ctx,
        s,
        expectedReturnType,
        skipClassBoxing: skipClassBoxing,
      );
    } else if (s is ForStatement) {
      return compileForStatement(s, ctx, expectedReturnType);
    } else if (s is WhileStatement) {
      return compileWhileStatement(s, ctx, expectedReturnType);
    } else if (s is DoStatement) {
      return compileDoStatement(s, ctx, expectedReturnType);
    } else if (s is IfStatement) {
      return compileIfStatement(s, ctx, expectedReturnType);
    } else if (s is SwitchStatement) {
      return compileSwitchStatement(s, ctx, expectedReturnType);
    } else if (s is TryStatement) {
      return compileTryStatement(s, ctx, expectedReturnType);
    } else if (s is AssertStatement) {
      return compileAssertStatement(s, ctx, expectedReturnType);
    } else if (s is BreakStatement) {
      return compileBreakStatement(s, ctx);
    } else if (s is ContinueStatement) {
      return compileContinueStatement(s, ctx);
    } else if (s is PatternVariableDeclarationStatement) {
      return compilePatternVariableDeclarationStatement(s, ctx);
    } else if (s is FunctionDeclarationStatement) {
      final decl = s.functionDeclaration;
      final name = decl.name.lexeme;
      // Register the name on a reserved slot before compiling the body so
      // the function can call itself recursively; the closure captures it
      // like any outer local, and the slot is filled below before any call
      // can occur at runtime.
      final reserved = ctx.setLocal(
        name,
        BuiltinValue()
            .push(ctx)
            .boxIfNeeded(ctx)
            .copyWith(type: CoreTypes.function.ref(ctx).copyWith(boxed: true)),
      );
      final variable = compileFunctionExpression(decl.functionExpression, ctx);
      ctx.pushOp(
        CopyValue.make(reserved.scopeFrameOffset, variable.scopeFrameOffset),
        CopyValue.LEN,
      );
      final fnVar = variable.copyWith(
        scopeFrameOffset: reserved.scopeFrameOffset,
        methodReturnType: _localFunctionReturnType(ctx, decl),
      );
      fnVar.name = name;
      ctx.setLocal(name, fnVar);
      return StatementInfo(-1);
    }
  } on Error {
    print('Failed to compile a statement "$s"');
    rethrow;
  }
  throw CompileError('Unknown statement type ${s.runtimeType}');
}

class StatementInfo {
  StatementInfo(
    this.position, {
    this.willAlwaysReturn = false,
    this.willAlwaysThrow = false,
  });

  final int position;
  final bool willAlwaysReturn;
  final bool willAlwaysThrow;

  StatementInfo operator |(StatementInfo other) {
    return StatementInfo(
      position,
      willAlwaysReturn: willAlwaysReturn && other.willAlwaysReturn,
      willAlwaysThrow: willAlwaysThrow && other.willAlwaysThrow,
    );
  }

  StatementInfo copyWith({
    int? position,
    bool? willAlwaysReturn,
    bool? willAlwaysThrow,
  }) {
    return StatementInfo(
      position ?? this.position,
      willAlwaysReturn: willAlwaysReturn ?? this.willAlwaysReturn,
      willAlwaysThrow: willAlwaysThrow ?? this.willAlwaysThrow,
    );
  }
}

/// The declared return type of a local function, so a call is typed by it
/// (`bool isSet(v) => ...; !isSet(x)`). Null keeps `dynamic`: no annotation,
/// `void`, or a type built from the function's own type parameters. The body
/// still returns a boxed value, as every closure does.
ReturnType? _localFunctionReturnType(
  CompilerContext ctx,
  FunctionDeclaration decl,
) {
  final annotation = decl.returnType;
  if (annotation == null || decl.functionExpression.typeParameters != null) {
    return null;
  }
  if (annotation is NamedType && annotation.name.lexeme == 'void') {
    return null;
  }
  try {
    final type = TypeRef.fromAnnotation(ctx, ctx.library, annotation);
    return AlwaysReturnType(type, type.nullable);
  } on CompileError {
    return null;
  }
}
