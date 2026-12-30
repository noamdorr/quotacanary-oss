import Combine
import Foundation
import Observation

// The connection monitoring record (QUO-310): one per local connection,
// everything the app knows about how its checks are going. The scheduler
// decides when a check runs and how it ended; `checkFinished` is the one place
// that outcome lands. The panel, the stack window, diagnostics and the alert
// evaluator read the record; none of them rebuilds it.

/// How one local connection's checks are going.
public struct ConnectionMonitoringRecord: Equatable, Sendable {
  /// Freshness from the scheduler (QUO-132). In memory; nil until this
  /// launch has a result.
  public var health: ConnectionHealth?
  /// The latest failed check, or a failed remove. In memory.
  public var error: MonitorError?
  /// What the panel says about `error`: what happened and what to do.
  public var message: String?
  /// The failure streak and which incident alerts went out (QUO-133).
  /// Persisted on `Connection.monitoring`, so a relaunch keeps it.
  public var streak: MonitoringState
  /// The redacted provider call, when relevant to this check (QUO-279).
  public var lastCheck: CheckRecord?
}

extension Connection {
  /// A later Keychain, save or remove error concerns the whole connection.
  /// Those errors don't advance the persisted provider failure streak.
  func onlyMissingBalances(error: MonitorError?, message: String?) -> Bool {
    if let error { return error == .provider(provider, .missingWatchedBalance) }
    return message == nil && hasMissingBalances &&
      (monitoring.lastCheckMissedBalance || monitoring.consecutiveFailures == 0)
  }
}

/// Owns the monitoring records and the only way they change.
@MainActor
@Observable
public final class ConnectionMonitor {
  public private(set) var health: [String: ConnectionHealth] = [:]
  /// The error behind each connection's message, for diagnostics.
  public private(set) var errors: [String: MonitorError] = [:]
  /// What the panel says under each connection whose last check (or remove) failed.
  public private(set) var messages: [String: String] = [:]

  private let service: MonitoringService
  private let alerts: AlertEvaluator?
  /// Set by the scheduler that reports into this monitor.
  weak var scheduler: PollScheduler?
  private var pruning: AnyCancellable?

  public init(service: MonitoringService, alerts: AlertEvaluator? = nil) {
    self.service = service
    self.alerts = alerts
    alerts?.monitor = self
    // A connection that is gone (removed or erased) has
    // no record to show; whoever removed it never cleans up here (QUO-311).
    pruning = service.connectionsChanged.sink { [weak self] connections in
      self?.prune(keeping: Set(connections.map(\.id)))
      // A relaunch may be offline. Restore the reason alongside the cue.
      for connection in connections where self?.errors[connection.id] == nil {
        if let incident = connection.monitoring.localIncident {
          self?.errors[connection.id] = incident.cause.error
          self?.messages[connection.id] = incident.message
        }
      }
      // A watch edit can resolve partial coverage without a network request.
      for connection in connections where self?.errors[connection.id] == .provider(connection.provider, .missingWatchedBalance)
        && !connection.hasMissingBalances && connection.monitoring.consecutiveFailures == 0 {
        self?.forget(id: connection.id)
        self?.alerts?.incidentEnded(id: connection.id)
      }
    }
  }

  public func record(for id: String) -> ConnectionMonitoringRecord {
    ConnectionMonitoringRecord(
      health: health[id], error: errors[id], message: messages[id],
      streak: service.connections.first { $0.id == id }?.monitoring ?? MonitoringState(),
      // A local error can precede any request. Keep the previous HTTP
      // result in diagnostics without presenting it as this failure.
      lastCheck: errors[id].flatMap(LocalCheckIncident.Cause.init) == nil ? service.lastChecks[id] : nil
    )
  }

