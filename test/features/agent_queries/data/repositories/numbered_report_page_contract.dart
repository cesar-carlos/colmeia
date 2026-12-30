import 'package:colmeia/core/errors/app_failure.dart';
import 'package:colmeia/core/errors/app_result.dart';
import 'package:colmeia/features/agent_queries/domain/entities/agent_sql_execution_result.dart';
import 'package:colmeia/features/agent_queries/domain/entities/agent_sql_pagination_result.dart';
import 'package:colmeia/features/agent_queries/domain/repositories/agent_queries_repository.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:result_dart/result_dart.dart';

/// Shared contract for reports backed by Tot LEFT JOIN Numbered.
void testNumberedReportPage({
  required AgentQueriesRepository Function() queries,
  required Future<AppResult<(int, int)>> Function(int page, int size) load,
  required Map<String, dynamic> Function(int id) row,
  required String idColumn,
  bool purchaseTotals = false,
}) {
  group('numbered page integrity', () {
    Map<String, dynamic> totals(int count) => {
      'TotalCount': count,
      if (purchaseTotals) 'TotalValorCompra': count == 0 ? 0 : 12.5,
    };
    void respond(List<Map<String, dynamic>> rows, {int? count, int? returned}) {
      final repository = queries();
      when(() => repository.executeSql(any())).thenAnswer(
        (_) async => Success(
          AgentSqlExecutionResult(
            rows: rows,
            rowCount: count ?? rows.length,
            pagination: returned == null
                ? null
                : AgentSqlPaginationResult(returnedRows: returned),
          ),
        ),
      );
    }

    final first = row(1);
    final second = row(2);
    final malformed = <String, List<Map<String, dynamic>>>{
      'missing totals row': [],
      'positive total without items': [totals(2)],
      'partial page': [first],
      'missing item identifier': [
        first,
        {...second, idColumn: null},
      ],
      'fractional identifier': [
        first,
        {...second, idColumn: 1.5},
      ],
      'nonpositive identifier': [
        first,
        {...second, idColumn: 0},
      ],
      'unexpected row number': [
        {...first, 'Rn': 1},
        {...second, 'Rn': 3},
      ],
      'duplicate item': [first, first],
      'inconsistent counts': [
        first,
        {...second, 'TotalCount': 3},
      ],
      'negative total': [totals(-1)],
      'fractional total': [
        {...first, 'TotalCount': 1.5},
      ],
      'item on empty page': [
        {...first, 'TotalCount': 0},
      ],
      'nonempty sentinel': [
        {...totals(0), 'CodFilial': 1},
      ],
      if (purchaseTotals) ...{
        'missing amount': [
          first,
          {...second}..remove('TotalValorCompra'),
        ],
        'inconsistent amounts': [
          first,
          {...second, 'TotalValorCompra': 17.25},
        ],
        'nonfinite purchase total': [
          {...totals(0), 'TotalValorCompra': 'NaN'},
        ],
        'nonzero amount without purchases': [
          {...totals(0), 'TotalValorCompra': 1},
        ],
      },
    };
    for (final entry in malformed.entries) {
      test('should reject ${entry.key}', () async {
        respond(entry.value);
        expect((await load(1, 2)).exceptionOrNull(), isA<UnknownFailure>());
      });
    }

    for (final declared in [true, false]) {
      test(
        'should reject inconsistent ${declared ? 'rowCount' : 'returnedRows'}',
        () async {
          respond(
            [first, second],
            count: declared ? 3 : 2,
            returned: declared ? 2 : 3,
          );
          expect((await load(1, 2)).exceptionOrNull(), isA<UnknownFailure>());
        },
      );
    }

    test('should reject more items than the requested page size', () async {
      respond([first, second]);
      expect((await load(1, 1)).exceptionOrNull(), isA<UnknownFailure>());
    });

    test('should detect a response at the transport limit', () async {
      final cap = purchaseTotals ? 3 : 27;
      respond([
        for (var i = 1; i <= cap; i++) {...row(i), 'TotalCount': cap},
      ]);
      final failure = (await load(1, 2)).exceptionOrNull();
      expect(failure?.context['maxRows'], cap);
      expect(failure?.context['receivedRows'], cap);
    });

    test('should accept a full page and a short final page', () async {
      respond([first, second], returned: 2);
      expect((await load(1, 2)).getOrThrow(), (2, 2));
      respond([
        {...first, 'TotalCount': 3, 'Rn': 3},
      ], returned: 1);
      expect((await load(2, 2)).getOrThrow(), (3, 1));
    });

    test(
      'should accept a single total-only row beyond the last page',
      () async {
        respond([
          {...totals(2), idColumn: null},
        ]);
        expect((await load(2, 2)).getOrThrow(), (2, 0));
      },
    );
  });
}
