import Foundation
@testable import QuotaCanary
import QuotaCanaryCore
import Testing

@MainActor @Suite struct StaleReadingTests {
  private let critical = Scenarios.Step.respond(status: 200, body: #"{"data":{"total_credits":100,"total_usage":98}}"#)
  private let healthy = Scenarios.Step.respond(status: 200, body: #"{"data":{"total_credits":100,"total_usage":50}}"#)

  @MainActor private struct Fixture {
    let clock = ManualClock(now: Scenarios.checkedAt)
    let network = ScriptedReachability()
    let center: FakeNotificationCenter
    let model: AppModel

    init(_ replies: [Scenarios.Step], permission: NotificationPermission = .notAsked) async {
      center = FakeNotificationCenter(permission: permission)
      var hooks = SystemHooks.preview(notifier: center)
      hooks.clock = clock
      hooks.reachability = network
      let service = MonitoringService(
        credentials: InMemoryCredentialStore(), store: InMemoryConnectionStore(),
        transport: ScriptedTransport(replies), now: { [clock] in clock.now }
      )
      model = AppModel(service: service, system: hooks)
      await SnapshotStacks.connect(model, .openrouter)
      await model.alerts.settle()
    }

    func online(_ online: Bool) async {
      network.isOnline = online
      model.scheduler.handle(.reachabilityChanged(online: online))
      await model.scheduler.settle()
      await model.alerts.settle()
    }
  }

  @Test func offlineLeavesTheAmountAndAgeWithoutClaimingHealth() async throws {
    let f = await Fixture([healthy])
    await f.online(false)
    f.clock.advance(by: 8 * 3600)
    let shown = f.model.shown
    let item = try #require(shown.stackItems().first)
    #expect(item.row.balance == 50)
    #expect(shown.freshness(isBusy: false) == .offline(lastGood: Scenarios.checkedAt))
    #expect(shown.panel.quietHeading == Copy.connectionsSection)
    #expect(!shown.health(of: item.connection).isTrusted)
    #expect(!shown.health(of: item).isTrusted)
    #expect(shown.health(of: item).accessibilityPhrase { _ in "8 hours ago" } == Copy.offlineLastGoodCheck("8 hours ago"))
    #expect(shown.failingIDs.isEmpty)
    #expect(f.model.alerts.monitoringAttempts.isEmpty)
  }

  @Test(arguments: [false, true], [false, true])
  func failedChecksWaitForFreshEvidence(testMessage: Bool, recovered: Bool) async throws {
    let f = await Fixture([critical] + Array(repeating: .fail, count: 12) + [recovered ? healthy : critical],
                          permission: testMessage ? .denied : .notAsked)
    for _ in 0..<12 {
      f.clock.advance(by: 900)
      await f.model.scheduler.settle()
      await f.model.alerts.settle()
    }
    let item = try #require(f.model.shown.stackItems().first)
    #expect(item.row.balance == 2 && !item.row.missing)
    #expect(item.connection.monitoring.consecutiveFailures == 12)
    if testMessage {
      f.center.permission = .allowed
      await f.model.sendTestNotification()
    } else {
      await f.model.answerAlertsPrompt(enable: true)
    }
    await f.model.alerts.evaluate()
    #expect(f.center.delivered.map(\.id) == (testMessage ? ["quotacanary.test"] : []))
    await f.online(false)
    f.clock.advance(by: 1)
    await f.online(true)
    #expect(f.center.delivered.compactMap(\.target).count == (recovered ? 0 : 1))
    await f.model.alerts.evaluate()
    #expect(f.model.shown.failingIDs.isEmpty)
    #expect(f.model.connections.first?.lastReading?.checkedAt == f.clock.now)
    #expect(f.center.delivered.compactMap(\.target).count == (recovered ? 0 : 1))
    #expect(f.model.alerts.undelivered.isEmpty)
  }

  @Test func evenARecentFailedRefreshDefersUntilTheNextSuccess() async {
    let f = await Fixture([critical, .fail, critical])
    await f.model.refresh()
    await f.model.answerAlertsPrompt(enable: true)
    #expect(f.center.delivered.isEmpty)
    await f.model.refresh()
    await f.model.alerts.settle()
    #expect(f.center.delivered.count == 1)
  }

  @Test func theClockAloneCanMakeACachedAmountTooOldToAnnounce() async {
    let f = await Fixture([critical])
    f.model.scheduler.handle(.willSleep)
    f.clock.advance(by: PollScheduler.nominalInterval + 1)
    await f.model.answerAlertsPrompt(enable: true)
    #expect(f.center.delivered.isEmpty)
    f.model.scheduler.handle(.didWake)
    await f.model.scheduler.settle()
    await f.model.alerts.settle()
    #expect(f.center.delivered.count == 1)
  }

  @Test func permissionWhileOfflineWaitsForReconnect() async {
    let f = await Fixture([critical])
    await f.online(false)
    f.clock.advance(by: 8 * 3600)
    await f.model.answerAlertsPrompt(enable: true)
    #expect(f.center.delivered.isEmpty)
    await f.online(true)
    await f.model.alerts.evaluate()
    #expect(f.center.delivered.count == 1)
    #expect(f.model.alerts.monitoringAttempts.isEmpty)
  }
}
