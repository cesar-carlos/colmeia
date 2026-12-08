import 'package:colmeia/core/errors/app_result.dart';
import 'package:colmeia/features/agent_queries/data/cashback/cashback_execution.dart';
import 'package:colmeia/features/agent_queries/data/cashback/cashback_result_mapper.dart';
import 'package:colmeia/features/agent_queries/data/cashback/cashback_sql.dart';
import 'package:colmeia/features/agent_queries/domain/cashback/cashback_catalog.dart';
import 'package:colmeia/features/agent_queries/domain/cashback/cashback_filters.dart';
import 'package:colmeia/features/agent_queries/domain/cashback/cashback_repositories.dart';
import 'package:colmeia/features/agent_queries/domain/cashback/cashback_results.dart';

class CashbackDetailsRepositoryImpl implements CashbackDetailsRepository {
  const CashbackDetailsRepositoryImpl(this._execution);
  final CashbackQueryExecution _execution;
  @override
  Future<AppResult<CashbackPageResult<CashbackCustomer>>> loadCustomers({
    required CashbackExecution execution,
    required CashbackCustomersFilter filter,
  }) => _execution.run(
    execution: execution,
    indicator: CashbackIndicator.customers,
    validationError: filter.validationError(),
    statement: () => CashbackSql.customers(filter),
    maxRows: filter.page.size + 1,
    decode: (response, sql) => CashbackResultMapper.page(
      response,
      execution,
      CashbackIndicator.customers,
      sql,
      filter.page,
      CashbackResultMapper.customer,
    ),
  );
  @override
  Future<AppResult<CashbackPageResult<CashbackReviewItem>>> loadReviewItems({
    required CashbackExecution execution,
    required CashbackReviewPageFilter filter,
  }) => _execution.run(
    execution: execution,
    indicator: CashbackIndicator.reviewItems,
    validationError: filter.validationError(),
    statement: () => CashbackSql.review(filter),
    maxRows: filter.page.size + 1,
    decode: (response, sql) => CashbackResultMapper.page(
      response,
      execution,
      CashbackIndicator.reviewItems,
      sql,
      filter.page,
      CashbackResultMapper.reviewItem,
    ),
  );
}
