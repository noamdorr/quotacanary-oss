import Foundation
@testable import QuotaCanaryCore
import Testing

/// Hunter through its catalog entry (catalog/tools.json), with the fixtures
/// the hand-written port used. Real (sanitized) /v2/account response, from
/// src/lib/adapters/hunter.test.ts. `available` is the monthly CAP, not the
/// remaining balance.
let hunterFixture = #"""
{"data":{"plan_name":"Data-platform","plan_level":5,"reset_date":"2027-03-15",
"requests":{"searches":{"used":0,"available":0},"verifications":{"used":480,"available":1000}},
"calls":{"used":842,"available":1362}}}
"""#

private let hunter = ProviderRegistry.current.entry(.hunter)!

private func read(_ body: String, status: Int = 200) async -> Result<[PoolBalance], ProviderReadError> {
  do {
    return .success(try await CatalogProvider.read(hunter, key: "key", transport: ScriptedTransport([.respond(status: status, body: body)])))
  } catch {
    return .failure(error as! ProviderReadError)
  }
}

// Account example from https://hunter.io/api-documentation/v2#account-information
private let sharedHunterFixture = #"""
{"data":{"requests":{
  "credits":{"used":550.0,"available":10000.0,"remaining":9450.0},
  "searches":{"used":550,"available":10000,"remaining":9450},
  "verifications":{"used":1100,"available":20000,"remaining":18900}
}}}
"""#

@Suite struct HunterTests {
  @Test func sharedCreditsReplaceBothRequestEstimates() async throws {
    let balances = try await read(sharedHunterFixture).get()
    #expect(balances == [
      PoolBalance(pool: Pool(creditType: "credits", label: "Shared credits", unit: .credits, cap: 10000), balance: 9450),
    ])
  }

  @Test func sharedRemainingWinsEvenWhenTheEstimatesAndUsageDisagree() async throws {
    for remaining in [0.0, 0.5, 19.8] {
      let body = #"{"data":{"requests":{"credits":{"remaining":\#(remaining),"used":1,"available":10000},"searches":{"remaining":9000}}}}"#
      let result = try await read(body).get()
      #expect(result.map(\.balance) == [remaining])
      #expect(result.first?.pool.unit == .credits)
    }
    let noCap = try await read(#"{"data":{"requests":{"credits":{"remaining":"0.5"}}}}"#).get()
    #expect(noCap.first?.pool.cap == nil)
    #expect(noCap.first?.balance == 0.5)
  }

  @Test func malformedSeparateRemainingDoesNotInventAFullAllowance() async throws {
    let body = #"{"data":{"requests":{"searches":{"remaining":false,"available":1000,"used":0},"verifications":{"remaining":4}}}}"#
    let reply = try await CatalogProvider.readReply(hunter, key: "fixture", transport:
      ScriptedTransport([.respond(status: 200, body: body)]))
    #expect(reply.balances.map(\.balance) == [4])
    #expect(reply.unreadable == ["searches": "data.requests.searches.remaining"])
    #expect(throws: MonitorError.provider(.hunter, .missingField("data.requests.searches.remaining"))) {
      try reply.validatedBalances(for: .hunter)
    }
  }

  @Test func brokenSharedCreditsNeverFallBackToRequestCounts() async {
    for bad in ["null", "false", "{}", #"{"available":100,"used":1}"#, #"{"remaining":true}"#, #"{"remaining":"nan"}"#] {
      let body = #"{"data":{"requests":{"credits":\#(bad),"searches":{"remaining":100},"verifications":{"remaining":200}}}}"#
      #expect(await read(body).error == .missingField("data.requests.credits.remaining"))
    }
  }

  @Test func returnsSearchesAndVerificationsAsSeparatePoolsWithCaps() async throws {
    let transport = ScriptedTransport([.respond(status: 200, body: hunterFixture)])
    let balances = try await CatalogProvider.read(hunter, key: "hunter-key", transport: transport)
    #expect(balances == [
      PoolBalance(pool: Pool(creditType: "searches", label: "Searches", unit: .requests, cap: 0), balance: 0),
      PoolBalance(pool: Pool(creditType: "verifications", label: "Verifications", unit: .requests, cap: 1000), balance: 520),
    ])
    // Key rides in the Authorization header, never the URL query string.
    #expect(transport.requests.first?.url.absoluteString == "https://api.hunter.io/v2/account")
    #expect(transport.requests.first?.method == "GET")
    #expect(transport.requests.first?.headers == ["Authorization": "Bearer hunter-key"])
  }

  @Test func remainingIsAllowanceMinusUsage() async {
    let body = #"{"data":{"requests":{"searches":{"used":20,"available":50},"verifications":{"used":"75","available":"100"}}}}"#
    #expect(await read(body).balances == ["searches": 30, "verifications": 25])
  }

  @Test func missingUsageRequiresAnExplicitRemainingBalance() async {
    let body = #"{"data":{"requests":{"searches":{"available":50}}}}"#
    #expect(await read(body).error == .missingField("data.requests.searches.available"))
    let explicit = #"{"data":{"requests":{"searches":{"available":50,"remaining":0},"verifications":{"available":20,"used":5,"remaining":"1"}}}}"#
    #expect(await read(explicit).balances == ["searches": 0, "verifications": 1])
  }

  @Test func poolWithMissingAllowanceIsDroppedNotZeroed() async {
    // No `available` on searches: not reported, so not a false empty pool.
    for searches in [#"{"used":3}"#, #"{"used":3,"available":null}"#, #"{"used":3,"available":true}"#, "null"] {
      let body = #"{"data":{"requests":{"searches":"# + searches + #","verifications":{"used":1,"available":10}}}}"#
      #expect(await read(body).balances == ["verifications": 9])
    }
  }

  @Test func noReportedPoolIsAnUnexpectedResponse() async {
    for body in [#"{"data":{}}"#, #"{"data":{"requests":{}}}"#, #"{"data":{"requests":{"searches":{"used":1}}}}"#, "[]"] {
      #expect(await read(body).error == .missingField("data.requests.searches.available"))
    }
    #expect(MonitorError.provider(.hunter, .missingField("data.requests.searches.available")).message == "Hunter returned an unexpected response.")
  }

  @Test func rejects401AsKeyRejected() async {
    #expect(await read("{}", status: 401).error == .keyRejected)
    #expect(MonitorError.provider(.hunter, .keyRejected).message == "Hunter rejected this key.")
  }

  @Test func otherStatusAndNonJSONAreReported() async {
    #expect(await read("{}", status: 503).error == .httpStatus(503))
    #expect(await read("{}", status: 429).error == .rateLimited)
    #expect(await read("<html>").error == .notJSON)
    #expect(MonitorError.provider(.hunter, .httpStatus(503)).message == "Hunter returned 503.")
  }

  @Test func transportFailureIsUnreachable() async {
    do {
      _ = try await CatalogProvider.read(hunter, key: "key", transport: ScriptedTransport([.fail]))
      Issue.record("expected a failure")
    } catch {
      #expect(error as? ProviderReadError == .unreachable)
    }
    #expect(MonitorError.provider(.hunter, .unreachable).message == "Couldn't reach Hunter.")
  }
}

@MainActor @Suite struct HunterPlanTests {
  private let critical = Scenarios.Step.respond(status: 200, body:
    #"{"data":{"requests":{"credits":{"remaining":0.5,"available":1000},"searches":{"remaining":0},"verifications":{"remaining":1}}}}"#)
  private let separate = Scenarios.Step.respond(status: 200, body:
    #"{"data":{"requests":{"searches":{"available":1000,"used":20},"verifications":{"available":2000,"used":1980}}}}"#)

  @Test func sharedConnectHasOneHistoryAndOneWarningThroughFailureRecoveryAndRestart() async throws {
    let wire = ScriptedTransport([critical])
    let service = MonitoringService(credentials: InMemoryCredentialStore(), store: InMemoryConnectionStore(), transport: wire)
    let center = FakeNotificationCenter(permission: .allowed)
    let alerts = AlertEvaluator(service: service, center: center)
    let c = try await service.connect(provider: .hunter, key: "fixture")
    let credits = PoolKey(connectionID: c.id, creditType: "credits")
    #expect(c.poolRows.map(\.key) == [credits])
    #expect(c.poolRows.first?.settings == PoolSettings(monitored: true, low: 200, critical: 66))
    #expect(!WatchedBalances.offersChoice(c))
    #expect(c.poolRows.map(\.needsWarningReview) == [false])
    #expect(!c.hasMissingBalances)
    #expect(service.history(for: credits).map(\.balance) == [0.5])
    #expect(service.history(for: .init(connectionID: c.id, creditType: "searches")).isEmpty)
    await alerts.evaluate()
    #expect(center.delivered.map(\.target) == [NotificationTarget(connectionID: c.id, creditType: "credits")])
    #expect(center.delivered.first?.body.contains("Shared credits") == true)
    try service.restore()
    wire.script([
      .respond(status: 200, body: #"{"data":{"requests":{"credits":{},"searches":{"remaining":90}}}}"#),
      .respond(status: 200, body: #"{"data":{"requests":{"verifications":{"remaining":90}}}}"#),
      critical, .respond(status: 200, body: sharedHunterFixture), critical,
    ])
    for field in ["data.requests.credits.remaining", "data.requests.credits"] {
      await #expect(throws: MonitorError.provider(.hunter, .missingField(field))) { try await service.refresh(id: c.id) }
      #expect(service.connections.first?.lastReading == c.lastReading)
      await alerts.evaluate()
    }
    for count in [1, 1, 2] {
      try await service.refresh(id: c.id)
      await alerts.evaluate()
      #expect(center.delivered.count == count)
    }
    #expect(service.history(for: credits).map(\.balance) == [0.5, 0.5, 9450, 0.5])
  }

  @Test func defaultUpgradeDoesNotRepeatAnAlreadyDeliveredWarning() async throws {
    let service = Scenarios.syntheticService(hunter: [separate, critical, critical,
      .respond(status: 200, body: #"{"data":{"requests":{"credits":{"remaining":0,"available":1000}}}}"#)])
    let c = try await service.connect(provider: .hunter, key: "fixture")
    let center = FakeNotificationCenter(permission: .allowed)
    let alerts = AlertEvaluator(service: service, center: center)
    await alerts.evaluate()
    #expect(center.delivered.map(\.target?.creditType) == ["verifications"])
    for _ in 0..<2 {
      let updated = try await service.refresh(id: c.id)
      #expect(updated.poolRows.map(\.alerts) == [true])
      #expect(!updated.hasMissingBalances)
      await alerts.evaluate()
      #expect(center.delivered.count == 1)
    }
    try await service.refresh(id: c.id)
    await alerts.evaluate()
    #expect(center.delivered.map(\.target?.creditType) == ["verifications", "credits"])
    #expect(center.delivered.last?.body == Copy.alertBodyEmpty(Copy.hunterSharedCredits))
  }

  @Test func savedLegacyUnitsAndFailedDeliveryDoNotLeakIntoSharedWarnings() async throws {
    let store = InMemoryConnectionStore()
    let keys = InMemoryCredentialStore()
    let wire = ScriptedTransport([critical, critical])
    let service = MonitoringService(credentials: keys, store: store, transport: wire, now: { Scenarios.checkedAt })
    var old = ProviderID.hunter.pools[1]
    old.cap = 1000
    let reading = Reading(balances: [PoolBalance(pool: old, balance: 25)], checkedAt: Scenarios.checkedAt)
    let c = Connection(id: "saved", provider: .hunter, name: "Hunter", credentialRef: "saved",
      lastReading: reading, watchedCreditTypes: ["verifications"])
    try keys.save("fixture", ref: c.id)
    try store.save([c])
    try service.restore()
    #expect(service.connections.first?.poolRows.first?.pool.unit == .requests)
    let center = FakeNotificationCenter(permission: .denied)
    let alerts = AlertEvaluator(service: service, center: center)
    await alerts.evaluate()
    #expect(alerts.problem != nil)
    let changed = try await service.refresh(id: c.id)
    #expect(changed.poolRows.map(\.needsWarningReview) == [true])
    #expect(alerts.problem == nil)
    let row = try #require(changed.poolRows.first)
    try service.updatePoolSettings([row.key: row.settings]) // Keep warnings off
    try service.restore()
    let saved = try await service.refresh(id: c.id)
    #expect(saved.poolRows.map(\.needsWarningReview) == [false])
    #expect(saved.poolRows.map(\.alerts) == [false])
    #expect(BalancesAsShown(local: [saved]).panel.attention.isEmpty)
    center.permission = .allowed
    await alerts.evaluate()
    #expect(center.delivered.isEmpty)
  }

  @Test func replacingACustomSharedPlanWithSeparateLimitsRequiresReviewPerRequestType() async throws {
    let service = Scenarios.syntheticService(hunter: [critical, separate, separate])
    let c = try await service.connect(provider: .hunter, key: "first")
    let shared = try #require(c.poolRows.first)
    var off = shared.settings
    off.monitored = false
    try service.updatePoolSettings([shared.key: off])
    let changed = try await service.replaceKey(id: c.id, key: "replacement")
    #expect(changed.poolRows.map(\.settings.monitored) == [false, false])
    #expect(BalancesAsShown(local: [changed]).panel.attention.count == 2)
    let center = FakeNotificationCenter(permission: .allowed)
    let alerts = AlertEvaluator(service: service, center: center)
    await alerts.evaluate()
    #expect(center.delivered.isEmpty)
    let searches = try #require(changed.poolRows.first)
    try service.updatePoolSettings([searches.key: searches.settings])
    try service.restore()
    let refreshed = try await service.refresh(id: c.id)
    #expect(BalancesAsShown(local: [refreshed]).panel.attention.count == 1)
    let verification = try #require(refreshed.poolRows.last)
    try service.updatePoolSettings([verification.key: PoolSettings(monitored: true, low: 90, critical: 30)])
    await alerts.evaluate()
    #expect(center.delivered.map(\.target?.creditType) == ["verifications"])
  }

  @Test(arguments: ["watch", "threshold", "mute"])
  func customChoicesSurviveReviewAndReturningToSeparateAllowances(_ choice: String) async throws {
    let service = Scenarios.syntheticService(hunter: [separate, critical, critical, separate])
    let center = FakeNotificationCenter(permission: .allowed)
    let alerts = AlertEvaluator(service: service, center: center)
    let c = try await service.connect(provider: .hunter, key: "fixture")
    let verification = PoolKey(connectionID: c.id, creditType: "verifications")
    let credits = PoolKey(connectionID: c.id, creditType: "credits")
    if choice == "watch" { try service.updateWatched(id: c.id, creditTypes: ["verifications"]) }
    if choice == "threshold" {
      try service.updatePoolSettings([verification: PoolSettings(monitored: false, low: 123, critical: 41)])
    }
    if choice == "mute" { try service.setMute(verification, .untilTopUp) }
    let before = try #require(service.connections.first)
    try await service.refresh(id: c.id)
    try service.restore()
    let shared = try await service.refresh(id: c.id)
    #expect(shared.poolRows.map(\.needsWarningReview) == [true])
    #expect(shared.poolRows.map(\.key) == [credits])
    #expect(shared.poolRows.first?.settings.monitored == false)
    #expect(shared.poolRows.first?.settings.low == 200)
    #expect(!shared.hasMissingBalances)
    let shown = BalancesAsShown(local: [shared])
    #expect(shown.panel.attention.count == 1)
    #expect(shown.stackItems().map(\.id) == [credits])
    #expect(shown.failingIDs.isEmpty)
    #expect(service.history(for: verification).map(\.balance) == [20])
    #expect(service.history(for: credits).map(\.balance) == [0.5, 0.5])
    await alerts.evaluate()
    #expect(center.delivered.isEmpty)
    let saved = PoolSettings(monitored: true, low: 9, critical: 3)
    try service.updatePoolSettings([credits: saved])
    let reviewed = try #require(try service.restore().first)
    #expect(reviewed.poolRows.map(\.needsWarningReview) == [false])
    #expect(reviewed.poolRows.first?.settings == saved)
    await alerts.evaluate()
    await alerts.evaluate()
    #expect(center.delivered.map(\.target?.creditType) == ["credits"])
    let back = try await service.refresh(id: c.id)
    #expect(back.watchedCreditTypes == before.watchedCreditTypes)
    #expect(back.poolRows == before.poolRows)
    #expect(back.mutes == before.mutes)
    #expect(back.poolRows.allSatisfy { $0.pool.unit == .requests })
    #expect(service.history(for: verification).map(\.balance) == [20, 20])
    #expect(service.history(for: credits).count == 2)
  }
}

private extension Result where Success == [PoolBalance], Failure == ProviderReadError {
  var balances: [String: Double]? {
    (try? get()).map { Dictionary(uniqueKeysWithValues: $0.map { ($0.pool.creditType, $0.balance) }) }
  }

  var error: ProviderReadError? {
    if case let .failure(e) = self { return e }
    return nil
  }
}
