import Foundation
@testable import QuotaCanaryCore
import Testing

// QUO-133: failure counting, monitoring notifications, and what never counts.
// Driven end to end: scripted provider -> MonitoringService -> PollScheduler
// -> ConnectionMonitor -> AlertEvaluator -> fake notification center, over a saved state file.

private let fifteen = PollScheduler.nominalInterval
private func http(_ code: Int, _ body: String = "{}") -> ScriptedTransport.Step {
  .respond(status: code, body: body)
}

@MainActor
private final class HealthHarness {
  let clock = ManualClock(now: t0)
  let lifecycle = ManualLifecycle()
  let reachability = ScriptedReachability(online: true)
  let credentials = InMemoryCredentialStore()
  let store = InMemoryConnectionStore()
  let center: FakeNotificationCenter
  let transport: ProviderTransport
  private(set) var service: MonitoringService!
  private(set) var scheduler: PollScheduler!
  private(set) var monitor: ConnectionMonitor!
  private(set) var alerts: AlertEvaluator!
  private let ids = IDCounter()

  init(transport: ProviderTransport, permission: NotificationPermission = .allowed) {
    self.transport = transport
    center = FakeNotificationCenter(permission: permission)
    build()
  }

  convenience init(_ steps: [ScriptedTransport.Step], permission: NotificationPermission = .allowed) {
    self.init(transport: ScriptedTransport(steps), permission: permission)
  }

  /// A fresh service, scheduler and coordinator over the same saved state:
  /// what a quit and relaunch looks like.
  private func build() {
    let clock = clock
    service = MonitoringService(
      credentials: credentials, store: store, transport: transport, now: { clock.now },
      makeID: { [ids] in ids.next() }
    )
    alerts = AlertEvaluator(service: service, center: center)
    monitor = ConnectionMonitor(service: service, alerts: alerts)
    scheduler = PollScheduler(
      service: service, monitor: monitor, clock: clock, lifecycle: lifecycle, reachability: reachability
    )
  }

  func relaunch() throws {
    build()
    try service.restore()
  }

  var scripted: ScriptedTransport { transport as! ScriptedTransport }

  @discardableResult
  func connect(_ provider: ProviderID = .openrouter) async throws -> String {
    try await service.connect(provider: provider, key: secret).id
  }

  /// One manual check of everything, then any notification it caused.
  func check() async {
    await scheduler.check(.manual)
    await alerts.settle()
  }

  func state(_ id: String = "conn-1") -> MonitoringState {
    service.connections.first { $0.id == id }!.monitoring
  }

  var shown: BalancesAsShown {
    BalancesAsShown(local: service.connections, health: monitor.health, errors: monitor.messages, lastErrors: monitor.errors)
  }

  var sent: [AlertNotification] { center.delivered.filter { $0.id.hasPrefix("quotacanary.monitor.") } }
}

