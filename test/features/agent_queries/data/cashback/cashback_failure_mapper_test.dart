import 'package:colmeia/core/errors/app_failure.dart';
import 'package:colmeia/features/agent_queries/data/cashback/cashback_failure_mapper.dart';
import 'package:colmeia/features/agent_queries/domain/agent_sql_rpc_failure_ui_key.dart';
import 'package:colmeia/features/agent_queries/domain/cashback/cashback_catalog.dart';
import 'package:colmeia/features/agent_queries/presentation/agent_query_failure_presentation.dart';
import 'package:colmeia/l10n/app_localizations_pt.dart';
import 'package:colmeia/shared/widgets/app_inline_error_panel.dart';
import 'package:flutter_test/flutter_test.dart';

RpcFailure sanitizedFailure(
  String state, {
  int code = -32101,
  Object? native,
  String? reason,
}) => RpcFailure(
  message: 'SQL validation failed',
  userMessage: 'The query could not be executed because it contains a syntax error or an invalid reference.',
  technicalMessage: 'Database query validation failed.',
  rpcCode: code,
  retryable: false,
  correlationId: 'test-correlation',
  context: {
    AgentSqlRpcFailureUiKey.field: AgentSqlRpcFailureUiKey.sqlValidationFailed,
    AgentSqlRpcFailureUiKey.preferBridgeUserMessageField: true,
    AgentSqlRpcFailureUiKey.errorDataField: {
      'odbc_sql_state': state,
      'odbc_native_code': ?native,
      'odbc_reason': ?reason,
    },
  },
);

void main() {
  test(
    'sanitized missing-table error has Portuguese informational presentation',
    () {
      final original = sanitizedFailure('42S02', native: '208');
      final mapped = CashbackFailureMapper.map(
        original,
        CashbackIndicator.flow,
      ) as RpcFailure;
      final l10n = AppLocalizationsPtBr();
      final view = AgentQueryFailurePresentation.from(mapped, l10n);
      expect(mapped.reason, 'cashbackResourceUnavailable');
      expect(mapped.isTransient, isFalse);
      expect(mapped.technicalMessage, original.technicalMessage);
      expect(mapped.correlationId, original.correlationId);
      expect(mapped.context.containsKey('missingObject'), isFalse);
      expect(view.title, l10n.cashbackUnavailableTitle);
      expect(view.message, l10n.cashbackResourceUnavailable);
      expect(view.message, contains('Selecione outra filial'));
      expect(view.panelTone, AppInlinePanelTone.informational);
    },
  );
  test('sanitized missing-column error remains a schema incompatibility', () {
    final mapped = CashbackFailureMapper.map(
      sanitizedFailure('42S22', native: 207),
      CashbackIndicator.flow,
    ) as RpcFailure;
    expect(mapped.reason, 'cashbackIncompatibleSchema');
  });
  test('generic SQLSTATE, permission, timeout and contradictory codes stay unchanged', () {
    for (final original in [
      sanitizedFailure('42000'),
      sanitizedFailure('HY000'),
      sanitizedFailure('42S02', code: -32002),
      sanitizedFailure('42S02', code: -32107),
      sanitizedFailure('42S02', reason: 'invalid_policy'),
      sanitizedFailure('42S02', native: '156'),
      sanitizedFailure('42S02', native: 207),
      sanitizedFailure('42S22', native: 208),
    ]) {
      expect(
        CashbackFailureMapper.map(original, CashbackIndicator.flow),
        same(original),
      );
    }
  });
}
