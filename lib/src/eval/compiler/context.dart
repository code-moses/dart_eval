// ignore_for_file: body_might_complete_normally_nullable
import 'dart:math' as math;
import 'package:analyzer/dart/ast/ast.dart';
import 'package:dart_eval/dart_eval_bridge.dart';
import 'package:dart_eval/src/eval/compiler/builtins.dart';
import 'package:dart_eval/src/eval/compiler/constant_pool.dart';
import 'package:dart_eval/src/eval/compiler/model/label.dart';
import 'package:dart_eval/src/eval/compiler/model/override_spec.dart';
import 'package:dart_eval/src/eval/compiler/optimizer/prescan.dart';
import 'package:dart_eval/src/eval/compiler/reference.dart';
import 'package:dart_eval/src/eval/compiler/source.dart';
import 'package:dart_eval/src/eval/compiler/source_map_builder.dart';
import 'package:dart_eval/src/eval/compiler/type.dart';
import 'package:dart_eval/src/eval/compiler/util.dart';
import 'package:dart_eval/src/eval/compiler/variable.dart';
import 'package:dart_eval/src/eval/bridge/declaration.dart';
import 'package:dart_eval/src/eval/runtime/ops/all_ops.dart';
import 'package:dart_eval/src/eval/runtime/runtime.dart';
import 'package:dart_eval/src/eval/runtime/type.dart';

import 'offset_tracker.dart';

abstract class AbstractScopeContext {
  int get scopeFrameOffset;

  set scopeFrameOffset(int s);

  List<Map<String, Variable>> get locals;

  List<int> get allocNest;

  set allocNest(List<int> a);

  int pushOp(EvcOp op, int length) {
    return 0;
  }
}

mixin ScopeContext on Object implements AbstractScopeContext {
  @override
  int scopeFrameOffset = 0;
  @override
  List<Map<String, Variable>> locals = [];
  @override
  List<int> allocNest = [0];

  void beginAllocScope({
    int existingAllocLen = 0,
    bool requireNonlinearAccess = false,
  }) {
    allocNest.add(existingAllocLen);
    locals.add({});
  }

  int peekAllocPops({int popAdjust = 0}) {
    return allocNest.last;
  }

  int endAllocScope({bool popValues = true, int popAdjust = 0}) {
    locals.removeLast();
    final nestCount = allocNest.removeLast();
    if (popValues) {
      popN(nestCount + popAdjust);
    }
    scopeFrameOffset -= nestCount;
    return nestCount;
  }

  int endAllocScopeQuiet({bool popValues = true, int popAdjust = 0}) {
    final nestCount = allocNest.removeLast();
    if (popValues) {
      popN(nestCount + popAdjust);
    }
    return nestCount;
  }

  void popN(int pops) {
    if (pops == 0) {
      return;
    }
    // Pop encodes its amount as a uint8, so chunk larger pop counts
    var remaining = pops;
    while (remaining > 255) {
      pushOp(Pop.make(255), Pop.LEN);
      remaining -= 255;
    }
    pushOp(Pop.make(remaining), Pop.LEN);
  }

  void resetStack({int position = 0}) {
    allocNest = [position];
    scopeFrameOffset = position;
  }

  Variable setLocal(String name, Variable v, {int? frame}) {
    if (frame != null) {
      return locals[frame][name] = v
        ..name = name
        ..frameIndex = frame;
    }

    return locals.last[name] = v
      ..name = name
      ..frameIndex = locals.length - 1;
  }

  Variable? lookupLocal(String name) {
    for (var i = locals.length - 1; i >= 0; i--) {
      if (locals[i].containsKey(name)) {
        return locals[i][name]!
          ..name = name
          ..frameIndex = i;
      }
    }
  }

  void resolveNonlinearity([int depth = 1]) {
    for (var i = 0; i < depth; i++) {
      <String, Variable>{...(locals[locals.length - depth])}.forEach((
        key,
        value,
      ) {
        locals[locals.length - depth][key] = value.unboxIfNeeded(this);
      });
    }
  }

  ContextSaveState saveState() {
    final state = ContextSaveState.of(this);
    return state;
  }

  void resolveBranchStateDiscontinuity(ContextSaveState initial) {
    final otherLocals = initial.locals;
    final myLocals = [...locals];
    for (var i = 0; i < otherLocals.length; i++) {
      final otherLocalsMap = otherLocals[i];
      final myLocalsMap = myLocals[i];

      otherLocalsMap.forEach((key, value) {
        final myLocal = myLocalsMap[key]!;
        if (!myLocal.boxed && value.boxed) {
          locals[i][key] = myLocal.boxIfNeeded(this);
        } else if (myLocal.boxed && !value.boxed) {
          locals[i][key] = myLocal.unboxIfNeeded(this);
        }
      });
    }
  }

  void restoreState(ContextSaveState initial) {
    allocNest = initial.allocNest;
    locals = initial.locals;
  }

  void restoreBoxingState(ContextSaveState initial) {
    final otherLocals = initial.locals;
    final myLocals = [...locals];
    for (var i = 0; i < math.min(otherLocals.length, myLocals.length); i++) {
      final otherLocalsMap = otherLocals[i];
      final myLocalsMap = myLocals[i];

      otherLocalsMap.forEach((key, value) {
        final myLocal = myLocalsMap[key]!;
        if (!myLocal.boxed && value.boxed) {
          locals[i][key] = myLocal.copyWith(
            type: myLocal.type.copyWith(boxed: true),
          );
        } else if (myLocal.boxed && !value.boxed) {
          locals[i][key] = myLocal.copyWith(
            type: myLocal.type.copyWith(boxed: false),
          );
        }
      });
    }
  }
}

