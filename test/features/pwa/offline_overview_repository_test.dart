import 'package:colmeia/core/errors/app_failure.dart';
import 'package:colmeia/core/pwa/pwa_platform.dart';
import 'package:colmeia/features/overview/data/models/overview_model.dart';
import 'package:colmeia/features/overview/domain/entities/overview_payment_kpis.dart';
import 'package:colmeia/features/overview/domain/repositories/overview_repository.dart';
import 'package:colmeia/features/pwa/application/pwa_package_service.dart';
import 'package:colmeia/features/pwa/data/offline_overview_repository.dart';
import 'package:colmeia/features/pwa/domain/offline_authorization.dart';
import 'package:colmeia/features/pwa/domain/offline_package.dart';
import 'package:colmeia/shared/filters/dashboard_filter.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';

class _Platform extends Mock implements PwaPlatform {}

class _Packages extends Mock implements PwaPackageService {}

class _Delegate extends Mock implements OverviewRepository {}

void main() {
  final start = DateTime(2026, 10);
  final end = DateTime(2026, 10, 30);
  final filter = DashboardFilter(
    selectedAgentIds: const {'agent'},
    referenceRange: DashboardDateRange(
      startInclusive: start,
      endInclusive: end,
    ),
  );
  final overview = OverviewModel(
    periodStart: start,
    periodEnd: DateTime(2026, 10, 31).subtract(const Duration(microseconds: 1)),
    sourceAgentIds: const ['agent'],
    kpis: const OverviewPaymentKpis(
      totalSalesCount: 2,
      totalAmount: 70,
      averageTicket: 35,
      paymentMethodCount: 1,
    ),
    paymentMethods: const [],
    agentRankings: const [],
    userRankings: const [],
  ).toJson(includeDerivedSnapshots: true);

  late _Delegate delegate;
  late OfflineOverviewRepository repository;
  late Map<String, dynamic> datasets;
  setUp(() {
    final platform = _Platform();
    final packages = _Packages();
    delegate = _Delegate();
    datasets = {'overview': overview};
    when(() => platform.online).thenReturn(false);
    when(() => packages.platform).thenReturn(platform);
    when(() => packages.read('user', 'agent')).thenAnswer(
      (_) async => OfflinePackage(
        authorization: OfflineAuthorization(
          userId: 'user',
          agentIds: {'agent'},
          issuedAt: end.toUtc(),
          expiresAt: end.toUtc().add(const Duration(hours: 24)),
        ),
        agentId: 'agent',
        savedAt: end.toUtc(),
        periodStart: start,
        periodEnd: end,
        datasets: datasets,
      ),
    );
    repository = OfflineOverviewRepository(delegate, packages);
  });

  final unavailable = isA<ValidationFailure>()
      .having((error) => error.message, 'message', 'offline_data_unavailable')
      .having(
        (error) => error.displayMessage,
        'displayMessage',
        contains('conexão'),
      );

  for (final entry in <String, Map<String, dynamic>>{
    'missing overview': {'salesByBranch': <Object>[]},
    'wrong dataset type': {'overview': <Object>[]},
    'missing KPIs': {
      'overview': {...overview}..remove('kpis'),
    },
    'malformed row': {
      'overview': {
        ...overview,
        'dailySalesTrend': [null],
      },
    },
    'invalid date': {
      'overview': {...overview, 'periodEnd': 'invalid'},
    },
  }.entries) {
    test('returns a failure for ${entry.key} without going online', () async {
      datasets = entry.value;

      final result = await repository.loadOverview(
        userId: 'user',
        filter: filter,
      );

      expect(result.exceptionOrNull(), unavailable);
      verifyZeroInteractions(delegate);
    });
  }

  test('progressive load emits one failure for a corrupt overview', () async {
    datasets = {
      'overview': {
        ...overview,
        'kpis': {'totalAmount': 'invalid'},
      },
    };

    final result = await repository
        .loadOverviewProgressively(userId: 'user', filter: filter)
        .single;

    expect(result.exceptionOrNull(), unavailable);
    verifyZeroInteractions(delegate);
  });

  test(
    'a valid package produces a final snapshot with the saved totals',
    () async {
      final result = await repository
          .loadOverviewProgressively(userId: 'user', filter: filter)
          .single;

      final snapshot = result.getOrThrow();
      expect(snapshot.isFinal, isTrue);
      expect(snapshot.pendingSections, isEmpty);
      expect(snapshot.overview.kpis.totalSalesCount, 2);
      expect(snapshot.overview.kpis.totalAmount, 70);
      verifyZeroInteractions(delegate);
    },
  );
}
