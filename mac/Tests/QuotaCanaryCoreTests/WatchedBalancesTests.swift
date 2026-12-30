import Foundation
@testable import QuotaCanaryCore
import Testing

// QUO-283: which of a connection's balances the Mac watches. Apollo's four
// catalog pools are watched at connect; an extra it reports (website visitor
// credits here) starts hidden, and showing it makes it a normal, alertable row.

private let core = ["lead_credit", "export_credit", "direct_dial_credit", "ai_credit"]
private let extra = "website_visitor_credit"

/// The four core pools, healthy, plus a website-visitor pool at 100 of 10,000
/// (critical on Apollo's defaults, so it would alert if it were watched).
private let apolloWithExtra = apolloBody(
  #"{"lead_credit":{"limit":10000,"consumed":2500,"left_over":7500},"direct_dial_credit":{"limit":10000,"consumed":1200,"left_over":8800},"export_credit":{"limit":5000,"consumed":250,"left_over":4750},"ai_credit":{"limit":2000,"consumed":75,"left_over":1925},"website_visitor_credit":{"limit":10000,"consumed":9900,"left_over":100}}"#
)

@MainActor
private func connected(_ provider: ProviderID = .apollo, body: String = apolloWithExtra)
  async throws -> (MonitoringService, AlertEvaluator, FakeNotificationCenter, Connection) {
  let service = MonitoringService(
    credentials: InMemoryCredentialStore(), store: InMemoryConnectionStore(),
    transport: ScriptedTransport([.respond(status: 200, body: body)]), makeID: { "c-1" }
  )
  let connection = try await service.connect(provider: provider, key: "the-key")
  let center = FakeNotificationCenter(permission: .allowed)
  return (service, AlertEvaluator(service: service, center: center), center, connection)
}

