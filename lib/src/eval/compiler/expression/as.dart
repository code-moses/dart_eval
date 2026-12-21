import 'package:analyzer/dart/ast/ast.dart';
import 'package:control_flow_graph/control_flow_graph.dart' show Assign;
import 'package:dart_eval/src/eval/compiler/builtins.dart';
import 'package:dart_eval/src/eval/compiler/invocation/resolver.dart';
import 'package:dart_eval/dart_eval_bridge.dart';
import 'package:dart_eval/src/eval/compiler/context.dart';
import 'package:dart_eval/src/eval/compiler/expression/expression.dart';
import 'package:dart_eval/src/eval/compiler/helpers/promotion.dart';
import 'package:dart_eval/src/eval/compiler/helpers/return.dart';
import 'package:dart_eval/src/eval/compiler/type.dart';
import 'package:dart_eval/src/eval/compiler/variable.dart';
import 'package:dart_eval/src/eval/compiler/variable/binding.dart'
    show SsaStorage;
import 'package:dart_eval/src/eval/shared/types.dart';
import 'package:dart_eval/src/eval/compiler/macros/branch.dart';
import 'package:dart_eval/src/eval/compiler/statement/statement.dart';
import 'package:dart_eval/src/eval/ir/memory.dart';
import 'package:dart_eval/src/eval/ir/logic.dart' as logic;
import '../values/value_rep.dart';
import '../helpers/type_check.dart';

Variable compileAsExpression(AsExpression e, CompilerContext ctx) {
  var V = compileExpression(e.expression, ctx);
  final slot = TypeRef.fromAnnotation(ctx, ctx.library, e.type);
  final runtimeType = V.type.erasedExtensionType;
  final runtimeSlot = slot.erasedExtensionType;

  /// If the type is the slot, we can just return
  if (V.type == slot) {
    return V;
  }

  // Special case: if casting null to a nullable type, allow it
  if (V.type.isSpec(CoreTypes.nullType) && slot.nullable) {
    final result = V.withType(slot);
    if (result.binding?.writeCaptured != true) {
      result.binding?.rebind(result);
    }
    return result;
  }

  if (ctx.softNumericCasts) {
    final converted = _softNumericCast(ctx, V, slot, e);
    if (converted != null) return converted;
  }
  if (ctx.softNullableCasts &&
      slot.nullable &&
      !V.type.isAssignableTo(ctx, slot, forceAllowDynamic: false)) {
    return _softNullableCast(ctx, V.boxIfNeeded(ctx), slot, e);
  }

  V = V.boxIfNeeded(ctx);
  // `x as T` promotes x's flow type to T only when T refines x's current
  // type — casting to a wider or unrelated type (dynamic, Object) leaves
  // the variable's type unchanged. The operand must be a local/`this`
  // itself — `(o..f()) as T` evaluates to `o`'s bound variable but must
  // never rebind `o`.
  Expression operand = e.expression;
  while (operand is ParenthesizedExpression) {
    operand = operand.expression;
  }
  final promotesLocal =
      operand is SimpleIdentifier ||
      operand is ThisExpression && thisPromotionEnabled(ctx, e);
  final localBinding = switch (operand) {
    SimpleIdentifier(:final name) => ctx.lookupBinding(name),
    ThisExpression() => ctx.lookupBinding('#this'),
    _ => null,
  };
  final promotes = canPromoteTo(ctx, slot, V.type, e);
  // A cast whose operand can never be `slot` throws unconditionally. Only
  // the leaf-`Null` cases are provable: a statically-`Null` operand against
  // a type `Null` isn't assignable to, or `as Null` on a provably
  // non-nullable operand. The assert still runs (it produces the TypeError);
  // the code after it is compiled but unreachable.
  final guaranteedThrow =
      runtimeSlot.isSpec(CoreTypes.never) ||
      ctx.soundFlowAnalysis(e) &&
          (runtimeType.isSpec(CoreTypes.nullType)
              ? !CoreTypes.nullType.ref(ctx).isAssignableTo(ctx, runtimeSlot)
              : runtimeSlot.isSpec(CoreTypes.nullType) &&
                    !runtimeType.hasNullableRepresentation);
  Variable update(Variable v, TypeRef type) {
    final result = v.withType(type);
    if (promotes && promotesLocal) {
      localBinding?.typesOfInterest.add(type);
      localBinding?.typesOfInterest.add(type.withNullable(false));
      // A write-captured local can be clobbered by a closure at any
      // time — `x as T` can't promote it.
      if (localBinding != null && !localBinding.writeCaptured) {
        // Cell and handler slots retain their physical bank after a cast.
        // The cast result can be unboxed without changing storage reads.
        localBinding.rebind(
          localBinding.storage is SsaStorage
              ? result
              : localBinding.current.withType(type),
        );
        localBinding.promote(type);
      }
    }
    // An unpromoted cast is an expression value, not the local's current
    // value. Boxing it must retain the cast type instead of reading the local.
    final binding = result.binding;
    if (binding != null && !identical(binding.current, result)) {
      result.binding = null;
    }
    return result;
  }

  if (slot.nullable) {
    macroBranch(
      ctx,
      null,
      condition: (ctx) {
        final isNull = Variable.ssa(
          ctx,
          IsNull(ctx.svar('cast_null'), V.ssa),
          CoreTypes.bool.ref(ctx),
          rep: ValueRep.bool,
        );
        return Variable.ssa(
          ctx,
          logic.LogicalNot(ctx.svar('cast_nonnull'), isNull.ssa),
          isNull.type,
        );
      },
      thenBranch: (ctx, _) {
        compileTypeAssertion(ctx, V, slot, source: e);
        return StatementInfo();
      },
    );
  } else {
    compileTypeAssertion(ctx, V, slot, source: e);
    if (guaranteedThrow) markNeverTerminates(ctx);
  }
  V = update(V, slot);

  // `c._f as T` also records a member promotion on `c`'s binding —
  // later `c._f` reads then see the narrowed type.
  if (promotes) {
    final memberSlot = promotableMemberSlot(ctx, e.expression);
    if (memberSlot != null && memberSlot.member != null) {
      promoteMember(
        ctx,
        memberSlot.local,
        memberSlot.viaSuper ? 'super:${memberSlot.member}' : memberSlot.member!,
        slot,
      );
    }
  }

  // If the type changes between num and int/double, unbox/box
  if (slot.isSpec(CoreTypes.num)) {
    V = V.boxIfNeeded(ctx);
  } else if (!slot.nullable &&
      (slot.isSpec(CoreTypes.int) || slot.isSpec(CoreTypes.double))) {
    V = V.unboxIfNeeded(ctx);
  }

  // For all other types, just inform the compiler
  // (todo) Mixins may need different behavior
  V = update(V, slot);

  return V;
}

