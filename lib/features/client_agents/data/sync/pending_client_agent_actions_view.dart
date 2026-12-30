import 'package:colmeia/features/client_agents/domain/entities/pending_agent_action.dart';

/// Outcomes for one claimed batch, keyed by the original action identity.
class PendingClientAgentActionsView {
  PendingClientAgentActionsView(Iterable<PendingAgentAction> initial)
    : _byId = <String, PendingAgentAction>{
        for (final action in initial) action.id: action,
      };

  final Map<String, PendingAgentAction> _byId;

  List<PendingAgentAction> toList() => _byId.values.toList(growable: false);

  PendingAgentAction? operator [](String id) => _byId[id];

  bool ownsAttempt(PendingAgentAction current) {
    final attempt = _byId[current.id];
    return attempt != null &&
        current.state == PendingAgentActionState.syncing &&
        current.attemptCount == attempt.attemptCount &&
        current.type == attempt.type &&
        current.agentId == attempt.agentId;
  }

  /// Applies [mutator] to the entry with [id] when present. No-op when
  /// the action no longer exists in the view.
  void update(
    String id,
    PendingAgentAction Function(PendingAgentAction current) mutator,
  ) {
    final current = _byId[id];
    if (current == null) {
      return;
    }
    _byId[id] = mutator(current);
  }

  /// Applies [mutator] to every entry whose id is in [ids].
  void updateAll(
    Iterable<String> ids,
    PendingAgentAction Function(PendingAgentAction current) mutator,
  ) {
    for (final id in ids) {
      update(id, mutator);
    }
  }

  /// Removes entries whose id is in [ids]. Missing ids are ignored.
  void removeIds(Iterable<String> ids) {
    ids.forEach(_byId.remove);
  }
}
