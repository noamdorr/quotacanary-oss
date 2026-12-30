import AppKit

/// What the app brings up by itself (QUO-443). A launch with nothing connected
/// opens the popover on its connect form; opening the app again while it runs
/// shows the stack window, which works even when macOS hides the bird.
enum Entrance: Equatable {
  case nothing, popover, stackWindow

  /// Modes that set up their own windows, or none, and stay as they were.
  static let ownModes = ["--demo", "--design-preview", "--settings-preview"]

  static func atLaunch(arguments: [String], hasConnections: Bool) -> Entrance {
    hasConnections || arguments.contains(where: ownModes.contains) ? .nothing : .popover
  }

  /// A status window can be visible while it has zero height or sits off screen.
  static func placed(_ frame: NSRect, on screens: [NSRect]) -> Bool {
    !frame.isEmpty && screens.contains { $0.contains(NSPoint(x: frame.midX, y: frame.midY)) }
  }

  static func inMenuBar(_ frame: NSRect, on screens: [NSRect]) -> Bool {
    placed(frame, on: screens) && screens.contains {
      $0.contains(NSPoint(x: frame.midX, y: frame.midY)) && abs($0.maxY - frame.maxY) <= 1
    }
  }

  static func onReopen(arguments: [String]) -> Entrance {
    arguments.contains(where: ownModes.contains) ? .nothing : .stackWindow
  }
}

@MainActor
final class AppEntranceDelegate: NSObject, NSApplicationDelegate {
  /// Set by QuotaCanaryApp.init, before launching finishes.
  static var model: AppModel?

  private var opening: Task<Void, Never>?

  private static func checking(_ flag: String) -> Bool {
    CommandLine.arguments.contains("--check-launch") && CommandLine.arguments.contains(flag)
  }

  private static func trace(_ message: String) {
    if CommandLine.arguments.contains("--check-launch") { print("launch: " + message) }
  }

  func applicationDidFinishLaunching(_: Notification) {
    guard let model = Self.model,
      Entrance.atLaunch(arguments: CommandLine.arguments, hasConnections: model.hasAnyConnection) == .popover
    else { return }
    opening = Task { @MainActor in
      let button = await Self.statusButton()
      guard !Task.isCancelled, !model.hasAnyConnection, !MenuBarPanel.isPresented else { return }
      if let button {
        if Self.checking("--miss-click") {
          Self.trace("simulating a click without a popover")
        } else {
          Self.trace("clicking placed button at \(String(describing: button.window?.frame))")
          button.performClick(nil)
        }
        // A click can return without presenting a panel. Check the actual
        // window and stop as soon as it appears, even if the user closes it.
        for _ in 0..<20 {
          if Task.isCancelled || MenuBarPanel.isPresented { return }
          try? await Task.sleep(for: .milliseconds(25))
        }
        Self.trace("click did not present the panel")
      } else {
        Self.trace("no placed status button")
      }
      guard !Task.isCancelled, !model.hasAnyConnection, !MenuBarPanel.isPresented else { return }
      Self.trace("opening the stack")
      StackWindow.show(model: model)
    }
  }

  func applicationShouldHandleReopen(_: NSApplication, hasVisibleWindows _: Bool) -> Bool {
    if let model = Self.model, Entrance.onReopen(arguments: CommandLine.arguments) == .stackWindow {
      opening?.cancel()
      StackWindow.show(model: model)
    }
    return false
  }

  /// The MenuBarExtra's button, polled for up to 1.6 seconds while SwiftUI places it.
  private static func statusButton() async -> NSStatusBarButton? {
    func find(_ view: NSView?) -> NSStatusBarButton? {
      guard let view else { return nil }
      if let button = view as? NSStatusBarButton { return button }
      return view.subviews.lazy.compactMap(find).first
    }
    if checking("--hide-bird") { return nil }
    var previous: NSRect?
    for _ in 0..<32 {
      if Task.isCancelled { return nil }
      let screens = NSScreen.screens.map(\.frame)
      for window in NSApp.windows where window.isVisible && Entrance.inMenuBar(window.frame, on: screens) {
        if let button = find(window.contentView), button.isEnabled, !button.isHiddenOrHasHiddenAncestor {
          // The item can start at the display edge before moving to its slot.
          if previous == window.frame { return button }
          previous = window.frame
          break
        }
      }
      try? await Task.sleep(for: .milliseconds(50))
    }
    return nil
  }
}
