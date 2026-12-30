import Foundation

/// The watched balances as shown (QUO-309): every balance the panel, the stack
/// window, the menu bar bird and notification routing put on screen, ranked
/// once. Each carries its status, whether it alerts,
/// whether its check is failing, its freshness and its top-up link. Those
/// surfaces are projections of this value; none of them decides any of it.
public struct BalancesAsShown: Sendable {
  public let local: [Connection]
  /// Local connections whose latest check failed.
  public let failingIDs: Set<String>
  /// Failures which also affect the balances present in the latest reply.
  private let wholeConnectionFailures: Set<String>
  private let health: [String: ConnectionHealth]
  private let errors: [String: String]
  private let lastErrors: [String: MonitorError]

  /// `errors` and `lastErrors` are the latest failed check's message and
  /// error by connection id.
  public init(
    local: [Connection], health: [String: ConnectionHealth] = [:],
    errors: [String: String] = [:], lastErrors: [String: MonitorError] = [:]
  ) {
    self.local = local
    self.health = health
    self.errors = errors
    self.lastErrors = lastErrors
    let failing = Self.failing(local, health: health, errors: errors)
    failingIDs = failing
    wholeConnectionFailures = Set(local.filter {
      failing.contains($0.id) && !$0.onlyMissingBalances(error: lastErrors[$0.id], message: errors[$0.id])
    }.map(\.id))
  }

  /// A connection is failing when its scheduled check failed, or, before the
  /// scheduler has a result or while offline, when the last check left an
  /// error or a streak: only a successful check ends a failure (QUO-446).
  static func failing(
    _ connections: [Connection], health: [String: ConnectionHealth], errors: [String: String]
  ) -> Set<String> {
    Set(connections.filter { connection in
      if connection.hasMissingBalances { return true }
      switch health[connection.id] {
      case .failed: return true
      case .ok: return false
      case .checking, .offline, nil:
        return errors[connection.id] != nil || connection.monitoring.consecutiveFailures > 0
          || connection.monitoring.hasLocalFailure
      }
    }.map(\.id))
  }

  // MARK: Health

  public func isFailing(_ connection: Connection) -> Bool { failingIDs.contains(connection.id) }

  public func health(of connection: Connection) -> MonitoringHealth {
    if case .offline = health[connection.id] { return .offline(lastGood: connection.lastGoodCheck) }
    return .local(connection, failing: isFailing(connection))
  }

  /// The panel header's one freshness line.
  public func freshness(isBusy: Bool) -> PanelFreshness {
    let offline = local.filter { if case .offline = health[$0.id] { return true }; return false }
    return PanelFreshness.of(
      connections: offline.isEmpty ? local : offline, failingIDs: failingIDs, isBusy: isBusy,
      anyOffline: !offline.isEmpty
    )
  }

  // MARK: Menu bar bird and notifications

  /// Worst monitored warning across every balance that is not muted (QUO-465).
  public var severity: AlertSeverity {
    local.worstAlert
  }

  /// Monitored low, critical or empty balances, muted ones too: the bird's
  /// VoiceOver count. The At risk tab and the panel list the same ones (QUO-449).
  public var poolsAtRisk: Int { local.flatMap(\.poolRows).filter(\.warns).count }

  /// How many of `poolsAtRisk` are muted, labelled in the bird's count and the At risk tab (QUO-449).
  public var mutedAtRisk: Int { local.flatMap(\.poolRows).filter { $0.warns && $0.muted }.count }

  /// Failing connections whose checks have stopped (QUO-449): a key the
  /// provider refuses, or as many failed checks in a row as the failure
  /// notification needs. Each has a failure line in Needs attention.
  public var stoppedIDs: Set<String> {
    Set(local.filter { connection in
      guard isFailing(connection) else { return false }
      if let error = lastErrors[connection.id], CheckFailureReason(error)?.isCredentialProblem == true { return true }
      return connection.monitoring.localIncident?.stopped == true
        || connection.monitoring.credentialAlertSent
        || connection.monitoring.consecutiveFailures >= MonitoringDecider.failureThreshold
    }.map(\.id))
  }

  /// The bird's colour: the worst unmuted balance, and at least gold while
  /// checks have stopped. Worst wins, so a red balance stays red (QUO-449).
  public var birdSeverity: AlertSeverity { Self.birdSeverity(severity, stopped: stoppedIDs.count) }

  /// The bird's VoiceOver label: the count (muted labelled), then stopped checks.
  public var birdAccessibility: String {
    Self.birdAccessibility(severity: severity, atRisk: poolsAtRisk, muted: mutedAtRisk, stopped: stoppedIDs.count)
  }

  public static func birdSeverity(_ severity: AlertSeverity, stopped: Int) -> AlertSeverity {
    stopped == 0 ? severity : max(severity, .low)
  }

  public static func birdAccessibility(severity: AlertSeverity, atRisk: Int, muted: Int, stopped: Int) -> String {
    let base = atRisk > 0
      ? Copy.menuBarCountAccessibility(atRisk, muted: muted, severity: severity)
      : Copy.birdAccessibility(severity)
    return stopped > 0 ? base + ", " + Copy.birdChecksStopped(stopped) : base
  }

  /// Every balance a notification can open.
  public var notificationTargets: [PoolKey] {
    local.flatMap { connection in ConnectionPresentation.rankedPools(connection.poolRows).map { $0.key } }
  }

  // MARK: Panel

  /// One line of the menu bar panel.
  public enum PanelLine: Identifiable, Sendable {
    /// A local connection whose checks fail shows one line, then its
    /// at-risk balances as `.local` lines marked old (QUO-449).
    case localFailure(LocalFailure)
    /// `extra` is how many more balances the collapsed line stands for.
    case local(Connection, PoolRow, extra: Int)

