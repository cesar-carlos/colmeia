import 'package:colmeia/features/agent_queries/data/queries/cadastro_filial_sql.dart';
import 'package:colmeia/features/agent_queries/domain/entities/cadastro_filial_filter.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('CadastroFilialSql', () {
    for (final projection in CadastroFilialSqlProjection.values) {
      test(
        'should count the full filtered catalog before paging ${projection.name}',
        () {
          final sql = CadastroFilialSql.query(
            codEmpresa: 2,
            searchTerm: 'Loja',
            projection: projection,
          );
          final base = sql.split('Tot AS (').first;

          expect(base, contains('f.CodEmpresa = 2'));
          expect(base, contains("N'%Loja%'"));
          expect(
            base,
            isNot(matches(RegExp(r'\bTOP\b', caseSensitive: false))),
          );
          expect(sql, contains('COUNT(*) AS TotalCount FROM Base'));
          expect(sql, contains('FROM Base b'));
          expect(
            sql,
            contains(
              'LEFT JOIN Numbered N ON N.Rn BETWEEN :startRow AND :endRow',
            ),
          );
        },
      );
    }

    test('query uses direct branch catalog joins and paging params', () {
      final sql = CadastroFilialSql.query();

      expect(sql, contains('FROM Filial f'));
      expect(sql, contains('LEFT JOIN Municipio m ON'));
      expect(sql, contains('TRIM(m.Nome) AS NomeMunicipio'));
      expect(sql, contains('REPLACE(REPLACE(REPLACE(TRIM(f.CEP)'));
      expect(sql, contains('COUNT(*) AS TotalCount'));
      expect(
        sql,
        contains(
          'ROW_NUMBER() OVER (ORDER BY b.CodEmpresa, b.CodFilial) AS Rn',
        ),
      );
      expect(sql, contains(':startRow'));
      expect(sql, contains(':endRow'));
      expect(sql.contains('?'), isFalse);
    });

    test('query inlines a grouped branch predicate for multiple branches', () {
      final sql = CadastroFilialSql.query(
        branches: const <CadastroFilialBranchRef>[
          CadastroFilialBranchRef(agentId: 'a', codEmpresa: 1, codFilial: 2),
          CadastroFilialBranchRef(agentId: 'a', codEmpresa: 1, codFilial: 1),
          CadastroFilialBranchRef(agentId: 'b', codEmpresa: 2, codFilial: 9),
        ],
        hasSelectedBranches: true,
      );

      expect(sql, contains('f.CodEmpresa = 1 AND f.CodFilial IN (1, 2)'));
      expect(sql, contains('f.CodEmpresa = 2 AND f.CodFilial = 9'));
      expect(sql, isNot(contains('AND 1 = 0')));
    });

    test(
      'query short-circuits to no rows when selected branches miss agent',
      () {
        final sql = CadastroFilialSql.query(hasSelectedBranches: true);

        expect(sql, contains('AND 1 = 0'));
      },
    );

    test('mapCatalog projection omits CNPJ and CodMunicipio', () {
      final sql = CadastroFilialSql.query(
        projection: CadastroFilialSqlProjection.mapCatalog,
      );

      expect(sql, contains('NomeFilial'));
      expect(sql, contains('Endereco'));
      expect(sql, contains('NomeMunicipio'));
      expect(sql, contains('LEFT JOIN Municipio m ON'));
      expect(sql, isNot(contains('f.CNPJ')));
      expect(sql, isNot(contains('AS CodMunicipio')));
      expect(sql, isNot(contains('N.CodMunicipio')));
    });

    test(
      'branchOptions projection omits Municipio join and address columns',
      () {
        final sql = CadastroFilialSql.query(
          projection: CadastroFilialSqlProjection.branchOptions,
        );

        expect(sql, contains('FROM Filial f'));
        expect(sql, contains('f.Nome AS NomeFilial'));
        expect(sql, contains('f.NomeFantasia AS NomeFantasia'));
        expect(sql, isNot(contains('LEFT JOIN Municipio')));
        expect(sql, isNot(contains('f.CNPJ')));
        expect(sql, isNot(contains('f.CEP')));
        expect(sql, isNot(contains('f.Logradouro')));
        expect(sql, isNot(contains('CodMunicipio')));
      },
    );

    test('projectionFor prefers branchOptions over mapCatalog', () {
      const filter = CadastroFilialFilter(
        mapCatalogProjection: true,
        branchOptionsProjection: true,
      );

      expect(
        CadastroFilialSql.projectionFor(filter),
        CadastroFilialSqlProjection.branchOptions,
      );
    });

    test('branchOptionsSimpleQuery is a TOP select without CTE', () {
      final sql = CadastroFilialSql.branchOptionsSimpleQuery();

      expect(sql, contains('SELECT TOP 500'));
      expect(sql, contains('FROM Filial f'));
      expect(sql, contains('f.Nome AS NomeFilial'));
      expect(sql, contains('AS TotalCount'));
      expect(sql, isNot(contains('ROW_NUMBER')));
      expect(sql, isNot(contains('LEFT JOIN Municipio')));
      expect(sql, isNot(contains(':startRow')));
    });

    test('simpleQuery registration keeps Municipio join without CTE', () {
      final sql = CadastroFilialSql.simpleQuery(
        maxRows: 20,
        startRow: 21,
      );

      expect(sql, contains('SELECT TOP 20 START AT 21'));
      expect(sql, contains('LEFT JOIN Municipio m ON'));
      expect(sql, contains('AS TotalCount'));
      expect(sql, contains('f.CNPJ'));
      expect(sql, isNot(contains('ROW_NUMBER')));
      expect(sql, isNot(contains(':startRow')));
    });

    test(
      'should count all matching branches when the fallback starts at 501',
      () {
        final sql = CadastroFilialSql.simpleQuery(
          codEmpresa: 2,
          startRow: 501,
        );

        expect(sql, contains('SELECT TOP 500 START AT 501'));
        expect(sql, contains('(SELECT COUNT(*) FROM Filial f'));
        expect('f.CodEmpresa = 2'.allMatches(sql), hasLength(2));
        expect(sql, contains('ORDER BY f.CodEmpresa, f.CodFilial'));
      },
    );
  });
}
