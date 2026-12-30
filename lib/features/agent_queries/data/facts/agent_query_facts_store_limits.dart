/// Persisted agent-query facts store limits enforced on the write path.
abstract final class AgentQueryFactsStoreLimits {
  /// Maximum fact payload entries kept per user before LRU eviction runs.
  ///
  /// Successful reads update recency in memory. The next write for that user
  /// persists the order and evicts the least recently used keys first.
  static const int maxEntriesPerUser = 512;
}
