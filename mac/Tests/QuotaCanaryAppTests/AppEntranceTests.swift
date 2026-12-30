import Foundation
@testable import QuotaCanary
import Testing

/// QUO-443: a first launch shows the connect form, and opening the app again shows the window.
@Suite struct AppEntranceTests {
  @Test func aFirstLaunchOpensThePopover() {
    #expect(Entrance.atLaunch(arguments: ["QuotaCanary"], hasConnections: false) == .popover)
  }

  @Test func aLaunchWithConnectionsStaysSilent() {
    #expect(Entrance.atLaunch(arguments: ["QuotaCanary"], hasConnections: true) == .nothing)
  }

  @Test func statusButtonNeedsARealFrameOnOneOfTheDisplays() {
    let screens = [NSRect(x: 0, y: 0, width: 1728, height: 1107), NSRect(x: -1280, y: 0, width: 1280, height: 800)]
    #expect(!Entrance.placed(NSRect(x: 0, y: 0, width: 33, height: 0), on: screens))
    #expect(!Entrance.placed(NSRect(x: 0, y: -34, width: 33, height: 34), on: screens))
    #expect(!Entrance.inMenuBar(NSRect(x: 1014, y: 1039, width: 33, height: 34), on: screens))
    #expect(Entrance.inMenuBar(NSRect(x: 1014, y: 1073, width: 33, height: 34), on: screens))
    #expect(Entrance.placed(NSRect(x: -200, y: 766, width: 33, height: 34), on: screens))
  }

  @Test func reopeningShowsTheWindow() {
    #expect(Entrance.onReopen(arguments: ["QuotaCanary"]) == .stackWindow)
  }

  @Test(arguments: ["--demo", "--design-preview", "--settings-preview"])
  func modesThatOpenTheirOwnWindowsAreLeftAlone(flag: String) {
    for connected in [false, true] {
      #expect(Entrance.atLaunch(arguments: ["QuotaCanary", flag], hasConnections: connected) == .nothing)
    }
    #expect(Entrance.onReopen(arguments: ["QuotaCanary", flag]) == .nothing)
  }
}