@Suite struct WatchedBalancesTests {
  /// QUO-459: Remove names the connection and counts only the balances it shows.
  @Test @MainActor func removePromptCountsShownBalancesOnly() async throws {
    let (service, _, _, connection) = try await connected()
    let shown = connection.poolRows.count
    #expect(shown > 1 && !connection.hiddenPoolRows.isEmpty)
    #expect(
      Copy.removeConfirmPrompt(connection)
        == "Remove \(connection.name) and delete its key from Keychain? All \(shown) of its balances go with it."
    )
    var single = try #require(service.connections.first)
    single.watchedCreditTypes = [core[0]]
    #expect(single.poolRows.count == 1)
    #expect(Copy.removeConfirmPrompt(single) == "Remove \(connection.name) and delete its key from Keychain?")
  }

  @Test @MainActor func connectWatchesTheCatalogPoolsAndHidesTheExtras() async throws {
    let (service, alerts, center, connection) = try await connected()
    #expect(connection.watchedCreditTypes == core)
    #expect(WatchedBalances.offersChoice(connection))
    #expect(connection.poolRows.map(\.key.creditType) == core)
    #expect(connection.hiddenPoolRows.map(\.key.creditType) == [extra])
    #expect(connection.allPoolRows.map(\.key.creditType) == core + [extra])
    // Saved, so the choice survives a relaunch.
    #expect(service.connections.first?.watchedCreditTypes == core)
    // Hidden means no alert either, though it is critical.
    #expect(connection.allPoolRows.last?.alerts == true)
    await alerts.evaluate()
    #expect(center.delivered.isEmpty)
  }

  @Test @MainActor func showingAHiddenBalanceMakesItAppearAndAlert() async throws {
    let (service, alerts, center, _) = try await connected()
    let updated = try service.updateWatched(id: "c-1", creditTypes: core + [extra])
    // Every balance watched is stored as "all", so one a later read adds shows too.
    #expect(updated.watchedCreditTypes == nil)
    #expect(updated.poolRows.map(\.key.creditType) == core + [extra])
    #expect(updated.hiddenPoolRows.isEmpty)
    await alerts.evaluate()
    #expect(center.delivered.map(\.target) == [NotificationTarget(connectionID: "c-1", creditType: extra)])
  }

  @Test @MainActor func hidingACoreBalanceKeepsTheRest() async throws {
    let (service, _, _, _) = try await connected()
    let updated = try service.updateWatched(id: "c-1", creditTypes: ["lead_credit", extra, "ai_credit"])
    // Stored in row order, whatever order the checklist sent.
    #expect(updated.watchedCreditTypes == ["lead_credit", "ai_credit", extra])
    #expect(updated.hiddenPoolRows.map(\.key.creditType) == ["export_credit", "direct_dial_credit"])
  }

  @Test @MainActor func watchingNothingIsRefused() async throws {
    let (service, _, _, _) = try await connected()
    #expect(throws: MonitorError.notConnected) { try service.updateWatched(id: "nope", creditTypes: core) }
    let unchanged = try service.updateWatched(id: "c-1", creditTypes: [])
    #expect(unchanged.watchedCreditTypes == core)
  }

  @Test @MainActor func singleBalanceToolsSkipTheChecklist() async throws {
    let (_, _, _, connection) = try await connected(.openrouter, body: #"{"data":{"total_credits":20,"total_usage":7.5}}"#)
    #expect(connection.watchedCreditTypes == nil)
    #expect(!WatchedBalances.offersChoice(connection))
    #expect(connection.poolRows.count == 1)
  }

  @Test @MainActor func aToolWithNoExtrasWatchesEverythingButStillOffersTheChoice() async throws {
    let (_, _, _, connection) = try await connected(body: apolloFixture)
    #expect(connection.watchedCreditTypes == nil)
    #expect(WatchedBalances.offersChoice(connection))
    #expect(connection.poolRows.map(\.key.creditType) == core)
  }

  @Test @MainActor func aNewlyUnlimitedKeyRemainsManageableWithoutAnOutage() async throws {
    let capped = #"{"key":{"limit":500,"usage":20},"account":{"plan_usage":2,"plan_limit":1000}}"#
    let unlimited = #"{"key":{"limit":null,"usage":20},"account":{"plan_usage":2,"plan_limit":1000}}"#
    let service = MonitoringService(
      credentials: InMemoryCredentialStore(), store: InMemoryConnectionStore(),
      transport: ScriptedTransport([.respond(status: 200, body: capped), .respond(status: 200, body: unlimited)])
    )
    let c = try await service.connect(provider: .tavily, key: secret)
    try service.updateWatched(id: c.id, creditTypes: ["key"])
    let changed = try await service.refresh(id: c.id)
    #expect(!changed.hasMissingBalances)
    #expect(changed.poolRows.map(\.status) == [.unknown])
    #expect(WatchedBalances.offersChoice(changed))
    #expect(BalancesAsShown(local: [changed]).stackItems().count == 1)
  }

  @Test @MainActor func aPreviouslyLostProjectStillHasASelectableRowWithoutAnInventedAmountOrDate() throws {
    let json = #"""
    {"id":"d","provider":"deepgram","name":"Work","credentialRef":"d","watchedCreditTypes":["project:a"],
     "lastReading":{"checkedAt":1234,"balances":[{"pool":{"creditType":"project:b","label":"B","unit":"usd"},"balance":41}]}}
    """#
    let saved = try JSONDecoder().decode(Connection.self, from: Data(json.utf8))
    let shown = BalancesAsShown(local: [saved])
    let item = try #require(shown.stackItems().first)
    #expect(item.id.creditType == "project:a")
    #expect(item.row.balance == nil)
    #expect(shown.health(of: item) == .checkFailed(lastGood: nil))
    #expect(shown.freshness(isBusy: false) == .noGoodCheckYet)
    #expect(WatchedBalances.offersChoice(saved))
    #expect(saved.hiddenPoolRows.map(\.key.creditType) == ["project:b"])

    let store = InMemoryConnectionStore()
    try store.save([saved])
    let service = MonitoringService(
      credentials: InMemoryCredentialStore(), store: store, transport: ScriptedTransport([])
    )
    try service.restore()
    try service.updateWatched(id: saved.id, creditTypes: ["project:a", "project:b"])
    var both = try #require(try store.load().first)
    #expect(both.watchedCreditTypes == nil)
    let sibling = try #require(both.lastReading?.balances.first)
    both.lastReading = try both.nextReading(ProviderReply(balances: [sibling]), at: t0)
    #expect(both.poolRows.filter(\.missing).map(\.key.creditType) == ["project:a"])
    #expect(both.lastGoodCheck == nil)
  }

  @Test func aStateFileFromBeforeWatchingWatchesEverything() throws {
    let json = #"{"id":"a","provider":"apollo","name":"Apollo","credentialRef":"a"}"#
    let connection = try JSONDecoder().decode(Connection.self, from: Data(json.utf8))
    #expect(connection.watchedCreditTypes == nil)
    #expect(connection.isWatched(extra))
    // And nil is not written back as a key.
    let encoded = String(decoding: try JSONEncoder().encode(connection), as: UTF8.self)
    #expect(!encoded.contains("watchedCreditTypes"))
  }

}