/// `x as T?` with [CompilerContext.softNullableCasts]: a value that isn't a
/// `T?` yields null instead of throwing. The operand is never promoted, since
/// the result can differ from it.
Variable _softNullableCast(
  CompilerContext ctx,
  Variable value,
  TypeRef slot,
  AsExpression e,
) {
  final output = ctx.svar('soft_cast');
  macroBranch(
    ctx,
    null,
    condition: (ctx) => compileTypeTest(ctx, value, slot, source: e),
    thenBranch: (ctx, _) {
      ctx.pushOp(Assign(output, value.boxIntoFreshSlot(ctx).ssa));
      return StatementInfo();
    },
    elseBranch: (ctx, _) {
      ctx.pushOp(Assign(output, BuiltinValue().push(ctx).ssa));
      return StatementInfo();
    },
    source: e,
  );
  return Variable.of(ctx, output, slot, rep: ValueRep.boxed);
}

/// `x as int` and `x as double` with [CompilerContext.softNumericCasts]: a
/// num converts with `toInt()` or `toDouble()` instead of throwing. Returns
/// null when the cast needs no conversion. The operand is never promoted,
/// since the result can differ from it.
Variable? _softNumericCast(
  CompilerContext ctx,
  Variable value,
  TypeRef slot,
  AsExpression e,
) {
  final target = slot.erasedExtensionType.withNullable(false);
  final toInt = target.isSpec(CoreTypes.int);
  if (!toInt && !target.isSpec(CoreTypes.double)) return null;
  final source = value.type.erasedExtensionType;
  if (source.isAssignableTo(ctx, target, forceAllowDynamic: false)) {
    return null;
  }
  final method = toInt ? 'toInt' : 'toDouble';
  final num = CoreTypes.num.ref(ctx);
  if (source.isAssignableTo(ctx, num, forceAllowDynamic: false)) {
    return CallResolver(ctx).invokeOperator(value, method, const []).result;
  }
  value = value.boxIfNeeded(ctx);
  final output = ctx.svar('soft_numeric_cast');
  macroBranch(
    ctx,
    null,
    condition: (ctx) => compileTypeTest(ctx, value, num, source: e),
    thenBranch: (ctx, _) {
      // Detached from the operand's binding, so the call doesn't read the
      // local's declared type back through it.
      final asNum = value.withType(num)..binding = null;
      final converted = CallResolver(
        ctx,
      ).invokeOperator(asNum, method, const []).result;
      ctx.pushOp(Assign(output, converted.boxIntoFreshSlot(ctx).ssa));
      return StatementInfo();
    },
    elseBranch: (ctx, _) {
      // Not a num: null where the target allows it, otherwise a TypeError.
      if (slot.nullable && ctx.softNullableCasts) {
        ctx.pushOp(Assign(output, BuiltinValue().push(ctx).ssa));
        return StatementInfo();
      }
      if (slot.nullable) {
        macroBranch(
          ctx,
          null,
          condition: (ctx) => Variable.ssa(
            ctx,
            IsNull(ctx.svar('cast_null'), value.ssa),
            CoreTypes.bool.ref(ctx),
            rep: ValueRep.bool,
          ),
          thenBranch: (ctx, _) => StatementInfo(),
          elseBranch: (ctx, _) {
            compileTypeAssertion(ctx, value, slot, source: e);
            return StatementInfo();
          },
        );
      } else {
        compileTypeAssertion(ctx, value, slot, source: e);
      }
      ctx.pushOp(Assign(output, value.ssa));
      return StatementInfo();
    },
    source: e,
  );
  return Variable.of(ctx, output, slot, rep: ValueRep.boxed);
}
