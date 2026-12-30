import Foundation
@testable import QuotaCanaryCore
import Testing

// QUO-310: the connection monitoring record end to end. A scripted provider
// fails, the scheduler reports each check to the record, and the record is
// what the panel reads and what decides the notification, across a relaunch.

/// The app's monitoring wiring over saved state: what a launch builds.
@MainActor
private final class MonitoredApp {
  let service: MonitoringService
  let alerts: AlertEvaluator
  let monitor: ConnectionMonitor
  let scheduler: PollScheduler
  let clock = ManualClock(now: t0)

  init(store: ConnectionStore, credentials: CredentialStore, transport: ProviderTransport, center: NotificationCenterLike) {
    let clock = self.clock
    service = MonitoringService(
      credentials: credentials, store: store, transport: transport, now: { clock.now }, makeID: { "conn-1" }
    )
    alerts = AlertEvaluator(service: service, center: center)
    monitor = ConnectionMonitor(service: service, alerts: alerts)
    scheduler = PollScheduler(
      service: service, monitor: monitor, clock: clock, lifecycle: ManualLifecycle(),
      reachability: ScriptedReachability(online: true)
    )
  }

  var shown: BalancesAsShown {
    BalancesAsShown(local: service.connections, health: monitor.health, errors: monitor.messages, lastErrors: monitor.errors)
  }

  func tick(_ count: Int = 1) async {
    for _ in 0..<count {
      clock.advance(by: 900)
      await check()
      await alerts.evaluate()
    }
  }

  func check() async {
    await scheduler.check(.manual)
    await alerts.settle()
  }
}