class CompilerContext with ScopeContext {
  CompilerContext(this.sourceFile, {this.version});

  final out = <EvcOp>[];
  int library = 0;
  int position = 0;
  Declaration? currentClass;

  /// When compiling an extension member body, the receiver (`this`) type of the
  /// enclosing extension, so bare identifiers and `this` resolve against it.
  /// Null outside extension bodies.
  TypeRef? currentExtensionThis;

  /// See [Compiler.softNullableCasts]: when enabled, a failed cast to a
  /// nullable type evaluates to null instead of throwing.
  bool softNullableCasts = false;

  /// See [Compiler.softNumericCasts]: when enabled, casting a numeric value
  /// to `int` or `double` converts it instead of throwing.
  bool softNumericCasts = false;

  /// See [Compiler.verifyBoxing]: when enabled, box/unbox transitions emit
  /// runtime [AssertBoxState] ops that check the slot's representation matches
  /// the compiler's belief, surfacing box/unbox drift at its source.
  bool verifyBoxing = false;

  /// Collects the op → source location map used for runtime stack traces.
  /// Null when [Compiler.emitSourceMap] is disabled.
  SourceMapBuilder? sourceMap;

  /// The AST node currently being compiled; ops pushed via [pushOp] are
  /// attributed to it in the [sourceMap].
  AstNode? currentSourceNode;

  String? get currentClassName {
    final currentClass = this.currentClass;

    return switch (currentClass) {
      ClassDeclaration() => currentClass.namePart.toString(),
      EnumDeclaration() => currentClass.namePart.toString(),
      Declaration() => throw UnimplementedError(),
      null => null,
    };
  }

  /// A map of library IDs / indexes to a map of String declaration names to
  /// [DeclarationOrBridge]s. See [Compiler._topLevelDeclarationsMap] from which
  /// this is copied.
  Map<int, Map<String, DeclarationOrBridge>> topLevelDeclarationsMap = {};

  Map<int, Map<String, Map<String, Declaration>>> instanceDeclarationsMap = {};
  late OffsetTracker offsetTracker = OffsetTracker(this);
  Map<int, Map<String, TypeRef>> visibleTypes = {};
  Map<int, Map<String, TypeRef>> temporaryTypes = {};
  Map<int, Map<String, DeclarationOrPrefix>> visibleDeclarations = {};
  Map<int, Map<String, int>> topLevelDeclarationPositions = {};
  Map<int, Map<String, int>> bridgeStaticFunctionIndices = {};
  Map<int, Map<String, List>> instanceDeclarationPositions = {};
  Map<int, Map<String, Map<String, int>>> instanceGetterIndices = {};
  Map<int, Map<String, Map<String, TypeRef>>> inferredFieldTypes = {};
  Map<int, Map<String, int>> topLevelGlobalIndices = {};
  Map<int, Map<String, int>> topLevelGlobalInitializers = {};
  Map<int, Map<String, Map<String, int>>> enumValueIndices = {};

  /// Script-defined `extension`s collected during scanning, used to resolve
  /// `receiver.member` accesses that the receiver's own type doesn't provide.
  final List<CompiledExtension> extensions = [];

  Map<int, int> runtimeGlobalInitializerMap = {};
  Map<int, Map<String, TypeRef>> topLevelVariableInferredTypes = {};

  /// Cache mapping file/library IDs to type names to [TypeRef]s. Lives on the
  /// context rather than statically on [TypeRef]: library IDs are reassigned
  /// per compilation, so a resolved type cached by one compilation must not
  /// leak into the next.
  final Map<int, Map<String, TypeRef>> typeRefCache = {};

