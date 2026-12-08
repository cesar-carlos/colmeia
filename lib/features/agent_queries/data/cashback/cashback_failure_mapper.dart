import 'package:colmeia/core/errors/app_failure.dart';
import 'package:colmeia/features/agent_queries/data/sql_object_absence.dart';
import 'package:colmeia/features/agent_queries/domain/agent_sql_rpc_failure_ui_key.dart';
import 'package:colmeia/features/agent_queries/domain/cashback/cashback_catalog.dart';

abstract final class CashbackFailureMapper {
  static AppFailure map(AppFailure failure, CashbackIndicator indicator) {
    if (failure is! RpcFailure ||
        (failure.rpcCode != -32102 && failure.rpcCode != -32101) ||
        failure.reason == 'invalid_policy' ||
        failure.category == 'auth') {
      return failure;
    }
    final data = failure.context[AgentSqlRpcFailureUiKey.errorDataField];
    if (data is Map &&
        (data['odbc_reason'] == 'invalid_policy' ||
            data['reason'] == 'unauthorized')) {
      return failure;
    }
    final diagnostics = [
      failure.technicalMessage,
      failure.message,
      if (data is Map) data['technical_message'],
      if (data is Map) data['message'],
    ];
    SqlObjectAbsence? absence;
    for (final text in diagnostics.whereType<String>()) {
      absence = detectSqlObjectAbsence(text);
      if (absence != null) break;
    }
    // Recent agents sanitize driver text but preserve structured SQLSTATE.
    // 42000 is deliberately excluded: it also covers syntax and permission errors.
    final state = data is Map
        ? data['odbc_sql_state']?.toString().trim().toUpperCase()
        : null;
    final structuredKind = switch (state) {
      '42S02' => SqlObjectAbsenceKind.table,
      '42S22' => SqlObjectAbsenceKind.column,
      _ => null,
    };
    if (absence != null &&
        structuredKind != null &&
        absence.kind != structuredKind) {
      return failure;
    }
    final kind = absence?.kind ?? structuredKind;
    if (kind == null) return failure;
    // SQL Server diagnostics observed through the real bridge: object 208,
    // column 207. A conflicting native code must not hide a different failure.
    if (data is Map) {
      final native = int.tryParse(data['odbc_native_code']?.toString() ?? '');
      if (native == 208 && kind != SqlObjectAbsenceKind.table) {
        return failure;
      }
      if (native == 207 && kind != SqlObjectAbsenceKind.column) {
        return failure;
      }
      if (native == 156) return failure;
    }
    final descriptor = CashbackCatalog.describe(indicator);
    if (absence != null &&
        kind == SqlObjectAbsenceKind.table &&
        !descriptor.tables.any(
          (table) =>
              table.toLowerCase() == absence!.name.toLowerCase() ||
              (!absence.name.contains('.') &&
                  table.split('.').last.toLowerCase() ==
                      absence.name.toLowerCase()),
        )) {
      return failure;
    }
    if (absence != null &&
        kind == SqlObjectAbsenceKind.column &&
        !_columns.contains(absence.name.split('.').last.toLowerCase())) {
      return failure;
    }
    final key = kind == SqlObjectAbsenceKind.table
        ? 'cashbackResourceUnavailable'
        : 'cashbackIncompatibleSchema';
    return RpcFailure(
      message: failure.message,
      userMessage: failure.userMessage,
      rpcCode: failure.rpcCode,
      retryable: false,
      reason: key,
      category: 'sql',
      technicalMessage: failure.technicalMessage,
      correlationId: failure.correlationId,
      timestamp: failure.timestamp,
      cause: failure.cause,
      stackTrace: failure.stackTrace,
      context: {
        ...failure.context,
        AgentSqlRpcFailureUiKey.field: key,
        AgentSqlRpcFailureUiKey.preferBridgeUserMessageField: false,
        'cashbackIndicator': indicator.name,
        if (absence != null) 'missingObject': absence.name,
      },
    );
  }

  static const _columns = {
    'codcashback',
    'item',
    'itemcashback',
    'codempresa',
    'codfilial',
    'codcliente',
    'datalancamento',
    'datavalidade',
    'dataliberacao',
    'situacao',
    'disponivel',
    'motivomovimento',
    'tipomovimento',
    'valor',
    'valorcashback',
    'nome',
    'telefone',
  };
}