@MainActor @Suite struct ConnectionMonitorTests {
  @Test(arguments: [
    (ProviderID.hunter, "data.requests.searches.used", #"{"data":{"requests":{"searches":{"available":10000,"used":null},"verifications":{"available":10000,"used":3}}}}"#),
    (.tavily, "account.plan_usage", #"{"account":{"plan_limit":100},"key":{"limit":50,"usage":2}}"#),
    (.tavily, "account.paygo_usage", #"{"account":{"plan_limit":100,"plan_usage":1,"paygo_limit":20}}"#),
    (.apollo, "credit_usage_stats.lead_credit.consumed", #"{"credit_usage_stats":{"lead_credit":{"limit":1000},"export_credit":{"limit":10,"consumed":1}}}"#),
  ])
  func connectRejectsUnreadableUsageEvenWithValidSiblings(provider: ProviderID, field: String, body: String) async throws {
    let keys = InMemoryCredentialStore()
    let app = MonitoredApp(store: InMemoryConnectionStore(), credentials: keys,
      transport: ScriptedTransport([.respond(status: 200, body: body)]), center: FakeNotificationCenter(permission: .allowed))
    await #expect(throws: MonitorError.provider(provider, .missingField(field))) {
      try await app.service.connect(provider: provider, key: secret)
    }
    #expect(app.service.connections.isEmpty)
    #expect(keys.items.isEmpty)
  }

  @Test func restoredHunterSelectionWithoutAnAmountDoesNotTrustTheSibling() async throws {
    let store = InMemoryConnectionStore()
    let keys = InMemoryCredentialStore()
    let center = FakeNotificationCenter(permission: .allowed)
    let body = #"{"data":{"requests":{"verifications":{"available":10000,"used":3}}}}"#
    let wire = ScriptedTransport([.respond(status: 200, body: body)])
    let app = MonitoredApp(store: store, credentials: keys, transport: wire, center: center)
    let balance = PoolBalance(pool: ProviderID.hunter.pools[1], balance: 9997)
    var c = Connection(id: "old", provider: .hunter, name: "Hunter", credentialRef: "old",
      lastReading: Reading(balances: [balance], checkedAt: t0))
    c.watchedCreditTypes = ["searches"]
    try keys.save(secret, ref: c.id)
    try store.save([c])
    try app.service.restore()
    await app.tick(4)
    let row = try #require(app.shown.stackItems().first)
    #expect(row.row.balance == nil)
    #expect(app.shown.health(of: row) == .checkFailed(lastGood: nil))
    #expect(app.shown.freshness(isBusy: false) == .noGoodCheckYet)
    #expect(center.delivered.count == 1)
    try app.service.updateWatched(id: c.id, creditTypes: ["searches", "verifications"])
    try app.service.restore()
    await app.tick(4)
    #expect(app.shown.stackItems(filter: .failing).map(\.id.creditType) == ["searches"])
    #expect(app.service.connections[0].monitoring.consecutiveFailures == 8)
    #expect(center.delivered.count == 1)
    try app.service.updateWatched(id: c.id, creditTypes: ["searches"])
    wire.script([.respond(status: 200, body: hunterFixture)])
    await app.tick()
    #expect(app.shown.failingIDs.isEmpty)
    #expect(app.shown.stackItems().first?.row.status == .unavailable)
    wire.script([.respond(status: 200, body: body)])
    await app.tick(4)
    #expect(app.shown.failingIDs.isEmpty)
    #expect(center.delivered.count == 1)
  }

  @Test(arguments: [true, false])
  func tavilyBadKeyUsageDoesNotBlockPlanUpdates(watchKey: Bool) async throws {
    let center = FakeNotificationCenter(permission: .allowed)
    let wire = ScriptedTransport([
      .respond(status: 200, body: #"{"account":{"plan_limit":1000,"plan_usage":100},"key":{"limit":50,"usage":2}}"#),
      .respond(status: 200, body: #"{"account":{"plan_limit":1000,"plan_usage":200},"key":{"limit":50,"usage":"unknown"}}"#),
    ])
    let app = MonitoredApp(store: InMemoryConnectionStore(), credentials: InMemoryCredentialStore(), transport: wire, center: center)
    let c = try await app.service.connect(provider: .tavily, key: secret)
    try app.service.updateWatched(id: c.id, creditTypes: watchKey ? ["plan", "key"] : ["plan"])
    await app.tick(4)
    let plan = try #require(app.shown.stackItems().first { $0.id.creditType == "plan" })
    #expect(plan.row.balance == 800)
    #expect(app.shown.health(of: plan).isTrusted)
    #expect(app.shown.stackItems(filter: .failing).map(\.id.creditType) == (watchKey ? ["key"] : []))
    #expect(center.delivered.count == (watchKey ? 1 : 0))
    if watchKey { #expect(app.shown.stackItems(filter: .failing).first?.row.balance == 48) }
  }

  @Test func newlyCappedKeyWithNoUsableSampleHasNoInventedAge() async throws {
    let center = FakeNotificationCenter(permission: .allowed)
    let wire = ScriptedTransport([
      .respond(status: 200, body: #"{"account":{"plan_limit":1000,"plan_usage":100},"key":{"limit":null}}"#),
      .respond(status: 200, body: #"{"account":{"plan_limit":1000,"plan_usage":200},"key":{"limit":50}}"#),
    ])
    let app = MonitoredApp(store: InMemoryConnectionStore(), credentials: InMemoryCredentialStore(), transport: wire, center: center)
    try await app.service.connect(provider: .tavily, key: secret)
    await app.tick(4)
    #expect(app.shown.stackItems(filter: .failing).map(\.id.creditType) == ["key"])
    #expect(app.shown.stackItems().first { $0.id.creditType == "plan" }?.row.balance == 800)
    #expect(app.service.connections[0].lastGoodCheck == nil)
    #expect(center.delivered.count == 1)
    wire.script([.respond(status: 200, body: #"{"account":{"plan_limit":1000,"plan_usage":300},"key":{"limit":null}}"#)])
    await app.tick()
    #expect(app.shown.failingIDs.isEmpty)
  }

  @Test func aWatchedApolloExtraThatLosesItsAllowanceIsUnavailable() async throws {
    let center = FakeNotificationCenter(permission: .allowed)
    let wire = ScriptedTransport([
      .respond(status: 200, body: #"{"credit_usage_stats":{"dialer":{"limit":500,"left_over":488},"lead_credit":{"limit":10000,"left_over":9999}}}"#),
      .respond(status: 200, body: #"{"credit_usage_stats":{"dialer":{"limit":0},"unused":{"limit":0},"lead_credit":{"limit":10000,"left_over":9998}}}"#),
    ])
    let app = MonitoredApp(store: InMemoryConnectionStore(), credentials: InMemoryCredentialStore(), transport: wire, center: center)
    let c = try await app.service.connect(provider: .apollo, key: secret)
    try app.service.updateWatched(id: c.id, creditTypes: ["dialer"])
    await app.tick(4)
    #expect(app.shown.stackItems().map(\.row.status) == [.unavailable])
    #expect(app.shown.failingIDs.isEmpty)
    #expect(center.delivered.isEmpty)
    #expect(!app.service.connections[0].allPoolRows.contains { $0.key.creditType == "unused" })
    wire.script([.respond(status: 200, body: #"{"credit_usage_stats":{"lead_credit":{"limit":10000,"left_over":9996}}}"#)])
    await app.tick(4)
    #expect(app.shown.stackItems().map(\.row.status) == [.unavailable])
    #expect(app.shown.failingIDs.isEmpty)
    #expect(center.delivered.isEmpty)
  }

  @Test func anApolloPlanWithNoRemainingAllowancesDoesNotStartAnOutage() async throws {
    let center = FakeNotificationCenter(permission: .allowed)
    let wire = ScriptedTransport([
      .respond(status: 200, body: #"{"credit_usage_stats":{"lead_credit":{"limit":10000,"left_over":9999}}}"#),
      .respond(status: 200, body: #"{"credit_usage_stats":{"lead_credit":{"limit":0}}}"#),
    ])
    let app = MonitoredApp(store: InMemoryConnectionStore(), credentials: InMemoryCredentialStore(), transport: wire, center: center)
    try await app.service.connect(provider: .apollo, key: secret)
    await app.tick(4)
    #expect(app.shown.stackItems().first { $0.id.creditType == "lead_credit" }?.row.status == .unavailable)
    #expect(app.shown.failingIDs.isEmpty)
    #expect(center.delivered.isEmpty)
  }

  @Test func acceptedAlertDuringLossStillCountsWhenTheSameBalanceReturns() async throws {
    let center = FakeNotificationCenter(permission: .allowed)
    let both: ScriptedTransport.Step = .respond(status: 200, body: #"{"data":{"requests":{"searches":{"available":10000,"used":9920},"verifications":{"available":10000,"used":10}}}}"#)
    let wire = ScriptedTransport([both,
      .respond(status: 200, body: #"{"data":{"requests":{"verifications":{"available":10000,"used":20}}}}"#), both])
    let app = MonitoredApp(store: InMemoryConnectionStore(), credentials: InMemoryCredentialStore(), transport: wire, center: center)
    let c = try await app.service.connect(provider: .hunter, key: secret)
    center.holdDeliveries = true
    let alert = Task { await app.alerts.evaluate() }
    await yieldUntil { center.heldCount == 1 }
    try await app.service.refresh(id: c.id)
    center.holdDeliveries = false
    center.releaseHeld()
    await alert.value
    #expect(app.service.connections[0].alertMark(for: "searches") == .critical)
    await app.tick()
    #expect(center.delivered.count == 1)
  }

  @Test func aLaterKeychainFailureAlsoAffectsThePreviouslyFreshSibling() async throws {
    let keys = InMemoryCredentialStore()
    let wire = ScriptedTransport([
      .respond(status: 200, body: #"{"data":{"requests":{"searches":{"available":10000,"used":10},"verifications":{"available":10000,"used":2}}}}"#),
      .respond(status: 200, body: #"{"data":{"requests":{"verifications":{"available":10000,"used":3}}}}"#),
    ])
    let app = MonitoredApp(store: InMemoryConnectionStore(), credentials: keys, transport: wire,
      center: FakeNotificationCenter(permission: .allowed))
    let c = try await app.service.connect(provider: .hunter, key: secret)
    await app.tick()
    #expect(app.shown.stackItems(filter: .failing).count == 1)
    keys.failing = true
    await app.tick()
    let sibling = try #require(app.shown.stackItems().first { $0.id.creditType == "verifications" })
    #expect(!app.shown.health(of: sibling).isTrusted)
    #expect(app.shown.stackItems(filter: .failing).count == 2)
    let fresh = try #require(ConnectionPresentation.balances([app.service.connections[0]]).first { $0.id == sibling.id })
    #expect(app.monitor.record(for: fresh).error == .credentialReadFailed)
    #expect(app.monitor.record(for: fresh).message == MonitorError.credentialReadFailed.message)
    #expect(app.monitor.record(for: c.id).streak.consecutiveFailures == 1)
    keys.failing = false
    await app.tick()
    #expect(app.shown.stackItems(filter: .failing).count == 1)
    #expect(app.monitor.record(for: fresh).message == nil)
    app.monitor.removeFailed(id: c.id, error: MonitorError.credentialDeleteFailed)
    #expect(app.monitor.record(for: fresh).error == .credentialDeleteFailed)
    #expect(!app.shown.health(of: sibling).isTrusted)
  }

  @Test func aMissingWatchedProjectStaysVisibleAcrossRestartUntilItReturns() async throws {
    let store = InMemoryConnectionStore()
    let credentials = InMemoryCredentialStore()
    let center = FakeNotificationCenter(permission: .allowed)
    let wire = ScriptedTransport([])
    let both: ScriptedTransport.Step = .respond(status: 200, body: #"{"projects":[{"project_id":"a","name":"A"},{"project_id":"b","name":"B"}]}"#)
    let reversed: ScriptedTransport.Step = .respond(status: 200, body: #"{"projects":[{"project_id":"b","name":"B"},{"project_id":"a","name":"A"}]}"#)
    let onlyB: ScriptedTransport.Step = .respond(status: 200, body: #"{"projects":[{"project_id":"b","name":"B"}]}"#)
    let funds: ScriptedTransport.Step = .respond(status: 200, body: #"{"balances":[{"units":"usd","amount":51}]}"#)
    let other: ScriptedTransport.Step = .respond(status: 200, body: #"{"balances":[{"units":"usd","amount":65}]}"#)
    wire.script([both, funds, other])
    var app = MonitoredApp(store: store, credentials: credentials, transport: wire, center: center)
    let c = try await app.service.connect(provider: .deepgram, key: secret)
    try app.service.updateWatched(id: c.id, creditTypes: ["project:a"])
    for attempt in 1...4 {
      wire.script([onlyB, other])
      app.clock.advance(by: 900)
      await app.check()
      if attempt == 3 {
        app = MonitoredApp(store: store, credentials: credentials, transport: wire, center: center)
        app.clock.advance(by: 3 * 900)
        try app.service.restore()
      }
      let shown = app.shown
      #expect(shown.stackItems().map(\.id.creditType) == ["project:a"])
      #expect(shown.stackItems().first?.row.pool.label == "A")
      #expect(shown.stackItems().first?.row.balance == 51)
      #expect(shown.freshness(isBusy: false) == .lastGood(t0))
      #expect(shown.failingIDs == [c.id])
      #expect(shown.panel.attention.count == 2)
      #expect(shown.birdSeverity == (attempt >= 3 ? .low : .none))
    }
    #expect(center.delivered.map(\.id) == ["quotacanary.monitor.conn-1.failures"])
    wire.script([onlyB, other])
    await #expect(throws: MonitorError.provider(.deepgram, .missingWatchedBalance)) {
      try await app.service.replaceKey(id: c.id, key: "synthetic-replacement")
    }
    #expect(try credentials.read(ref: c.credentialRef) == secret)
    #expect(app.shown.stackItems().first?.row.balance == 51)
    #expect(app.service.connections[0].monitoring.failureAlertSent)
    wire.script([reversed, other, funds])
    app.clock.advance(by: 900)
    await app.check()
    #expect(app.shown.failingIDs.isEmpty)
    #expect(app.shown.birdSeverity == .none)
    #expect(app.shown.stackItems().first?.row.balance == 51)
    #expect(app.shown.panel.quiet.count == 1)

    // A deleted project remains selectable until the user stops watching it.
    for _ in 1...3 {
      wire.script([onlyB, other])
      app.clock.advance(by: 900)
      await app.check()
    }
    #expect(center.delivered.count == 2)
    let changed = try app.service.updateWatched(id: c.id, creditTypes: ["project:b"])
    #expect(changed.poolRows.map(\.balance) == [65])
    #expect(app.shown.failingIDs.isEmpty)
    #expect(app.shown.birdSeverity == .none)
    wire.script([onlyB, other])
    app.clock.advance(by: 900)
    await app.check()
    #expect(app.shown.failingIDs.isEmpty)
    try app.service.remove(id: c.id)
    #expect(try store.load().isEmpty)
  }

  @Test func partialHunterChecksKeepTheMissingAgeAndRecordOnlyFreshSiblings() async throws {
    let both: ScriptedTransport.Step = .respond(status: 200, body: #"{"data":{"requests":{"searches":{"available":10000,"used":9920},"verifications":{"available":10000,"used":10}}}}"#)
    let partial: ScriptedTransport.Step = .respond(status: 200, body: #"{"data":{"requests":{"verifications":{"available":10000,"used":20}}}}"#)
    let center = FakeNotificationCenter(permission: .allowed)
    let wire = ScriptedTransport([both])
    let app = MonitoredApp(store: InMemoryConnectionStore(), credentials: InMemoryCredentialStore(), transport: wire, center: center)
    let c = try await app.service.connect(provider: .hunter, key: secret)
    try app.service.updateWatched(id: c.id, creditTypes: ["searches"])
    await app.alerts.evaluate()
    wire.script([partial])
    await app.tick(4)
    #expect(app.shown.freshness(isBusy: false) == .lastGood(t0))
    #expect(app.shown.stackItems().first?.row.balance == 80)
    #expect(center.delivered.count == 2)
    try app.service.updateWatched(id: c.id, creditTypes: ["searches", "verifications"])
    app.clock.advance(by: 900)
    await app.check()
    let shown = app.shown
    let stale = try #require(shown.stackItems().first { $0.id.creditType == "searches" })
    let fresh = try #require(shown.stackItems().first { $0.id.creditType == "verifications" })
    #expect(shown.health(of: stale) == .checkFailed(lastGood: t0))
    #expect(shown.health(of: fresh) == .current(checkedAt: app.clock.now))
    #expect(shown.stackItems(filter: .failing).map(\.id) == [stale.id])
    #expect(stale.row.balance == 80)
    #expect(fresh.row.balance == 9980)
    #expect(app.service.history(for: stale.id).map(\.balance) == [80])
    #expect(app.service.history(for: fresh.id).last?.balance == 9980)
    #expect(app.monitor.record(for: c.id).streak.consecutiveFailures == 5)
    #expect(center.delivered.count == 2)
    wire.script([both])
    app.clock.advance(by: 900)
    await app.check()
    await app.alerts.evaluate()
    #expect(app.shown.failingIDs.isEmpty)
    #expect(center.delivered.count == 2)
  }

  @Test func aFreshSiblingCanAlertWithoutPagingOnTheMissingCachedValue() async throws {
    let center = FakeNotificationCenter(permission: .allowed)
    let app = MonitoredApp(
      store: InMemoryConnectionStore(), credentials: InMemoryCredentialStore(),
      transport: ScriptedTransport([
        .respond(status: 200, body: #"{"data":{"requests":{"searches":{"available":10000,"used":9920},"verifications":{"available":10000,"used":1}}}}"#),
        .respond(status: 200, body: #"{"data":{"requests":{"searches":{"available":10000,"used":null},"verifications":{"available":10000,"used":9990}}}}"#),
      ]), center: center
    )
    let c = try await app.service.connect(provider: .hunter, key: secret)
    app.clock.advance(by: 900)
    await app.check()
    await app.alerts.evaluate()
    #expect(center.delivered.map(\.target) == [NotificationTarget(connectionID: c.id, creditType: "verifications")])
    #expect(app.shown.stackItems(filter: .failing).map(\.id.creditType) == ["searches"])
  }

  @Test func hiddenOrUnavailablePoolsDoNotCauseCoverageWarnings() async throws {
    for (initial, choice) in [(hunterFixture, ["searches", "verifications"]),
      (#"{"data":{"requests":{"searches":{"available":10000,"used":9920},"verifications":{"available":10000,"used":1}}}}"#, ["verifications"])] {
      let center = FakeNotificationCenter(permission: .allowed)
      let app = MonitoredApp(
        store: InMemoryConnectionStore(), credentials: InMemoryCredentialStore(),
        transport: ScriptedTransport([
          .respond(status: 200, body: initial),
          .respond(status: 200, body: #"{"data":{"requests":{"verifications":{"available":10000,"used":1}}}}"#),
        ]), center: center
      )
      let c = try await app.service.connect(provider: .hunter, key: secret)
      try app.service.updateWatched(id: c.id, creditTypes: choice)
      await app.tick(4)
      #expect(app.shown.failingIDs.isEmpty)
      #expect(app.shown.birdSeverity == .none)
      #expect(center.delivered.isEmpty)
    }
  }

  @Test func unreadableUsageCannotRecoverOrRearmACriticalBalance() async throws {
    let store = InMemoryConnectionStore()
    let center = FakeNotificationCenter(permission: .allowed)
    let low: ScriptedTransport.Step = .respond(status: 200, body: #"{"data":{"total_credits":100,"total_usage":98}}"#)
    let topUp: ScriptedTransport.Step = .respond(status: 200, body: #"{"data":{"total_credits":200,"total_usage":98}}"#)
    let outage: ScriptedTransport.Step = .respond(status: 503, body: "{}")
    let malformed: ScriptedTransport.Step = .respond(status: 200, body: #"{"data":{"total_credits":100,"total_usage":"unknown"}}"#)
    let app = MonitoredApp(
      store: store, credentials: InMemoryCredentialStore(),
      transport: ScriptedTransport([low, outage, outage, outage, malformed, low, topUp, low]), center: center
    )
    let connection = try await app.service.connect(provider: .openrouter, key: secret)
    let key = try #require(connection.poolRows.first?.key)
    await app.alerts.evaluate()
    await app.tick(4)
    let saved = try #require(try store.load().first)
    #expect(saved.lastReading == connection.lastReading)
    #expect(saved.monitoring.consecutiveFailures == 4)
    #expect(app.monitor.health[connection.id] == .failed(lastSuccess: t0, attempted: true))
    #expect(app.service.history(for: key).map(\.balance) == [2])
    #expect(app.alerts.attempts.map(\.severity) == [.critical])
    #expect(center.delivered.count == 2) // Critical and the provider outage.
    for expected in [1, 1, 2] {
      app.clock.advance(by: 900)
      await app.check()
      await app.alerts.evaluate()
      #expect(app.alerts.attempts.count == expected)
      #expect(app.monitor.record(for: connection.id).streak.consecutiveFailures == 0)
    }
    #expect(app.service.history(for: key).map(\.balance) == [2, 2, 102, 2])
    #expect(center.delivered.count == 3)
  }

  /// A connection that leaves the service (removed, moved, erased) takes its
  /// record with it; nobody calls `forget` after a removal (QUO-311).
  @Test func aRemovedConnectionsRecordGoesWithIt() async throws {
    let app = MonitoredApp(
      store: InMemoryConnectionStore(), credentials: InMemoryCredentialStore(),
      transport: ScriptedTransport([ok, .respond(status: 500, body: "{}")]), center: FakeNotificationCenter(permission: .allowed)
    )
    try await app.service.connect(provider: .openrouter, key: "k-SYNTHETIC")
    await app.check()
    #expect(app.monitor.record(for: "conn-1").message != nil)

    try app.service.remove(id: "conn-1")
    let record = app.monitor.record(for: "conn-1")
    #expect(record.health == nil && record.error == nil && record.message == nil)
  }

  @Test func threeFailedChecksAcrossARelaunchMakeAStreakOfThreeAndOneNotification() async throws {
    let store = InMemoryConnectionStore()
    let credentials = InMemoryCredentialStore()
    let transport = ScriptedTransport([ok, .respond(status: 500, body: "{}")])
    let center = FakeNotificationCenter(permission: .allowed)
    var app = MonitoredApp(store: store, credentials: credentials, transport: transport, center: center)
    try await app.service.connect(provider: .openrouter, key: secret)
    await app.check()
    await app.check()
    #expect(app.monitor.record(for: "conn-1").streak.consecutiveFailures == 2)

    // Quit and relaunch: only what was saved survives.
    app = MonitoredApp(store: store, credentials: credentials, transport: transport, center: center)
    try app.service.restore()
    await app.check()

    let record = app.monitor.record(for: "conn-1")
    #expect(record.streak.consecutiveFailures == 3)
    #expect(record.health == .failed(lastSuccess: t0, attempted: true))
    #expect(record.error == .provider(.openrouter, .httpStatus(500)))
    #expect(record.message == Copy.checkHTTPStatus("OpenRouter", 500))
    #expect(record.lastCheck?.status == 500)
    #expect(center.delivered.map(\.id) == ["quotacanary.monitor.conn-1.failures"])
    #expect(center.delivered.first?.body == Copy.monitorFailuresBody(3, Copy.reasonProviderError("OpenRouter")))
    #expect(app.monitor.record(for: "conn-1").streak.failureAlertSent)

    // The fourth failure counts but never repeats the notification.
    await app.check()
    #expect(app.monitor.record(for: "conn-1").streak.consecutiveFailures == 4)
    #expect(center.delivered.count == 1)
  }
}