@MainActor @Suite struct MonitoringHealthTests {
  @Test(arguments: [true, false])
  func sustainedLocalFailureWarnsOnceAndRearms(keychain: Bool) async throws {
    let fifty = http(200, #"{"data":{"total_credits":100,"total_usage":50}}"#)
    let two = http(200, #"{"data":{"total_credits":100,"total_usage":98}}"#)
    let h = HealthHarness([fifty, two])
    h.scheduler.start()
    let id = try await h.connect()
    h.credentials.failing = keychain
    h.store.failSaves = !keychain
    let expected: MonitorError = keychain ? .credentialReadFailed : .saveFailed

    for tick in 1...(keychain ? 8 : 4) {
      await h.advance(fifteen)
      let shown = h.shown
      #expect(h.state().consecutiveFailures == 0)
      #expect(h.monitor.errors[id] == expected)
      #expect(shown.panel.attention.map(\.id) == ["local-failure:" + id])
      let item = try #require(shown.stackItems(filter: .failing).first)
      #expect(item.row.balance == 50)
      #expect(shown.health(of: item) == .checkFailed(lastGood: t0))
      #expect(shown.birdSeverity == (tick < 3 ? .none : .low))
      #expect(shown.birdAccessibility.contains(Copy.birdChecksStopped(1)) == (tick >= 3))
      #expect(h.center.delivered.count == (tick < 3 ? 0 : 1))
    }
    let alert = try #require(h.sent.first)
    #expect(alert.target == NotificationTarget(connectionID: id))
    #expect(alert.title == "OpenRouter")
    #expect(alert.body == (keychain ? Copy.monitorKeychain : Copy.monitorStorage))
    #expect(h.monitor.record(for: id).message == alert.body)
    #expect(h.monitor.record(for: id).lastCheck == nil)
    #expect(h.monitor.lastChecks[id]?.status == 200)
    guard case let .localFailure(line) = h.shown.panel.attention.first else {
      Issue.record("Missing panel failure")
      return
    }
    #expect(line.reason == alert.body)
    #expect(line.detail == (keychain ? Copy.compactKeyUnavailable : Copy.compactSaveFailed))
    #expect(!alert.body.contains(secret) && !alert.body.contains("$"))
    #expect(try h.store.load().first?.lastReading?.checkedAt == t0)

    h.credentials.failing = false
    h.store.failSaves = false
    await h.advance(fifteen)
    #expect(h.shown.stoppedIDs.isEmpty && h.shown.failingIDs.isEmpty)
    #expect(h.shown.stackItems().first?.row.balance == 2)
    #expect(h.shown.birdSeverity == .critical)
    h.credentials.failing = keychain
    h.store.failSaves = !keychain
    for _ in 1...3 { await h.advance(fifteen) }
    #expect(h.shown.stoppedIDs == [id])
    #expect(h.shown.birdSeverity == .critical)
    #expect(h.sent.count == 2)
  }

  @Test func missingKeySurvivesRelaunchAndReplacementStartsFresh() async throws {
    let h = HealthHarness([ok])
    let id = try await h.connect()
    try h.credentials.delete(ref: id)
    for _ in 1...2 { await h.check() }
    try h.relaunch()
    await h.check()
    #expect(h.sent.map(\.body) == [Copy.monitorMissingKey])
    try h.relaunch()
    h.reachability.isOnline = false
    await h.check()
    #expect(h.shown.stoppedIDs == [id])
    #expect(h.monitor.record(for: id).message == Copy.monitorMissingKey)
    #expect(h.monitor.errors[id]?.offersKeyReplacement == true)
    h.reachability.isOnline = true
    await h.check()
    #expect(h.sent.count == 1)

    try await h.service.replaceKey(id: id, key: "replacement-fixture")
    h.monitor.keyReplaced(id: id)
    #expect(h.shown.stoppedIDs.isEmpty)
    #expect(h.monitor.messages[id] == nil)
    #expect(try h.store.load().first?.monitoring == MonitoringState())
  }

  @Test func sleepingAndOfflineDoNotUseUpLocalGraceOrClearTheCue() async throws {
    let h = HealthHarness([ok])
    h.scheduler.start()
    let id = try await h.connect()
    h.credentials.failing = true
    await h.advance(fifteen)
    h.lifecycle.emit(.willSleep)
    await h.advance(8 * 3600)
    h.reachability.isOnline = false
    h.lifecycle.emit(.reachabilityChanged(online: false))
    h.lifecycle.emit(.didWake)
    await h.advance(4 * fifteen)
    h.reachability.isOnline = true
    h.lifecycle.emit(.reachabilityChanged(online: true))
    await h.scheduler.settle()
    await h.alerts.settle()
    #expect(h.sent.isEmpty && h.shown.stoppedIDs.isEmpty)
    await h.advance(fifteen)
    #expect(h.sent.map(\.body) == [Copy.monitorKeychain])
    h.reachability.isOnline = false
    h.lifecycle.emit(.reachabilityChanged(online: false))
    await h.advance(3 * fifteen)
    #expect(h.shown.stoppedIDs == [id])
    #expect(h.monitor.messages[id] == Copy.monitorKeychain)
    #expect(h.sent.count == 1)
  }

  @Test func aWriteFailureAcrossSleepDoesNotCount() async throws {
    let wire = GatedTransport()
    let h = HealthHarness(transport: wire)
    let reply = HTTPResponse(status: 200, body: Data(SyntheticBodies.openRouter.utf8))
    let connecting = Task { try await h.connect() }
    await yieldUntil { wire.pending == 1 }
    wire.answer(at: 0, with: .success(reply))
    let id = try await connecting.value
    h.store.failSaves = true
    h.scheduler.request(.manual)
    await yieldUntil { wire.pending == 1 }
    h.scheduler.handle(.willSleep)
    wire.answer(at: 0, with: .success(reply))
    await h.scheduler.settle()
    #expect(h.monitor.health[id] == .offline(lastSuccess: t0))
    #expect(h.state() == MonitoringState())
  }

  @Test func unsavableWarningRetriesUntilAcceptedAndDoesNotReviveAfterRecovery() async throws {
    let h = HealthHarness([ok], permission: .denied)
    let id = try await h.connect()
    h.store.failSaves = true
    for _ in 1...3 { await h.check() }
    #expect(h.alerts.problem == .notSubmitted(.denied))
    #expect(h.shown.stoppedIDs == [id])
    #expect(h.center.deliverCalls == 0)
    h.center.permission = .allowed
    h.center.failDeliveries = true
    await h.check()
    #expect(h.alerts.problem == .failed)
    h.center.failDeliveries = false
    h.center.holdDeliveries = true
    await h.scheduler.check(.manual)
    await yieldUntil { h.center.heldCount == 1 }
    await h.scheduler.check(.manual)
    #expect(h.center.deliverCalls == 2)

    // A second outage starts before the previous handoff completes.
    h.store.failSaves = false
    await h.scheduler.check(.manual)
    #expect(h.alerts.problem == nil)
    h.store.failSaves = true
    for _ in 1...2 { await h.scheduler.check(.manual) }
    h.center.holdDeliveries = false
    h.center.releaseHeld()
    await h.alerts.settle()
    await h.check()
    await h.check()
    #expect(h.sent.map(\.body) == [Copy.monitorStorage, Copy.monitorStorage])
    #expect(h.alerts.problem == nil)
  }

  @Test func localOutageDoesNotAdvanceOrResetAnExistingProviderStreak() async throws {
    let h = HealthHarness([ok, http(500)])
    try await h.connect()
    for _ in 1...2 { await h.check() }
    h.credentials.failing = true
    for _ in 1...3 { await h.check() }
    #expect(h.state().consecutiveFailures == 2)
    #expect(h.sent.map(\.body) == [Copy.monitorKeychain])
    h.credentials.failing = false
    await h.check()
    #expect(h.state().consecutiveFailures == 3)
    #expect(h.sent.last?.body == Copy.monitorFailuresBody(3, Copy.reasonProviderError("OpenRouter")))
    h.scripted.script([ok])
    await h.check()
    #expect(h.state() == MonitoringState())
  }

  @Test func failuresOneThroughFourNotifyOnceAtTheThird() async throws {
    let h = HealthHarness([ok, http(500)])
    try await h.connect()
    for n in 1...4 {
      await h.check()
      // Visible at once, stale reading kept and dated, reason is not "bad key".
      #expect(h.monitor.health["conn-1"] == .failed(lastSuccess: t0, attempted: true))
      #expect(h.monitor.errors["conn-1"]?.checkFailureMessage == Copy.checkHTTPStatus("OpenRouter", 500))
      #expect(h.service.connections[0].lastReading?.balances.first?.balance == 12.5)
      #expect(h.state().consecutiveFailures == n)
      #expect(h.sent.count == (n >= 3 ? 1 : 0))
    }
    let alert = try #require(h.sent.first)
    #expect(alert.id == "quotacanary.monitor.conn-1.failures")
    #expect(alert.title == "OpenRouter")
    #expect(alert.body == Copy.monitorFailuresBody(3, Copy.reasonProviderError("OpenRouter")))
    #expect(h.state().failureAlertSent)
    #expect(try h.store.load()[0].monitoring.consecutiveFailures == 4)
  }

  @Test func successResetsAndASeparateOutageNotifiesAgain() async throws {
    let h = HealthHarness([ok, .fail])
    try await h.connect()
    for _ in 1...3 { await h.check() }
    #expect(h.sent.count == 1)

    h.scripted.script([ok])
    await h.check()
    #expect(h.state() == MonitoringState())
    #expect(h.monitor.health["conn-1"] == .ok(lastSuccess: t0))

    h.scripted.script([.fail])
    await h.check()
    await h.check()
    #expect(h.sent.count == 1)
    await h.check()
    #expect(h.sent.count == 2)
    #expect(h.sent[1].body == Copy.monitorFailuresBody(3, Copy.reasonUnreachable("OpenRouter")))
  }

  @Test func offlineTimerTicksAndSleepNeverCount() async throws {
    let h = HealthHarness([ok, .fail])
    try await h.connect()
    h.scheduler.start()
    await h.scheduler.settle()
    await h.check()
    #expect(h.state().consecutiveFailures == 2) // launch + manual, both attempted

    // Offline: manual and timer checks are skipped, not failures.
    h.reachability.isOnline = false
    h.lifecycle.emit(.reachabilityChanged(online: false))
    await h.check()
    await h.advance(fifteen * 4)
    #expect(h.state().consecutiveFailures == 2)

    // Back online, then a night asleep: nothing is attempted while asleep.
    h.reachability.isOnline = true
    h.scripted.script([ok])
    h.lifecycle.emit(.reachabilityChanged(online: true))
    await h.scheduler.settle()
    #expect(h.state().consecutiveFailures == 0) // the reconnect check succeeded
    h.scripted.script([.fail])
    await h.check()
    let requestsBeforeSleep = h.scripted.requests.count
    h.lifecycle.emit(.willSleep)
    await h.advance(8 * 3600)
    #expect(h.scripted.requests.count == requestsBeforeSleep)
    #expect(h.state().consecutiveFailures == 1)

    // Wake checks once; only that attempted check counts.
    h.lifecycle.emit(.didWake)
    await h.scheduler.settle()
    await h.alerts.settle()
    #expect(h.state().consecutiveFailures == 2)
    #expect(h.sent.isEmpty)
  }

  @Test func droppedNetworkSleepMidCheckAndKeychainTroubleNeverCount() async throws {
    let gate = GatedTransport()
    let h = HealthHarness(transport: gate)
    let connecting = Task { try await h.connect() }
    await yieldUntil { gate.pending == 1 }
    gate.answer(at: 0, with: .success(HTTPResponse(status: 200, body: Data(#"{"data":{"total_credits":20,"total_usage":0}}"#.utf8))))
    _ = try await connecting.value

    var check = Task { await h.scheduler.check(.manual) }
    await yieldUntil { gate.pending == 1 }
    h.reachability.isOnline = false
    gate.answer(at: 0, with: .failure(TransportFailure()))
    await check.value
    #expect(h.monitor.health["conn-1"] == .offline(lastSuccess: t0))
    #expect(h.state().consecutiveFailures == 0)

    h.reachability.isOnline = true
    check = Task { await h.scheduler.check(.manual) }
    await yieldUntil { gate.pending == 1 }
    h.scheduler.handle(.willSleep)
    gate.answer(at: 0, with: .failure(TransportFailure()))
    await check.value
    #expect(h.state().consecutiveFailures == 0)

    h.credentials.failing = true
    await h.check()
    #expect(h.monitor.health["conn-1"] == .failed(lastSuccess: t0, attempted: false))
    #expect(h.state().consecutiveFailures == 0)
    #expect(h.sent.isEmpty)
  }

  @Test func rejectedKeyNotifiesAtOnceAndOnlyOnceUntilRecovery() async throws {
    let h = HealthHarness([ok, http(401, #"{"error":{"message":"key \#(secret) is invalid"}}"#)])
    try await h.connect()
    await h.check()
    #expect(h.sent.count == 1)
    let alert = try #require(h.sent.first)
    #expect(alert.id == "quotacanary.monitor.conn-1.credentials")
    #expect(alert.body == Copy.monitorKeyRejectedBody("OpenRouter"))
    #expect(!alert.body.contains(secret) && !alert.title.contains(secret))
    #expect(h.monitor.errors["conn-1"]?.checkFailureMessage == Copy.checkKeyRejected("OpenRouter"))

    for _ in 2...4 { await h.check() } // no repeat, and no extra "keeps failing" alert
    #expect(h.sent.count == 1)
    #expect(h.state().consecutiveFailures == 4)

    h.scripted.script([ok])
    await h.check()
    h.scripted.script([http(401)])
    await h.check()
    #expect(h.sent.count == 2)
  }

  @Test func replacingTheKeyEndsTheIncidentAndRearms() async throws {
    let h = HealthHarness([ok, http(401)])
    try await h.connect()
    await h.check()
    await h.check()
    #expect(h.sent.count == 1)

    h.scripted.script([ok])
    try await h.service.replaceKey(id: "conn-1", key: "sk-or-NEW-SYNTHETIC")
    h.monitor.keyReplaced(id: "conn-1")
    #expect(h.state() == MonitoringState())
    #expect(try h.store.load()[0].monitoring == MonitoringState())

    h.scripted.script([http(401)])
    await h.check()
    #expect(h.sent.count == 2)
  }

  @Test func apolloScopeFailureCountsAsCredentialsButSaysPermission() async throws {
    let h = HealthHarness([http(200, apolloFixture), http(403)])
    try await h.connect(.apollo)
    await h.check()
    #expect(h.sent.map(\.id) == ["quotacanary.monitor.conn-1.credentials"])
    #expect(h.sent.first?.body == Copy.monitorScopeBody(.apollo))
    let message = try #require(h.monitor.errors["conn-1"]?.checkFailureMessage)
    #expect(message == Copy.checkKeyLacksScope(.apollo))
    #expect(!message.contains("rejected"))
  }

  @Test func rateLimitCountsButIsNotACredentialProblem() async throws {
    let h = HealthHarness([ok, http(429)])
    try await h.connect()
    await h.check()
    #expect(h.monitor.errors["conn-1"] == .provider(.openrouter, .rateLimited))
    #expect(h.monitor.errors["conn-1"]?.checkFailureMessage == Copy.checkRateLimited("OpenRouter"))
    #expect(h.sent.isEmpty)
    await h.check()
    await h.check()
    #expect(h.sent.map(\.id) == ["quotacanary.monitor.conn-1.failures"])
    #expect(h.sent.first?.body == Copy.monitorFailuresBody(3, Copy.reasonRateLimited("OpenRouter")))
  }

  @Test func everyProviderReads429AsRateLimited() {
    // No headers: People Data Labs reads a 429 as rate limited only when its limit header is absent.
    let response = HTTPResponse(status: 429, body: Data("{}".utf8))
    let parsers: [(HTTPResponse) throws -> [PoolBalance]] = [OpenRouter.parse, Tavily.parse, Apollo.parse, Lemlist.parse,
      PeopleDataLabs.parse, PhantomBuster.parse, { _ = try Deepgram.parseProjects($0); return [] },
      { _ = try Webshare.parseObject($0); return [] }, { _ = try Decodo.parseSubscriptions($0); return [] }, Brevo.parse,
      Twilio.parse, Plivo.parse, Vonage.parse, DataForSEO.parse, Tomba.parse, { _ = try Snov.parseToken($0); return [] },
      Snov.parseBalance, Verifalia.parse, PredictLeads.parse, { try Crawlbase.parse($0, product: "crawling-api") },
      Hyperbolic.parse, Orthogonal.parse, ZeroBounce.parse, RocketReach.parse, EnrichCRM.parse, Majestic.parse,
      { try Mangools.parseRequests($0); return [] }, Mangools.parseLimits, Semrush.parse,
      Ahrefs.parse, { try Diffbot.parse($0) }, NetNut.parse,
      ContactOut.parse, Meltly.parse, DeepSeek.parse, Firecrawl.parse,
      { _ = try Apify.parseMe($0); return [] }, { try Apify.parseLimits($0, included: 1) }, YouCom.parse,
      HLRLookup.parse, Icypeas.parse, TheCompaniesAPI.parse,
      { _ = try Treg.parseMe($0); return [] }, Treg.parse]
    for parse in parsers {
      #expect(throws: ProviderReadError.rateLimited) { try parse(response) }
    }
    // Every catalog entry too, unless one overrides 429 explicitly (none does).
    for entry in ProviderRegistry.current.entries {
      #expect(throws: ProviderReadError.rateLimited, "\(entry.id)") { try CatalogProvider.parse(entry, response) }
    }
  }

  @Test func deniedOrFailedDeliveryKeepsTheStateAndShowsInThePanel() async throws {
    let h = HealthHarness([ok, http(500)], permission: .denied)
    try await h.connect()
    for _ in 1...3 { await h.check() }
    #expect(h.sent.isEmpty)
    #expect(!h.state().failureAlertSent)
    #expect(h.alerts.problem == .notSubmitted(.denied))

    h.center.permission = .allowed
    h.center.failDeliveries = true
    await h.check() // 4th: retried, macOS refuses
    #expect(h.alerts.problem == .failed)
    #expect(!h.state().failureAlertSent)

    h.center.failDeliveries = false
    await h.check() // 5th: goes out, once
    await h.check()
    #expect(h.sent.count == 1)
    #expect(h.sent.first?.body == Copy.monitorFailuresBody(5, Copy.reasonProviderError("OpenRouter")))
    #expect(h.alerts.problem == nil)
    #expect(h.alerts.monitoringAttempts.map(\.outcome) == [
      .notSubmitted(.denied), .failed, .handedToMacOS,
    ])
  }

  @Test func relaunchKeepsTheCountAndNeverDoubleNotifies() async throws {
    let h = HealthHarness([ok, http(500)])
    try await h.connect()
    await h.check()
    await h.check()
    try h.relaunch()
    #expect(h.state().consecutiveFailures == 2) // the incident is remembered
    await h.check()
    #expect(h.sent.count == 1)

    try h.relaunch()
    #expect(h.state() == MonitoringState(consecutiveFailures: 3, failureAlertSent: true))
    await h.check()
    #expect(h.sent.count == 1)
    #expect(h.state().consecutiveFailures == 4)
  }

  @Test func oneConnectionNeverAffectsAnother() async throws {
    let openRouter = ScriptedTransport([ok, .fail])
    let hunter = ScriptedTransport([http(200, hunterFixture)])
    let h = HealthHarness(transport: RoutedTransport([
      OpenRouter.creditsURL.host!: openRouter, "api.hunter.io": hunter,
    ]))
    try await h.connect(.openrouter)
    try await h.connect(.hunter)
    let hunterReading = h.service.connections[1].lastReading?.balances
    for _ in 1...3 { await h.check() }

    #expect(h.state("conn-1").consecutiveFailures == 3)
    #expect(h.state("conn-2") == MonitoringState())
    #expect(h.monitor.health["conn-2"] == .ok(lastSuccess: t0))
    #expect(h.service.connections[1].lastReading?.balances == hunterReading)
    #expect(h.service.connections[0].lastReading?.balances.first?.balance == 12.5)
    #expect(h.sent.map(\.id) == ["quotacanary.monitor.conn-1.failures"])
  }

  @Test func oldStateFilesLoadWithZeroFailures() throws {
    let old = #"{"version":1,"connections":[{"id":"a","provider":"openrouter","name":"OpenRouter","credentialRef":"a"}]}"#
    #expect(try StateCoding.decode(Data(old.utf8))[0].monitoring == MonitoringState())
    let partial = #"{"version":1,"connections":[{"id":"a","provider":"openrouter","name":"OpenRouter","credentialRef":"a","monitoring":{"consecutiveFailures":2}}]}"#
    #expect(try StateCoding.decode(Data(partial.utf8))[0].monitoring == MonitoringState(consecutiveFailures: 2))
  }

  @Test func decisionTable() {
    let fresh = MonitoringState(consecutiveFailures: 1)
    #expect(MonitoringDecider.due(fresh, reason: .keyRejected) == .credentials)
    #expect(MonitoringDecider.due(fresh, reason: .keyLacksScope) == .credentials)
    #expect(MonitoringDecider.due(fresh, reason: .rateLimited) == nil)
    #expect(MonitoringDecider.due(MonitoringState(consecutiveFailures: 2), reason: .unreachable) == nil)
    #expect(MonitoringDecider.due(MonitoringState(consecutiveFailures: 3), reason: .unreachable) == .failures)
    #expect(MonitoringDecider.due(
      MonitoringState(consecutiveFailures: 4, failureAlertSent: true), reason: .unreachable
    ) == nil)
    // A credential alert already told the user about this incident.
    #expect(MonitoringDecider.due(
      MonitoringState(consecutiveFailures: 3, credentialAlertSent: true), reason: .providerError
    ) == nil)
    // But a failures alert does not hide a newly rejected key.
    #expect(MonitoringDecider.due(
      MonitoringState(consecutiveFailures: 4, failureAlertSent: true), reason: .keyRejected
    ) == .credentials)
  }

  @Test func messagesNeverCarryKeysOrProviderTextAndOnlyBadKeysSayRejected() {
    let errors: [ProviderReadError] = [
      .unreachable, .keyRejected, .httpStatus(503), .notJSON, .missingField(secret), .keyLacksScope,
      .reportedError(nil), .rateLimited,
    ]
    let connection = Connection(id: "conn-1", provider: .hunter, name: "Client work", credentialRef: "conn-1", lastReading: nil)
    for error in errors {
      let message = MonitorError.provider(.hunter, error).checkFailureMessage
      #expect(!message.contains(secret))
      #expect(message.contains("rejected") == (error == .keyRejected))
      #expect(!message.contains("\u{2014}"))
      guard let reason = CheckFailureReason(.provider(.hunter, error)) else { continue }
      for kind in [MonitoringAlertKind.failures, .credentials] {
        let alert = MonitoringContent.make(connection: connection, kind: kind, reason: reason)
        #expect(alert.title == "Hunter · Client work")
        #expect(!alert.body.contains(secret) && !alert.body.contains("\u{2014}"))
      }
    }
    #expect(CheckFailureReason(.credentialReadFailed) == nil)
    #expect(CheckFailureReason(.saveFailed) == nil)
  }
}

private final class IDCounter {
  private var n = 0
  func next() -> String {
    n += 1
    return "conn-\(n)"
  }
}

private extension HealthHarness {
  func advance(_ seconds: TimeInterval) async {
    clock.advance(by: seconds)
    await scheduler.settle()
    await alerts.settle()
  }
}
