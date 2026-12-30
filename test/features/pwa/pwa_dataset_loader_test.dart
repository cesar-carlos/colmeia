import 'package:colmeia/features/agent_queries/application/usecases/load_resumo_total_vendas_municipio_filial_periodo_use_case.dart';
import 'package:colmeia/features/agent_queries/domain/ports/agent_queries_cancel_scope.dart';
import 'package:colmeia/features/client_agents/domain/repositories/agent_client_token_reader.dart';
import 'package:colmeia/features/overview/domain/repositories/overview_repository.dart';
import 'package:colmeia/features/pwa/data/pwa_dataset_loader.dart';
import 'package:colmeia/features/pwa/domain/offline_package_exception.dart';
import 'package:colmeia/features/user_context/data/datasources/user_context_remote_datasource.dart';
import 'package:colmeia/features/user_context/data/models/current_user_context_model.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';

class _Overview extends Mock implements OverviewRepository {}

class _Context extends Mock implements UserContextRemoteDataSource {}

class _Tokens extends Mock implements AgentClientTokenReader {}

class _Sales extends Mock
    implements LoadResumoTotalVendasMunicipioFilialPeriodoUseCase {}

void main() {
  for (final (user, store) in [('other', 's1'), ('u1', 'removed')]) {
    test(
      'should reject an invalid offline context ($user, $store) before fetching data',
      () async {
        final context = _Context();
        final overview = _Overview();
        final tokens = _Tokens();
        final sales = _Sales();
        final loader = PwaDatasetLoader(overview, context, tokens, sales);
        when(() => context.loadUserContext(userId: 'u1')).thenAnswer(
          (_) async => CurrentUserContextModel.fromJson({
            'userId': user,
            'name': 'Alice',
            'roleLabel': 'Owner',
            'activeStoreId': store,
            'allowedStores': [
              {'id': 's1', 'name': 'Store 1'},
            ],
            'permissions': ['viewDashboard'],
          }),
        );

        await expectLater(
          loader(
            'u1',
            'a1',
            DateTime(2026),
            DateTime(2026, 1, 2),
            AgentQueriesCancelScope(),
          ),
          throwsA(
            isA<OfflinePackageException>().having(
              (error) => error.issue,
              'issue',
              OfflinePackageIssue.incomplete,
            ),
          ),
        );
        verifyZeroInteractions(overview);
        verifyZeroInteractions(tokens);
        verifyZeroInteractions(sales);
      },
    );
  }
}
