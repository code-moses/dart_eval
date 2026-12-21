import 'package:analyzer/dart/ast/ast.dart';
import 'package:control_flow_graph/control_flow_graph.dart';

/// A resolved source location of an AST node.
typedef SourceLocation = ({String uri, int line, int column});

/// Associates IR operations with the AST node that produced them, so the
/// backend can emit a bytecode-to-source map for stack traces.
///
/// The association lives outside the operations: passes that rebuild a graph
/// must carry it over explicitly ([cloneGraph], [inherit]). Operations without
/// a node inherit the location of the preceding positioned operation when
/// the map is emitted.
abstract final class SourcePositions {
  static final _nodes = Expando<AstNode>('source node');
  static final _unitUris = Expando<String>('compilation unit uri');

  /// Record that [unit] was parsed from [uri].
  static void registerUnit(CompilationUnit unit, Uri uri) {
    _unitUris[unit] = uri.toString();
  }

  static void attach(Operation op, AstNode node) => _nodes[op] = node;

  static AstNode? of(Operation op) => _nodes[op];

  /// Give [copy] the source node of [original], if it has one.
  static void inherit(Operation copy, Operation original) {
    final node = _nodes[original];
    if (node != null) _nodes[copy] = node;
  }

  /// [ControlFlowGraph.clone] keeps block IDs and operation order, so source
  /// nodes carry over by position.
  static ControlFlowGraph cloneGraph(
    ControlFlowGraph graph, {
    bool refresh = true,
  }) {
    final copy = graph.clone(refresh: refresh);
    for (final id in graph.graph.vertices) {
      final from = graph[id]!.code, to = copy[id]!.code;
      if (from.length != to.length) continue;
      for (var i = 0; i < from.length; i++) {
        inherit(to[i], from[i]);
      }
    }
    return copy;
  }

  /// The location a stack trace points at for [node], or null for synthetic
  /// source. Matches the Dart VM: a call points at its method name, an
  /// operator expression at its operator.
  static SourceLocation? locate(AstNode node) {
    final root = node.root;
    if (root is! CompilationUnit) return null;
    final uri = _unitUris[root];
    if (uri == null) return null;
    final location = root.lineInfo.getLocation(_anchorOffset(node));
    return (uri: uri, line: location.lineNumber, column: location.columnNumber);
  }

  static int _anchorOffset(AstNode node) => switch (node) {
    MethodInvocation(:final methodName) => methodName.offset,
    PropertyAccess(:final propertyName) => propertyName.offset,
    PrefixedIdentifier(:final identifier) => identifier.offset,
    BinaryExpression(:final operator) => operator.offset,
    AssignmentExpression(:final operator) => operator.offset,
    PostfixExpression(:final operator) => operator.offset,
    IndexExpression(:final leftBracket) => leftBracket.offset,
    AsExpression(:final asOperator) => asOperator.offset,
    InstanceCreationExpression(:final constructorName) =>
      constructorName.offset,
    _ => node.offset,
  };
}
