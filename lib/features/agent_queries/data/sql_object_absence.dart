enum SqlObjectAbsenceKind { table, column }

class SqlObjectAbsence {
  const SqlObjectAbsence(this.kind, this.name);
  final SqlObjectAbsenceKind kind;
  final String name;
}

/// Conservative parsing: only explicit object-not-found diagnostics, never a
/// generic execution failure or a SQLSTATE shared with permission errors.
SqlObjectAbsence? detectSqlObjectAbsence(String diagnostic) {
  final invalid = RegExp(
    r'''\bInvalid (object|column) name ['"]([\w.]+)['"]''',
    caseSensitive: false,
  ).firstMatch(diagnostic);
  if (invalid != null) {
    return SqlObjectAbsence(
      invalid[1]!.toLowerCase() == 'column'
          ? SqlObjectAbsenceKind.column
          : SqlObjectAbsenceKind.table,
      invalid[2]!,
    );
  }
  final match = RegExp(
    r"""\b(table|column|view)\s+['"\[]([\w.]+)['"\]]\s+(?:not found|does not exist|is not found)\b""",
    caseSensitive: false,
  ).firstMatch(diagnostic);
  if (match == null) return null;
  return SqlObjectAbsence(
    match[1]!.toLowerCase() == 'column'
        ? SqlObjectAbsenceKind.column
        : SqlObjectAbsenceKind.table,
    match[2]!,
  );
}