  /// Hide the gap on fresh siblings only while that gap is the sole error.
  public func record(for balance: PresentedBalance) -> ConnectionMonitoringRecord {
    let connection = balance.connection
    var record = record(for: connection.id)
    if !balance.row.missing && connection.onlyMissingBalances(error: record.error, message: record.message) {
      if case .offline = record.health {
        record.health = .offline(lastSuccess: connection.lastReading?.checkedAt)
      } else {
        record.health = connection.lastReading.map { .ok(lastSuccess: $0.checkedAt) }
      }
      record.error = nil
      record.message = nil
    }
    return record
  }

  /// The redacted last provider call per connection, for diagnostics.
  public var lastChecks: [String: CheckRecord] { service.lastChecks }

  // MARK: Changes

  /// A finished check of a still-connected connection, as the scheduler
  /// decided it. Shows at once in the panel; an attempted failure counts
  /// toward the streak and may notify; a success ends the incident. Sleep,
  /// offline and a local outage never advance the provider streak.
  public func checkFinished(id: String, health outcome: ConnectionHealth, error: MonitorError?) {
    update(id, health: outcome, error: error)
    guard let before = service.connections.first(where: { $0.id == id })?.monitoring else { return }
    switch outcome {
    case .ok:
      alerts?.incidentEnded(id: id)
      try? service.updateMonitoring(id: id, MonitoringState())
      // A restored reading is only a cache. Evaluate after the check lands,
      // including when a fixed clock gives both readings the same timestamp.
      alerts?.schedule([id])
    case .failed(_, attempted: true):
      guard let error, let reason = CheckFailureReason(error) else { return }
      var counted = before
      counted.lastCheckMissedBalance = reason == .missingWatchedBalance
      counted.consecutiveFailures += 1
      try? service.updateMonitoring(id: id, counted)
      // Decide on what was saved: if the save failed, nothing moved.
      guard let saved = service.connections.first(where: { $0.id == id }) else { return }
      alerts?.checkFailed(saved, reason: reason)
      if reason == .missingWatchedBalance { alerts?.schedule([id]) }
    case .failed(_, attempted: false):
      guard let error, let cause = LocalCheckIncident.Cause(error) else { return }
      let incident = LocalCheckIncident(cause: cause, previous: before.localIncident)
      messages[id] = incident.message
      service.updateLocalIncident(id: id, incident)
      if incident.stopped && !incident.sent { alerts?.localCheckFailed(id: id, incident: incident) }
    case .offline, .checking:
      return
    }
  }

  /// A new key was verified and its reading saved by the service: the old
  /// key's incident, error and any check still
  /// running on it are over.
  public func keyReplaced(id: String) {
    errors[id] = nil
    messages[id] = nil
    alerts?.incidentEnded(id: id)
    scheduler?.retire(id: id)
  }

  /// Remove failed: the reason shows under the connection until its next check.
  public func removeFailed(id: String, error: Error) {
    errors[id] = error as? MonitorError
    messages[id] = (error as? MonitorError)?.message ?? Copy.saveFailed
  }

  /// The connection is gone (removed or erased): nothing to show.
  public func forget(id: String) {
    health[id] = nil
    errors[id] = nil
    messages[id] = nil
  }

  private func prune(keeping ids: Set<String>) {
    // Most changes are readings, not removals: nothing to do unless a recorded id is gone.
    let recorded = Set(health.keys).union(errors.keys).union(messages.keys)
    for id in recorded where !ids.contains(id) {
      forget(id: id)
    }
  }

  /// Erase from this Mac (QUO-297): first run again.
  public func forgetAll() {
    health = [:]
    errors = [:]
    messages = [:]
  }

  /// Health from the scheduler. `.checking` and offline keep the last error
  /// on screen until a check answers (QUO-446); success clears it.
  func update(_ id: String, health state: ConnectionHealth, error: MonitorError? = nil) {
    health[id] = state
    switch state {
    case .checking, .offline:
      return
    case .ok:
      errors[id] = nil
      messages[id] = nil
    case .failed:
      errors[id] = error
      messages[id] = error?.checkFailureMessage ?? Copy.saveFailed
    }
  }
}
