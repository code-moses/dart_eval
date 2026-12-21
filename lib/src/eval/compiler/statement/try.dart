import 'dart:math' as math;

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
  final hasFinally = s.finallyBlock != null;

  // Box state of the locals when the try statement starts, which the try
  // block starts in and which the catch and finally blocks are compiled for
  final entryState = ctx.saveState();

  // Box state at the end of the finally block, which code after the try
  // statement continues in
  ContextSaveState? finallyExitState;

  if (hasFinally) {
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
    // Entered from a return, throw, break or continue anywhere in the try and
    // catch blocks, where the locals may be in any box state
    _ensureBoxStates(ctx, entryState);
    // A break/continue out of the finally block drops the pending completion
    ctx.labels.add(SimpleCompilerLabel());
    final bodyInfo = compileBlock(s.finallyBlock!, expectedReturnType, ctx);
    ctx.labels.removeLast();
    if (!bodyInfo.willAlwaysReturn && !bodyInfo.willAlwaysThrow) {
      // Resume the pending return or exception of the try/catch block, if any
      ctx.pushOp(
        ExitFinally.make(completion.scopeFrameOffset),
        ExitFinally.LEN,
      );
    }
    ctx.endAllocScope(popValues: true);
    finallyExitState = ctx.saveState();
    jumpOver = ctx.pushOp(JumpConstant.make(-1), JumpConstant.LEN);
    ctx.rewriteOp(loc, PushFinally.make(ctx.out.length), 0);
    // The try block, compiled after the finally block, runs before it
    ctx.restoreBoxingState(entryState);
  }

  final hasCatch = s.catchClauses.isNotEmpty;
  final tryOp = hasCatch ? ctx.pushOp(Try.make(-1), Try.LEN) : -1;

  final initialState = entryState;

  // Leaves the try or catch block for a break/continue: with a finally block,
  // run it before jumping on (see [LeaveTry]), in the boxing state the
  // finally block and the code after the try statement expect.
  void leaveTry(CompilerContext ctx) {
    if (hasFinally) {
      ctx.resolveBranchStateDiscontinuity(initialState);
      final at = ctx.out.length;
      ctx.pushOp(LeaveTry.make(at + 1), LeaveTry.LEN);
      // The jump continues once the finally block ran
      ctx.restoreBoxingState(finallyExitState!);
    }
  }

  ctx.beginAllocScope();
  ctx.labels.add(
    CompilerLabel(LabelType.block, -1, (ctx) {
      ctx.endAllocScopeQuiet();
      if (hasCatch) {
        ctx.pushOp(PopCatch.make(), PopCatch.LEN);
      }
      leaveTry(ctx);
      return -1;
    }),
  );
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
    // Entered from anywhere in the try block, where the locals may be in any
    // box state
    _ensureBoxStates(ctx, initialState);
    ctx.caughtExceptions.add(v);
    ctx.labels.add(
      CompilerLabel(LabelType.block, -1, (ctx) {
        ctx.endAllocScopeQuiet();
        leaveTry(ctx);
        return -1;
      }),
    );
    catchInfo = _compileCatchClause(
      ctx,
      s.catchClauses,
      0,
      v,
      stackTraceVar,
      expectedReturnType,
    );
    ctx.labels.removeLast();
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

  // Every path out of a try statement with a finally block goes through it
  if (finallyExitState != null) {
    ctx.restoreBoxingState(finallyExitState);
  }

  return bodyInfo | catchInfo.copyWith(willAlwaysThrow: false);
}

/// Emit ops bringing the locals of the current frame into the box state of
/// [state], whatever state they are in at runtime.
void _ensureBoxStates(CompilerContext ctx, ContextSaveState state) {
  // Locals before the innermost closure or closed scope live in other frames
  final firstFrame = math.max(0, state.scopeDoesClose.lastIndexOf(true));
  for (var i = firstFrame; i < state.locals.length; i++) {
    for (final local in state.locals[i].values) {
      final kind = _boxKind(ctx, local);
      if (kind == null || local.scopeFrameOffset < 0) {
        continue;
      }
      ctx.pushOp(
        EnsureBoxState.make(local.scopeFrameOffset, local.boxed, kind),
        EnsureBoxState.LEN,
      );
    }
  }
}

/// The [EnsureBoxState] kind for a local, or null if its representation
/// never changes (it is always boxed) or cannot be restored at runtime.
int? _boxKind(CompilerContext ctx, Variable local) {
  final type = local.type;
  if (type == CoreTypes.int.ref(ctx)) return EnsureBoxState.kindInt;
  if (type == CoreTypes.double.ref(ctx)) return EnsureBoxState.kindDouble;
  if (type == CoreTypes.num.ref(ctx)) return EnsureBoxState.kindNum;
  if (type == CoreTypes.bool.ref(ctx)) return EnsureBoxState.kindBool;
  if (type == CoreTypes.string.ref(ctx)) return EnsureBoxState.kindString;
  if (type == CoreTypes.list.ref(ctx)) {
    // Boxing a list with unboxed elements also boxes the elements, which
    // needs a copy; such lists are left alone.
    if (type.specifiedTypeArgs.isNotEmpty && !type.specifiedTypeArgs[0].boxed) {
      return null;
    }
    return EnsureBoxState.kindList;
  }
  if (type == CoreTypes.map.ref(ctx)) return EnsureBoxState.kindMap;
  if (type == CoreTypes.set.ref(ctx)) return EnsureBoxState.kindSet;
  return null;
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
