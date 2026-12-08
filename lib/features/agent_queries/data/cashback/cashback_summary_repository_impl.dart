import 'package:colmeia/core/errors/app_result.dart';
import 'package:colmeia/features/agent_queries/data/cashback/cashback_execution.dart';
import 'package:colmeia/features/agent_queries/data/cashback/cashback_result_mapper.dart';
import 'package:colmeia/features/agent_queries/data/cashback/cashback_sql.dart';
import 'package:colmeia/features/agent_queries/domain/cashback/cashback_query.dart';
import 'package:colmeia/features/agent_queries/domain/cashback/cashback_repositories.dart';
import 'package:colmeia/features/agent_queries/domain/cashback/cashback_results.dart';

class CashbackSummaryRepositoryImpl implements CashbackSummaryRepository {
  const CashbackSummaryRepositoryImpl(this._execution);
  final CashbackQueryExecution _execution;
  @override
  Future<AppResult<CashbackSummary>> load({
    required CashbackExecution execution,
    required CashbackSummaryQuery query,
  }) => _execution.run(
    execution: execution,
    indicator: query.indicator,
    validationError: query.validationError(),
    statement: () => CashbackSql.summary(query),
    maxRows: CashbackSql.summaryRowLimit(query),
    decode: (response, sql) => CashbackResultMapper.summary(
      response,
      execution,
      query.indicator,
      sql,
      query.scope,
      reviewReasons: query is CashbackReviewQuery ? query.filter.reasons : null,
    ),
  );
}