  /// Cache mapping [TypeRef]s to the file/library IDs they are visible from.
  final Map<TypeRef, List<int>> typeRefInverseCache = {};

  Map<TypeRef, int> typeRefIndexMap = {};
  Map<String, int> libraryMap = {};
  List<TypeRef> runtimeTypeList = [];
  List<String> typeNames = [];
  List<Set<int>> typeTypes = [];
  List<bool> scopeDoesClose = [];
  List<ContextSaveState> typeInferenceSaveStates = [];
  List<ContextSaveState> typeUninferenceSaveStates = [];
  List<CompilerLabel> labels = [];
  Map<CompilerLabel, Set<int>> labelReferences = {};

  /// Forward jumps emitted by `continue` statements, keyed by their loop
  /// label; resolved by [resolveContinueReferences] to the loop's
  /// update/condition section.
  Map<CompilerLabel, Set<int>> continueReferences = {};

  /// Box/unbox state of the locals at loop entry, keyed by loop label. A
  /// `continue` reconciles to this state before jumping, matching the state the
  /// loop body's fall-through path is reconciled to before the continue target.
  Map<CompilerLabel, ContextSaveState> continueStates = {};
  final List<Variable> caughtExceptions = [];
  PrescanContext? preScan;

  /// Source offsets of [FunctionExpression]s in the declaration currently
  /// being compiled that must capture a copy of the enclosing frame rather
  /// than a live reference (closures in loops reading loop variables). See
  /// `findCopyCaptureClosures`.
  Set<int> copyCaptureClosures = {};

  /// Null-aware links (`?.`, `?[`) whose receiver is already known to be
  /// non-null, so they compile as plain accesses. See `compileNullShorted`.
  final nullShortedLinks = <Expression>{};

  /// The evaluated receivers of [nullShortedLinks], by receiver expression.
  final nullShortedReceivers = <Expression, Variable>{};
  int nearestAsyncFrame = -1;
  int globalIndex = 0;
  String? version;

  final signaturePool = FunctionSignaturePool();
  final constantPool = ConstantPool<Object>();
  final runtimeTypes = ConstantPool<RuntimeTypeSet>();

  /// A map of String IDs to bytecode offsets used for runtime overrides
  Map<String, OverrideSpec> runtimeOverrideMap = {};

  int sourceFile;

  @override
  int pushOp(EvcOp op, int length) {
    //print('#: ${op.toString()}');
    sourceMap?.record(out.length, currentSourceNode);
    out.add(op);
    position += length;
    return out.length - 1;
  }

  @override
  void beginAllocScope({
    int existingAllocLen = 0,
    bool requireNonlinearAccess = false,
    bool closure = false,
  }) {
    super.beginAllocScope(
      existingAllocLen: existingAllocLen,
      requireNonlinearAccess: requireNonlinearAccess,
    );
    if (preScan?.closedFrames.contains(locals.length - 1) ?? false) {
      final ps = PushScope.make(sourceFile, -1, '#');
      pushOp(ps, PushScope.len(ps));
      scopeDoesClose.add(true);
    } else {
      scopeDoesClose.add(closure);
    }
  }

  @override
  Variable? lookupLocal(String name) {
    final frameRef = <Variable>[];

    /// Iterate backwards through the scopes to find the most
    /// recently declared variable with the given name
    for (var i = locals.length - 1; i >= 0; i--) {
      if (locals[i].containsKey(name)) {
        final v = locals[i][name]!;

        // If we have a non-empty frame reference chain (ie, we're inside one or more closures),
        // we need to build an IndexList chain to access the variable from the
        // correct stack frame
        if (frameRef.isNotEmpty) {
          var frOffset = frameRef[0].scopeFrameOffset;
          for (var i = 0; i < frameRef.length - 1; i++) {
            final index = BuiltinValue(
              intval: frameRef[i + 1].scopeFrameOffset,
            ).push(this);
            pushOp(
              IndexList.make(frOffset, index.scopeFrameOffset),
              IndexList.LEN,
            );
            frOffset = scopeFrameOffset++;
            allocNest.last++;
          }

          final index = BuiltinValue(intval: v.scopeFrameOffset).push(this);
          pushOp(
            IndexList.make(frOffset, index.scopeFrameOffset),
            IndexList.LEN,
          );
          allocNest.last++;

          final frameListVar = Variable(
            frOffset,
            CoreTypes.list.ref(this).copyWith(specifiedTypeArgs: [v.type]),
            boxed: false,
          );
          return v.copyWith(
            scopeFrameOffset: scopeFrameOffset++,
            frameRef: IndexedReference(frameListVar, index),
          );
        }
        return v
          ..name = name
          ..frameIndex = i;
      }

      // If this scope is a closure, we can reference the previous stack frame to get
      // parent variables
      if (scopeDoesClose[i]) {
        frameRef.add(locals[i]['#prev']!);
      }
    }
  }