    public var id: String {
      switch self {
      case let .localFailure(failure): return "local-failure:" + failure.connection.id
      case let .local(_, row, _): return "local:\(row.key.connectionID)|\(row.key.creditType)"
      }
    }
  }

  public struct LocalFailure: Sendable {
    public let connection: Connection
    public let health: ConnectionHealth?
    /// The full failure message, for VoiceOver and the tooltip.
    public let reason: String
    /// The short failure word on the line itself.
    public let detail: String
  }

  public struct Panel: Sendable {
    /// Needs attention: failing or alerting connections, worst first, each
    /// with every balance the bird counts (muted ones too).
    public let attention: [PanelLine]
    /// The rest, one collapsed line per connection.
    public let quiet: [PanelLine]
    /// Connections in the quiet group, including any without a line.
    public let quietCount: Int
    public let quietHeading: String
  }

  public var panel: Panel {
    let ranked = ConnectionPresentation.ranked(local, failingIDs: failingIDs)
    let needsAttention = { (connection: Connection) in
      connection.poolRows.contains { $0.alerts || $0.needsWarningReview } || self.isFailing(connection)
    }
    let attentionLocal = ranked.filter(needsAttention)
    let quietLocal = ranked.filter { !needsAttention($0) }
    var attention: [PanelLine] = []
    for connection in attentionLocal {
      if isFailing(connection) {
        attention.append(.localFailure(LocalFailure(
          connection: connection, health: health[connection.id],
          reason: errors[connection.id] ?? (connection.hasMissingBalances ? Copy.missingBalance : Copy.stackFailing),
          detail: connection.hasMissingBalances && lastErrors[connection.id] == nil
            ? Copy.compactMissingBalance : Self.compactFailure(lastErrors[connection.id])
        )))
      }
      // Show the missing row even when its last known amount was healthy.
      attention += ConnectionPresentation.rankedPools(connection.poolRows)
        .filter { $0.warns || $0.missing || $0.needsWarningReview }
        .map { .local(connection, $0, extra: 0) }
    }
    let quiet: [PanelLine] = quietLocal.compactMap { connection in
      ConnectionPresentation.summaryRow(connection.poolRows).map { .local(connection, $0, extra: connection.poolRows.count - 1) }
    }
    let allHealthy = quietLocal.allSatisfy { health(of: $0).isTrusted } && ConnectionPresentation.allHealthy(quietLocal)
    return Panel(
      attention: attention, quiet: quiet, quietCount: quietLocal.count,
      quietHeading: Self.quietHeading(allHealthy: allHealthy, afterAttention: !attention.isEmpty)
    )
  }

  /// The quiet group's heading: whether it may call itself healthy, and
  /// whether a Needs attention group sits above it.
  static func quietHeading(allHealthy: Bool, afterAttention: Bool) -> String {
    switch (allHealthy, afterAttention) {
    case (true, false): return Copy.allHealthySection
    case (true, true): return Copy.healthySection
    case (false, false): return Copy.connectionsSection
    case (false, true): return Copy.otherConnectionsSection
    }
  }

  /// The short failure word on a failing connection's panel line.
  static func compactFailure(_ error: MonitorError?) -> String {
    switch error {
    case .provider(_, .missingWatchedBalance): return Copy.compactMissingBalance
    case .provider(_, .keyRejected): return Copy.compactKeyRejected
    case .provider(_, .keyLacksScope): return Copy.compactKeyPermissions
    case .provider(_, .rateLimited): return Copy.compactRateLimited
    case .provider(_, .unreachable): return Copy.compactUnreachable
    case let .provider(_, .httpStatus(code)): return Copy.compactHTTPStatus(code)
    case .provider(_, .notJSON), .provider(_, .missingField): return Copy.compactInvalidResponse
    case .provider(_, .reportedError), .provider(_, .guidance): return Copy.compactProviderError
    case .credentialReadFailed, .credentialMissing: return Copy.compactKeyUnavailable
    case .saveFailed: return Copy.compactSaveFailed
    default: return Copy.compactCheckFailed
    }
  }

  // MARK: Stack window

  /// The stack window's rows matching the search and filter, one group per
  /// connection with the worst connection first (QUO-463).
  public func stackItems(query: String = "", filter: ConnectionFilter = .all) -> [StackItem] {
    ConnectionPresentation.balances(
      local, query: query, filter: filter, failingIDs: failingIDs,
      missingOnly: failingIDs.subtracting(wholeConnectionFailures)
    ).map(StackItem.local)
  }

  public func health(of connection: Connection, row: PoolRow) -> MonitoringHealth {
    if case .offline = health[connection.id] {
      return .offline(lastGood: row.missing ? row.lastGoodAt : connection.lastReading?.checkedAt)
    }
    return .local(connection, row: row, failing: wholeConnectionFailures.contains(connection.id))
  }

  public func health(of item: StackItem) -> MonitoringHealth {
    switch item {
    case let .local(balance):
      return health(of: balance.connection, row: balance.row)
    }
  }
}

/// One stack window row.
public enum StackItem: Identifiable, Sendable {
  case local(PresentedBalance)

  public var id: PoolKey {
    switch self {
    case let .local(item): return item.id
    }
  }

  public var row: PoolRow {
    switch self {
    case let .local(item): return item.row
    }
  }

  /// The catalog's top-up URL.
  public var topupURL: URL? {
    switch self {
    case let .local(item): return item.connection.provider.topupURL
    }
  }

  public var connection: Connection {
    switch self {
    case let .local(item): return item.connection
    }
  }

  public var name: String { connection.name }
}
