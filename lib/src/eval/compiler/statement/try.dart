import 'package:analyzer/dart/ast/ast.dart';
import 'package:dart_eval/src/eval/compiler/context.dart';
import 'package:dart_eval/src/eval/compiler/macros/branch.dart';
import 'package:dart_eval/src/eval/compiler/model/label.dart';
import 'package:dart_eval/src/eval/compiler/statement/block.dart';
import 'package:dart_eval/src/eval/compiler/statement/statement.dart';
import 'package:dart_eval/src/eval/compiler/type.dart';
import 'package:dart_eval/src/eval/runtime/runtime.dart';
import 'package:dart_eval/src/eval/shared/types.dart';

import '../variable.dart';

StatementInfo compileTryStatement(
  TryStatement s,
  CompilerContext ctx,
  AlwaysReturnType? expectedReturnType,
) {
  int jumpOver = -1;
  if (s.finallyBlock != null) {
    // The finally block is compiled first; PushFinally runs the try and catch
    // blocks below as a pseudo-call that returns (or throws) into it.
    final loc = ctx.pushOp(PushFinally.make(-1), PushFinally.LEN);
    ctx.beginAllocScope();
    ctx.pushOp(EnterFinally.make(), EnterFinally.LEN);
    final completion = Variable.alloc(
      ctx,
      CoreTypes.dynamic.ref(ctx),
      boxed: false,
    );
    final bodyInfo = compileBlock(s.finallyBlock!, expectedReturnType, ctx);
    if (!bodyInfo.willAlwaysReturn && !bodyInfo.willAlwaysThrow) {
      // Resume the pending return or exception of the try/catch block, if any
      ctx.pushOp(
        ExitFinally.make(completion.scopeFrameOffset),
        ExitFinally.LEN,
      );
    }
    ctx.endAllocScope(popValues: true);
    jumpOver = ctx.pushOp(JumpConstant.make(-1), JumpConstant.LEN);
    ctx.rewriteOp(loc, PushFinally.make(ctx.out.length), 0);
  }

  final hasCatch = s.catchClauses.isNotEmpty;
  final tryOp = hasCatch ? ctx.pushOp(Try.make(-1), Try.LEN) : -1;

  final initialState = ctx.saveState();

  ctx.beginAllocScope();
  ctx.labels.add(SimpleCompilerLabel());
  final bodyInfo = compileBlock(s.body, expectedReturnType, ctx);
  ctx.labels.removeLast();
  ctx.endAllocScope();

  ctx.resolveBranchStateDiscontinuity(initialState);

  if (hasCatch) {
    ctx.pushOp(PopCatch.make(), PopCatch.LEN);
  }

  if (s.finallyBlock == null) {
    jumpOver = ctx.pushOp(JumpConstant.make(-1), JumpConstant.LEN);
  } else {
    ctx.pushOp(Return.make(-3), JumpConstant.LEN);
  }

  if (hasCatch) {
    ctx.rewriteOp(tryOp, Try.make(ctx.out.length), 0);
  }

  var catchInfo = StatementInfo(-1);
  if (s.catchClauses.isNotEmpty) {
    final state = ctx.saveState();
    ctx.beginAllocScope();
    ctx.pushOp(PushReturnValue.make(), PushReturnValue.LEN);
    final v = Variable.alloc(ctx, CoreTypes.dynamic.ref(ctx), boxed: true);
    Variable? stackTraceVar;
    if (s.catchClauses.any((c) => c.stackTraceParameter != null)) {
      ctx.pushOp(PushCaughtStackTrace.make(), PushCaughtStackTrace.LEN);
      stackTraceVar = Variable.alloc(
        ctx,
        CoreTypes.stackTrace.ref(ctx),
        boxed: true,
      );
    }
    ctx.caughtExceptions.add(v);
    catchInfo = _compileCatchClause(
      ctx,
      s.catchClauses,
      0,
      v,
      stackTraceVar,
      expectedReturnType,
    );
    ctx.caughtExceptions.removeLast();
    ctx.endAllocScope();
    ctx.resolveBranchStateDiscontinuity(state);
    if (s.finallyBlock != null) {
      ctx.pushOp(Return.make(-3), Return.LEN);
    }
  }

  final catchJumpOver = s.catchClauses.isNotEmpty && s.finallyBlock == null
      ? ctx.pushOp(JumpConstant.make(-1), JumpConstant.LEN)
      : -1;

  ctx.rewriteOp(jumpOver, JumpConstant.make(ctx.out.length), 0);
  if (catchJumpOver != -1) {
    ctx.rewriteOp(catchJumpOver, JumpConstant.make(ctx.out.length), 0);
  }

  return bodyInfo | catchInfo.copyWith(willAlwaysThrow: false);
}

// Catch clauses are compiled into a single effective catch clause
// with a series of branches to check types for 'on' clauses.
StatementInfo _compileCatchClause(
  CompilerContext ctx,
  List<CatchClause> clauses,
  int index,
  Variable exceptionVar,
  Variable? stackTraceVar,
  AlwaysReturnType? expectedReturnType,
) {
  final catchClause = clauses[index];
  final exceptionType = catchClause.exceptionType;

  void bindStackTrace() {
    final stackTraceParameter = catchClause.stackTraceParameter;
    if (stackTraceParameter != null) {
      ctx.setLocal(stackTraceParameter.name.lexeme, stackTraceVar!);
    }
  }

  if (exceptionType == null) {
    ctx.setLocal(catchClause.exceptionParameter!.name.lexeme, exceptionVar);
    bindStackTrace();
    return compileBlock(catchClause.body, expectedReturnType, ctx);
  }
  final slot = TypeRef.fromAnnotation(ctx, ctx.library, exceptionType);
  return macroBranch(
    ctx,
    expectedReturnType,
    condition: (ctx) {
      ctx.pushOp(
        IsType.make(
          exceptionVar.scopeFrameOffset,
          ctx.typeRefIndexMap[slot]!,
          false,
        ),
        IsType.length,
      );
      return Variable.alloc(ctx, CoreTypes.bool.ref(ctx), boxed: false);
    },
    thenBranch: (ctx, expectedReturnType) {
      if (catchClause.exceptionParameter != null) {
        ctx.setLocal(
          catchClause.exceptionParameter!.name.lexeme,
          exceptionVar.copyWith(type: slot),
        );
      }
      bindStackTrace();
      return compileBlock(catchClause.body, expectedReturnType, ctx);
    },
    elseBranch: clauses.length <= index + 1
        ? null
        : (ctx, expectedReturnType) {
            return _compileCatchClause(
              ctx,
              clauses,
              index + 1,
              exceptionVar,
              stackTraceVar,
              expectedReturnType,
            );
          },
    source: catchClause,
  );
}

///
