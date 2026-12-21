import 'dart:typed_data';

/// A source location of evaluated code.
final class TypedSourceLocation {
  const TypedSourceLocation(this.uri, this.line, this.column);

  /// URI of the library or part, e.g. `package:example/main.dart`.
  final String uri;

  /// 1-based line number.
  final int line;

  /// 1-based column number.
  final int column;

  @override
  String toString() => '$uri:$line:$column';
}

/// Maps bytecode positions to the source locations they were compiled from,
/// for source-level stack traces.
///
/// [entries] holds `(pc, uri index, line, column)` quadruples in ascending pc
/// order. Each one starts a run of code with that location; a uri index of -1
/// starts a run with no known location.
final class TypedSourceMap {
  TypedSourceMap(List<String> uris, List<int> entries)
    : uris = List.unmodifiable(uris),
      entries = Int32List.fromList(entries).asUnmodifiableView() {
    if (entries.length % 4 != 0) {
      throw const FormatException('Invalid source map entries');
    }
    for (var i = 0; i < entries.length; i += 4) {
      if ((i > 0 && entries[i] < entries[i - 4]) ||
          entries[i + 1] < -1 ||
          entries[i + 1] >= uris.length) {
        throw const FormatException('Invalid source map entry');
      }
    }
  }

  static final empty = TypedSourceMap(const [], const []);

  final List<String> uris;
  final Int32List entries;

  bool get isEmpty => entries.isEmpty;

  /// The location of the instruction containing [pc], if known.
  TypedSourceLocation? lookup(int pc) {
    var low = 0, high = entries.length ~/ 4 - 1, found = -1;
    while (low <= high) {
      final mid = (low + high) >> 1;
      if (entries[mid * 4] <= pc) {
        found = mid;
        low = mid + 1;
      } else {
        high = mid - 1;
      }
    }
    if (found < 0) return null;
    final uri = entries[found * 4 + 1];
    if (uri < 0) return null;
    return TypedSourceLocation(
      uris[uri],
      entries[found * 4 + 2],
      entries[found * 4 + 3],
    );
  }
}
