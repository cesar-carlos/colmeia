import 'dart:collection';

import 'package:colmeia/features/agent_queries/domain/entities/agent_sql_batch_execution_result.dart';
import 'package:colmeia/features/agent_queries/domain/entities/agent_sql_execution_result.dart';

/// Detach JSON collections from the transport once, even when a coalesced
/// response is subsequently admitted to the short-lived cache.
final class AgentSqlResultSnapshot extends AgentSqlExecutionResult {
  factory AgentSqlResultSnapshot.of(AgentSqlExecutionResult source) =>
      source is AgentSqlResultSnapshot
      ? source
      : AgentSqlResultSnapshot._(source);

  AgentSqlResultSnapshot._(AgentSqlExecutionResult source)
    : super(
        rows: _rows(source.rows),
        rowCount: source.rowCount,
        executionId: source.executionId,
        affectedRows: source.affectedRows,
        pagination: source.pagination,
      );
}

final class AgentSqlBatchResultSnapshot extends AgentSqlBatchExecutionResult {
  factory AgentSqlBatchResultSnapshot.of(AgentSqlBatchExecutionResult source) =>
      source is AgentSqlBatchResultSnapshot
      ? source
      : AgentSqlBatchResultSnapshot._(source);

  AgentSqlBatchResultSnapshot._(AgentSqlBatchExecutionResult source)
    : super(
        items: List.unmodifiable(source.items.map(_item)),
        totalCommands: source.totalCommands,
        successfulCommands: source.successfulCommands,
        failedCommands: source.failedCommands,
        executionId: source.executionId,
      );

  static AgentSqlBatchExecutionItem _item(AgentSqlBatchExecutionItem item) =>
      AgentSqlBatchExecutionItem(
        index: item.index,
        ok: item.ok,
        rows: _rows(item.rows),
        rowCount: item.rowCount,
        affectedRows: item.affectedRows,
        error: item.error,
        errorPayload: item.errorPayload == null
            ? null
            : _map(item.errorPayload!),
        columnMetadata: _rows(item.columnMetadata),
      );
}

List<Map<String, dynamic>> _rows(List<Map<String, dynamic>> rows) =>
    rows.isEmpty ? const [] : List.unmodifiable(rows.map(_map));

Map<String, dynamic> _map(Map<String, dynamic> source) {
  final copy = <String, dynamic>{};
  source.forEach((key, value) {
    copy[key] = _freeze(value);
  });
  return UnmodifiableMapView(copy);
}

Object? _freeze(Object? value) => switch (value) {
  Map<String, dynamic>() => _map(value),
  Map() => UnmodifiableMapView(
    value.map((key, child) => MapEntry(key, _freeze(child))),
  ),
  List() => List<Object?>.unmodifiable(value.map(_freeze)),
  _ => value,
};
