import 'package:colmeia/features/pwa/domain/offline_authorization.dart';

class OfflinePackage {
  const OfflinePackage({
    required this.authorization,
    required this.agentId,
    required this.savedAt,
    required this.periodStart,
    required this.periodEnd,
    required this.datasets,
  });
  factory OfflinePackage.fromJson(Map<String, dynamic> json) {
    if (json['version'] != 1 ||
        json['authorization'] is! Map<String, dynamic> ||
        json['agentId'] is! String ||
        json['savedAt'] is! String ||
        json['periodStart'] is! String ||
        json['periodEnd'] is! String ||
        json['datasets'] is! Map<String, dynamic>) {
      throw const FormatException('Unsupported offline package');
    }
    final package = OfflinePackage(
      authorization: OfflineAuthorization.fromJson(
        Map<String, dynamic>.from(json['authorization'] as Map),
      ),
      agentId: json['agentId'] as String,
      savedAt: DateTime.parse(json['savedAt'] as String),
      periodStart: DateTime.parse(json['periodStart'] as String),
      periodEnd: DateTime.parse(json['periodEnd'] as String),
      datasets: Map<String, dynamic>.from(json['datasets'] as Map),
    )..validate();
    final metadata = json['datasetMetadata'];
    if (metadata is! Map<String, dynamic> ||
        metadata.length != package.datasets.length) {
      throw const FormatException('Missing dataset metadata');
    }
    for (final key in package.datasets.keys) {
      final entry = metadata[key];
      if (entry is! Map<String, dynamic> ||
          entry['userId'] != package.authorization.userId ||
          entry['agentId'] != package.agentId ||
          entry['formatVersion'] != 1 ||
          entry['periodStart'] != json['periodStart'] ||
          entry['periodEnd'] != json['periodEnd'] ||
          entry['collectedAt'] != json['savedAt'] ||
          entry['complete'] != true ||
          entry['currentDayPartial'] != true ||
          !package._matchesParameters(entry['parameters'])) {
        throw const FormatException('Inconsistent dataset metadata');
      }
    }
    return package;
  }

  bool _matchesParameters(Object? parameters) =>
      parameters is Map<String, dynamic> &&
      parameters.length == 1 &&
      _matchesAgent(parameters['agentIds']);

  bool _matchesAgent(Object? ids) =>
      ids is List && ids.length == 1 && ids.single == agentId;

  // Use calendar dates, including across changes of UTC offset.
  static DateTime startFor(DateTime end) =>
      DateTime(end.year, end.month, end.day - 29);

  bool covers(DateTime date) =>
      periodEnd == DateTime(date.year, date.month, date.day) &&
      periodStart == startFor(date);

  void validate() {
    final user = authorization.userId;
    final context = datasets['context'];
    final overview = datasets['overview'];
    final sales = datasets['salesByBranch'];
    if (user.trim().isEmpty ||
        agentId.trim().isEmpty ||
        !authorization.permits(user, agentId, savedAt) ||
        !covers(periodEnd) ||
        datasets['includesPartialCurrentDay'] != true ||
        context is! Map<String, dynamic> ||
        context['userId'] != user ||
        overview is! Map<String, dynamic> ||
        !_matchesAgent(overview['sourceAgentIds']) ||
        sales is! List ||
        !sales.every(_validBranch)) {
      throw const FormatException('Invalid offline package scope or datasets');
    }
    for (final section in const [
      'paymentMethods',
      'agentRankings',
      'userRankings',
      'monthlyParcelTrend',
      'weekdaySalesTrend',
      'weekdayUserSalesTrend',
      'dailySalesTrend',
      'lucratividadeTrend',
    ]) {
      if (overview[section] is! List ||
          overview['${section}LoadFailed'] == true) {
        throw const FormatException('Incomplete overview');
      }
    }
  }

  static bool _validBranch(Object? row) =>
      row is Map<String, dynamic> &&
      row['codEmpresa'] is int &&
      row['codFilial'] is int &&
      row['nomeFilial'] is String &&
      row['qtdVendas'] is int &&
      row['totalVenda'] is num;

  final OfflineAuthorization authorization;
  final String agentId;
  final DateTime savedAt;
  final DateTime periodStart;
  final DateTime periodEnd;
  final Map<String, dynamic> datasets;
  Map<String, Object?> toJson() => {
    'version': 1,
    'authorization': authorization.toJson(),
    'agentId': agentId,
    'savedAt': savedAt.toIso8601String(),
    'periodStart': periodStart.toIso8601String(),
    'periodEnd': periodEnd.toIso8601String(),
    'datasets': datasets,
    'datasetMetadata': {
      for (final key in datasets.keys)
        key: {
          'userId': authorization.userId,
          'agentId': agentId,
          'formatVersion': 1,
          'periodStart': periodStart.toIso8601String(),
          'periodEnd': periodEnd.toIso8601String(),
          'collectedAt': savedAt.toIso8601String(),
          'complete': true,
          'currentDayPartial': true,
          'parameters': {
            'agentIds': [agentId],
          },
        },
    },
  };
}