  @override
  int endAllocScope({bool popValues = true, int popAdjust = 0}) {
    if (preScan?.closedFrames.contains(locals.length - 1) ?? false) {
      pushOp(PopScope.make(), PopScope.LEN);
      popValues = false;
    }
    scopeDoesClose.removeLast();
    return super.endAllocScope(popValues: popValues, popAdjust: popAdjust);
  }

  int rewriteOp(int where, EvcOp newOp, int lengthAdjust) {
    out[where] = newOp;
    position += lengthAdjust;
    return where;
  }

  void runPrescan(Declaration d) {
    final preScanner = PrescanVisitor();
    preScanner.dynamicType = CoreTypes.dynamic.ref(this);
    d.visitChildren(preScanner);
    preScan = preScanner.ctx;
  }

  @override
  void restoreState(ContextSaveState initial) {
    super.restoreState(initial);
    scopeDoesClose = initial.scopeDoesClose;
  }

  void enterTypeInferenceContext() {
    typeInferenceSaveStates.add(saveState());
  }

  void inferTypes() {
    final inferredLocals = typeInferenceSaveStates.removeLast().locals;
    typeUninferenceSaveStates.add(saveState());
    final myLocals = [...locals];
    for (var i = 0; i < math.min(inferredLocals.length, myLocals.length); i++) {
      final inferredLocalsMap = inferredLocals[i];
      final myLocalsMap = myLocals[i];

      inferredLocalsMap.forEach((key, value) {
        final myLocal = myLocalsMap[key];
        if (myLocal != null && myLocal.type != value.type) {
          locals[i][key] = myLocal.copyWith(
            type: value.type.copyWith(boxed: myLocal.boxed),
          );
        }
      });
    }
  }

  void uninferTypes() {
    final uninferredLocals = typeUninferenceSaveStates.removeLast().locals;
    final myLocals = [...locals];
    for (
      var i = 0;
      i < math.min(uninferredLocals.length, myLocals.length);
      i++
    ) {
      final uninferredLocalsMap = uninferredLocals[i];
      final myLocalsMap = myLocals[i];

      uninferredLocalsMap.forEach((key, value) {
        final myLocal = myLocalsMap[key];
        if (myLocal != null && myLocal.type != value.type) {
          locals[i][key] = myLocal.copyWith(
            type: value.type.copyWith(boxed: myLocal.boxed),
          );
        }
      });
    }
  }

  void resolveLabel(CompilerLabel label) {
    final references = labelReferences[label];
    if (references != null) {
      for (final ref in references) {
        final jump = JumpConstant.make(out.length);
        rewriteOp(ref, jump, 0);
      }
    }
  }

  /// Rewrites the `continue` jumps registered for [label] to the current
  /// program position (the loop's update/condition section).
  void resolveContinueReferences(CompilerLabel label) {
    final references = continueReferences[label];
    if (references != null) {
      for (final ref in references) {
        final jump = JumpConstant.make(out.length);
        rewriteOp(ref, jump, 0);
      }
    }
  }
}

class ContextSaveState with ScopeContext {
  ContextSaveState.of(AbstractScopeContext context)
    : locals = [
        ...context.locals.map((e) => {...e}),
      ],
      scopeDoesClose = context is CompilerContext
          ? [...context.scopeDoesClose]
          : [],
      allocNest = [...context.allocNest];
  @override
  // ignore: overridden_fields
  List<Map<String, Variable>> locals;
  List<bool> scopeDoesClose;
  @override
  // ignore: overridden_fields
  List<int> allocNest;

  @override
  int pushOp(EvcOp op, int length) => throw UnimplementedError();
}

/// A script-defined `extension` collected during scanning. Used to resolve a
/// `receiver.member` access that the receiver's own type doesn't provide by
/// dispatching to the extension member (compiled as a top-level function that
/// takes the receiver as its first argument).
class CompiledExtension {
  CompiledExtension(this.library, this.name, this.declaration);

  /// The library index the extension is declared in.
  final int library;

  /// The extension's name (synthetic for unnamed extensions).
  final String name;

  final ExtensionDeclaration declaration;

  /// The resolved `on` type, cached lazily during resolution.
  TypeRef? onType;
}
