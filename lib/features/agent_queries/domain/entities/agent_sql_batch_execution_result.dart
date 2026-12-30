class AgentSqlBatchExecutionResult {
  const AgentSqlBatchExecutionResult({
    required this.items,
    required this.totalCommands,
    required this.successfulCommands,
    required this.failedCommands,
    this.executionId,
  });

  final List<AgentSqlBatchExecutionItem> items;
  final int totalCommands;
  final int successfulCommands;
  final int failedCommands;
  final String? executionId;

  /// Returns no slots if indexes or outcome counts contradict the items.
  /// A failed command still occupies its own index in a well-formed batch.
  Map<int, AgentSqlBatchExecutionItem> indexByCommand({int? expectedCount}) {
    if (totalCommands != items.length ||
        (expectedCount != null && totalCommands != expectedCount)) {
      return const {};
    }
    final indexed = <int, AgentSqlBatchExecutionItem>{};
    var successes = 0;
    for (final item in items) {
      if (item.index < 0 ||
          item.index >= totalCommands ||
          indexed.containsKey(item.index)) {
        return const {};
      }
      indexed[item.index] = item;
      if (item.ok) successes++;
    }
    if (successfulCommands != successes ||
        failedCommands != items.length - successes) {
      return const {};
    }
    return indexed;
  }
}

class AgentSqlBatchExecutionItem {
  const AgentSqlBatchExecutionItem({
    required this.index,
    required this.ok,
    required this.rows,
    required this.rowCount,
    this.affectedRows,
    this.error,
    this.errorPayload,
    this.columnMetadata = const <Map<String, dynamic>>[],
  });

  final int index;
  final bool ok;
  final List<Map<String, dynamic>> rows;
  final int rowCount;
  final int? affectedRows;
  final String? error;
  final Map<String, dynamic>? errorPayload;
  final List<Map<String, dynamic>> columnMetadata;
}
