/// A source location of a bytecode op, resolved from a [SourceMap].
class SourceMapLocation {
  const SourceMapLocation(this.uri, this.line, this.column, this.function);

  /// URI of the source file, e.g. `package:example/main.dart`.
  final String uri;

  /// 1-based line number.
  final int line;

  /// 1-based column number.
  final int column;

  /// Name of the enclosing function, e.g. `Foo.bar` or
  /// `main.<anonymous closure>`, or null if unknown.
  final String? function;
}

/// Maps bytecode op indices to source locations. See `Program.sourceMap` for
/// the encoding.
class SourceMap {
  SourceMap(this.entries, this.strings);

  /// A source map with no entries, for programs compiled without one.
  SourceMap.empty() : entries = const [], strings = const [];

  static const _entryLength = 5;

  /// Flat list of `[opIndex, fileIndex, line, column, functionNameIndex]`
  /// entries, sorted by opIndex.
  final List<int> entries;

  /// String table referenced by [entries].
  final List<String> strings;

  bool get isEmpty => entries.isEmpty;

  /// The source location of the op at [opIndex], or null if unknown.
  SourceMapLocation? lookup(int opIndex) {
    final count = entries.length ~/ _entryLength;
    var lo = 0, hi = count - 1, found = -1;
    while (lo <= hi) {
      final mid = (lo + hi) >> 1;
      if (entries[mid * _entryLength] <= opIndex) {
        found = mid;
        lo = mid + 1;
      } else {
        hi = mid - 1;
      }
    }
    if (found == -1) {
      return null;
    }
    final base = found * _entryLength;
    final file = entries[base + 1];
    if (file < 0) {
      return null;
    }
    final function = entries[base + 4];
    return SourceMapLocation(
      strings[file],
      entries[base + 2],
      entries[base + 3],
      function < 0 ? null : strings[function],
    );
  }
}
