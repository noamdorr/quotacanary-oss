import AppKit
import QuotaCanaryCore
import SwiftUI

/// Shared state lets the menu bar select a connection in the existing window.
@MainActor
@Observable
final class StackWindowState {
  var selection: PoolKey?
  var query = ""
  var filter: ConnectionFilter = .all
  var searchRequest = 0
  /// The toolbar toggle's choice; nil follows the window width (QUO-269).
  var inspectorOverride: Bool?
  /// Threshold drafts per balance, kept while the selection moves (QUO-263).
  let drafts = DraftStore()
  /// Opens each inspector's Connection settings at first; collapsed in the app (QUO-437).
  var connectionSettingsExpanded = false
  /// A row menu's Rename… or Replace key…; the inspector takes it and clears it (QUO-459).
  var connectionFieldRequest: ConnectionField?

  init(selection: PoolKey? = nil) { self.selection = selection }

  /// Shows that row's Connection settings with the field focused, unfolding the inspector.
  func openConnectionField(_ field: ConnectionField, on key: PoolKey) {
    selection = key
    inspectorOverride = true
    connectionFieldRequest = field
  }

  func select(_ key: PoolKey) {
    query = ""
    filter = .all
    selection = key
  }
}

/// Use an AppKit button so the launch check can inspect and press the
/// actual control even when another app owns the first mouse click.
private struct EmptyStackAction: NSViewRepresentable {
  let model: AppModel

  @MainActor final class Coordinator: NSObject {
    let model: AppModel
    init(_ model: AppModel) { self.model = model }
    @objc func addConnection() { model.beginAdding(on: .window) }
  }

  func makeCoordinator() -> Coordinator { Coordinator(model) }

  func makeNSView(context: Context) -> NSButton {
    NSButton(title: Copy.addConnectionButton, target: context.coordinator, action: #selector(Coordinator.addConnection))
  }

  func updateNSView(_ button: NSButton, context: Context) {
    button.isEnabled = !model.isBusy
  }
}

/// A retained AppKit window gives this accessory app one predictable full window.
@MainActor
enum StackWindow {
  private static var window: StackNSWindow?
  private static let state = StackWindowState()

  static func show(model: AppModel, connectionID: String? = nil) {
    if let connectionID,
      let connection = model.connections.first(where: { $0.id == connectionID }),
      let row = ConnectionPresentation.balances([connection]).first {
      state.select(row.id)
    }
    open(model: model)
  }

  /// The balance the window has selected; read by the interaction smoke.
  static var selection: PoolKey? { state.selection }

  /// The interaction smoke finds the selected balance by its name field, which
  /// sits in the collapsed Connection settings (QUO-437); it opens them first.
  static func expandConnectionSettings(_ expanded: Bool = true) { state.connectionSettingsExpanded = expanded }

  /// The row menu's path, for the interaction smoke: a right-click cannot be scripted.
  static func openConnectionField(_ field: ConnectionField, on key: PoolKey) {
    state.openConnectionField(field, on: key)
  }

  /// The toolbar toggle's choice, for the interaction smoke.
  static func overrideInspector(_ shown: Bool?) { state.inspectorOverride = shown }

  /// Selects one balance row by key, by its stable pool identity.
  static func show(model: AppModel, selecting key: PoolKey) {
    state.select(key)
    open(model: model)
  }

  private static func open(model: AppModel) {
    if window == nil {
      let window = StackNSWindow(
        contentRect: NSRect(x: 0, y: 0, width: 1000, height: 680),
        styleMask: [.titled, .closable, .miniaturizable, .resizable],
        backing: .buffered, defer: false
      )
      window.title = Copy.appName
      window.isReleasedWhenClosed = false
      window.contentMinSize = NSSize(width: 760, height: 480)
      window.focusSearch = { state.searchRequest += 1 }
      window.unsavedGuard = UnsavedChangesGuard(model: model, store: state.drafts) { state.select($0) }
      window.delegate = window.unsavedGuard
      // Center only on first launch; a saved frame wins.
      if !window.setFrameUsingName("QuotaCanaryStack") { window.center() }
      window.setFrameAutosaveName("QuotaCanaryStack")
      self.window = window
    }
    if let window, window.contentViewController == nil {
      let contentSize = window.contentLayoutRect.size
      let controller = NSHostingController(rootView: StackView(model: model, state: state))
      controller.sizingOptions = [.minSize]
      window.contentViewController = controller
      window.contentMinSize = NSSize(width: 760, height: 480)
      window.setContentSize(contentSize)
    }
    MenuBarPanel.dismiss()
    NSApp.activate()
    window?.makeKeyAndOrderFront(nil)
  }
}

/// MenuBarExtra does not supply a standard Window scene's keyboard commands.
private final class StackNSWindow: NSWindow {
  var focusSearch: (() -> Void)?
  /// Retained here because `delegate` is weak.
  var unsavedGuard: UnsavedChangesGuard?

  override func close() {
    // Retain navigation, never abandoned keys, confirmations, or threshold drafts.
    makeFirstResponder(nil)
    contentViewController = nil
    super.close()
  }

  override func performKeyEquivalent(with event: NSEvent) -> Bool {
    if event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command {
      switch event.charactersIgnoringModifiers?.lowercased() {
      case "f":
        focusSearch?()
        return true
      case "w":
        performClose(nil)
        return true
      default: break
      }
    }
    return super.performKeyEquivalent(with: event)
  }
}

struct StackView: View {
  @Bindable var model: AppModel
  @Bindable var state: StackWindowState
  @FocusState private var searchFocused: Bool
  @FocusState private var tableFocused: Bool
  /// Mirrors the width rule for the toolbar toggle; the layout reads the width itself.
  @State private var inspectorByDefault = true
  /// The row whose Remove connection… is confirming (QUO-459).
  @State private var removing: StackItem?

  var body: some View {
    // Built once per body: each filter's rows feed the picker counts, and the
    // picked one is the table, the inspector and the selection rules.
    let shown = model.shown
    let rows = Dictionary(uniqueKeysWithValues: ConnectionFilter.allCases.map {
      ($0, shown.stackItems(query: state.query, filter: $0))
    })
    let presented = rows[state.filter] ?? []
    VStack(spacing: 0) {
      toolbar(counts: rows.mapValues(\.count), mutedAtRisk: rows[.atRisk]?.filter(\.row.muted).count ?? 0)
      Divider()

      GeometryReader { geometry in
        let byDefault = StackLayout.showsInspectorByDefault(width: geometry.size.width)
        HStack(spacing: 0) {
          table(presented, shown: shown)
          // Folds away at narrow widths so every column stays in view (QUO-269).
          if state.inspectorOverride ?? byDefault {
            Divider()
            inspector(presented, shown: shown).frame(width: StackLayout.inspectorWidth)
          }
        }
        .onChange(of: byDefault, initial: true) { _, value in
          if inspectorByDefault != value { state.inspectorOverride = nil }
          inspectorByDefault = value
        }
      }

      if model.hasAnyConnection, model.addingOn == nil {
        Divider()
        MonitoringSetup(model: model)
          .frame(maxWidth: .infinity, alignment: .leading)
          .padding(.horizontal, 16).padding(.vertical, 8)
      }
    }
    // Hosting otherwise replaces the AppKit minimum with the toolbar's intrinsic size.
    .frame(minWidth: 760, maxWidth: .infinity, minHeight: 480, maxHeight: .infinity)
    .background(Color(nsColor: .windowBackgroundColor))
    .onChange(of: state.searchRequest) { _, _ in searchFocused = true }
    .onChange(of: presented.map(\.id), initial: true) { _, ids in
      if let selected = state.selection, ids.contains(selected) { return }
      state.selection = ids.first
    }
    .sheet(isPresented: $model.isAddingInWindow, onDismiss: { model.windowSheetDismissed() }) {
      ConnectStep(model: model).padding(20).frame(width: 380)
    }
    .confirmationDialog(
      removing.map { Copy.removeConfirmPrompt($0.connection) } ?? "",
      isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }),
      titleVisibility: .visible, presenting: removing
    ) { item in
      Button(Copy.removeConfirmButton, role: .destructive) {
        // The failure is on the connection's record: the inspector's error line shows it.
        if model.remove(id: item.connection.id) != nil {
          state.selection = item.id
          state.inspectorOverride = true
        }
      }
      .disabled(model.isBusy)
      Button(Copy.cancelButton, role: .cancel) {}
    }
  }

  /// The count is the segment's value, so VoiceOver reads "All, 3" and not one glued string.
  private func filterSegment(_ title: String, count: Int, muted: Int = 0) -> some View {
    let value = Copy.stackAtRiskCount(count, muted: muted)
    return Text("\(title) \(value)").accessibilityLabel(title).accessibilityValue(value)
  }

  /// `mutedAtRisk` labels the muted share of the At risk count, as the bird's does (QUO-449).
  private func toolbar(counts: [ConnectionFilter: Int], mutedAtRisk: Int) -> some View {
    HStack(spacing: 12) {
      Text(Copy.stackTitle).font(.headline)
      Picker(Copy.stackFilter, selection: $state.filter) {
        filterSegment(Copy.stackAll, count: counts[.all] ?? 0).tag(ConnectionFilter.all)
        filterSegment(Copy.stackAtRisk, count: counts[.atRisk] ?? 0, muted: mutedAtRisk).tag(ConnectionFilter.atRisk)
        filterSegment(Copy.stackFailing, count: counts[.failing] ?? 0).tag(ConnectionFilter.failing)
      }
      .pickerStyle(.segmented).labelsHidden().fixedSize()
      Spacer(minLength: 0)
      HStack(spacing: 4) {
        Image(systemName: "magnifyingglass").foregroundStyle(.secondary).accessibilityHidden(true)
        TextField(Copy.stackSearch, text: $state.query)
          .textFieldStyle(.plain).focused($searchFocused)
      }
      .padding(6)
      .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 6))
      .frame(minWidth: 110, idealWidth: 210, maxWidth: 240)
      let showsInspector = state.inspectorOverride ?? inspectorByDefault
      Button { state.inspectorOverride = !showsInspector } label: { Image(systemName: "sidebar.right") }
        .help(showsInspector ? Copy.stackHideDetails : Copy.stackShowDetails)
        .accessibilityLabel(showsInspector ? Copy.stackHideDetails : Copy.stackShowDetails)
      RefreshProgressLabel(progress: model.refreshProgress)
      Button { Task { await model.refresh() } } label: {
        Image(systemName: "arrow.clockwise")
      }
      .disabled(model.isBusy || model.refreshProgress.isChecking).keyboardShortcut("r")
      .help(Copy.refreshButton).accessibilityLabel(Copy.refreshButton)
      Button { model.beginAdding(on: .window) } label: { Image(systemName: "plus") }
        .disabled(model.isBusy).help(Copy.addConnectionButton).accessibilityLabel(Copy.addConnectionButton)
      Button { SettingsWindow.show(model: model) } label: { Image(systemName: "gearshape") }
        .keyboardShortcut(",").help(Copy.settingsButton).accessibilityLabel(Copy.settingsButton)
    }
    .buttonStyle(.borderless)
    .padding(.horizontal, 16).padding(.vertical, 12)
  }

  private func table(_ presented: [StackItem], shown: BalancesAsShown) -> some View {
    GeometryReader { geometry in
      // Preserve numeric columns at the minimum window width. Header and rows
      // share horizontal scrolling; only the rows scroll vertically.
      ScrollView(.horizontal) {
        VStack(spacing: 0) {
          BalanceTableHeader().padding(.trailing, 16)
          Divider()
          ScrollViewReader { scroll in
            ScrollView(.vertical) {
              LazyVStack(spacing: 0) {
                ForEach(presented) { item in
                  // Sorts the pool's history: once per row, shared with its label.
                  let eta = model.eta(for: item.row)
                  Button {
                    state.selection = item.id
                    tableFocused = true
                  } label: {
                    switch item {
                    case let .local(balance):
                      BalanceTableRow(
                        item: balance, eta: eta, health: shown.health(of: item),
                        selected: state.selection == item.id
                      )
                    }
                  }
                  .buttonStyle(.plain)
                  .accessibilityElement(children: .ignore)
                  .accessibilityLabel(rowLabel(item, eta: eta, shown: shown))
                  .accessibilityAddTraits(.isButton)
                  .accessibilityAddTraits(state.selection == item.id ? .isSelected : [])
                  .contextMenu {
                    TopUpButton(url: item.topupURL)
                    MuteButton(model: model, row: item.row)
                    if item.topupURL != nil || MuteButton.item(item.row) != nil { Divider() }
                    Group {
                      Button(Copy.renameMenuItem) { state.openConnectionField(.name, on: item.id) }
                      Button(Copy.replaceKeyButton) { state.openConnectionField(.key, on: item.id) }
                      Divider()
                      Button(Copy.removeConnectionMenuItem, role: .destructive) { removing = item }
                    }
                    .disabled(model.isBusy)
                  }
                  .id(item.id)
                }
              }
              .frame(width: max(StackLayout.tableMinWidth, geometry.size.width) - 16)
              .frame(maxWidth: .infinity, alignment: .leading)
            }
            .focusable().focusEffectDisabled().focused($tableFocused)
            .onKeyPress(.downArrow) { moveSelection(1, in: presented); return .handled }
            .onKeyPress(.upArrow) { moveSelection(-1, in: presented); return .handled }
            // Initial too: `show` selects before a fresh hosting controller mounts (QUO-180).
            .onChange(of: state.selection, initial: true) { _, key in
              if let key { scroll.scrollTo(key) }
            }
            .overlay {
              if presented.isEmpty {
                ContentUnavailableView {
                  Label {
                    Text(model.hasAnyConnection ? Copy.noMatchingBalances : Copy.notConnected)
                  } icon: {
                    if model.hasAnyConnection {
                      Image(systemName: "magnifyingglass")
                    } else {
                      LogoMarkImage(height: 40)
                    }
                  }
                } description: {
                  if model.hasAnyConnection { Text(Copy.stackNoMatchesNote) }
                } actions: {
                  if !model.hasAnyConnection {
                    EmptyStackAction(model: model).fixedSize()
                  }
                }
              }
            }
          }
        }
        .frame(width: max(StackLayout.tableMinWidth, geometry.size.width), height: geometry.size.height)
      }
    }
  }

  /// Name, balance, monitoring health and last success, then the ETA (QUO-262).
  private func rowLabel(_ item: StackItem, eta: BurnEta?, shown: BalancesAsShown) -> String {
    let relative = { (date: Date) in ConnectedView.relative(date, now: Date()) }
    switch item {
    case let .local(balance):
      return shown.health(of: item).rowAccessibilityLabel(
        name: balance.connection.name,
        summary: PoolRowView.summary(balance.row),
        extra: eta.map { [$0.long] } ?? [], relative: relative
      )
    }
  }

  private func moveSelection(_ offset: Int, in presented: [StackItem]) {
    guard !presented.isEmpty else { return }
    let current = presented.firstIndex { $0.id == state.selection } ?? (offset > 0 ? -1 : presented.count)
    state.selection = presented[min(presented.count - 1, max(0, current + offset))].id
  }

  @ViewBuilder private func inspector(_ presented: [StackItem], shown: BalancesAsShown) -> some View {
    if let item = presented.first(where: { $0.id == state.selection }) {
      switch item {
      case let .local(balance): BalanceInspector(
        model: model, item: balance, health: shown.health(of: item), drafts: state.drafts, connectionExpanded: state.connectionSettingsExpanded,
        fieldRequest: $state.connectionFieldRequest
      ).id(item.id)
      }
    } else {
      Text(Copy.selectBalance).foregroundStyle(.secondary).frame(maxHeight: .infinity)
    }
  }
}

/// Fixed columns; the connection column takes spare width.
private struct BalanceTableHeader: View {
  /// Wide enough for labels like "Pay-as-you-go Credits" (QUO-269; was 90).
  static let balanceWidth: CGFloat = 150

  var body: some View {
    HStack(spacing: 12) {
      Color.clear.frame(width: StatusCue.columnWidth, height: 1).padding(.trailing, -6)
      Text(Copy.connectionColumn).frame(maxWidth: .infinity, alignment: .leading)
      Text(Copy.balanceColumn).frame(width: BalanceTableHeader.balanceWidth, alignment: .leading)
      Text(Copy.remainingColumn).frame(width: 154, alignment: .trailing)
      Text(Copy.warnBelowField).frame(width: 74, alignment: .trailing)
      Text(Copy.checkedColumn).frame(width: 96, alignment: .leading)
    }
    .font(.caption).foregroundStyle(.secondary)
    .padding(.horizontal, 16).frame(height: 30)
  }
}

private struct BalanceTableRow: View {
  let item: PresentedBalance
  let eta: BurnEta?
  let health: MonitoringHealth
  let selected: Bool
  @Environment(\.referenceDate) private var referenceDate

  var body: some View {
    HStack(spacing: 12) {
      StatusCue(row: item.row, width: StatusCue.columnWidth)
      HStack(spacing: 6) {
        // Hidden, not removed, so a continuation row's cues line up under the name.
        ProviderLogo(provider: item.connection.provider).opacity(item.isFirstInGroup ? 1 : 0)
        VStack(alignment: .leading, spacing: 1) {
          // Connection-level, so once per group (QUO-463).
          if item.isFirstInGroup {
            Text(item.connection.name).lineLimit(1).truncationMode(.middle) // keeps a distinguishing suffix (QUO-269)
          }
          if item.row.missing {
            Label(Copy.compactMissingBalance, systemImage: "clock.badge.exclamationmark")
              .font(.caption).foregroundStyle(StatusIndicator.checkFailedTextColor)
          } else if item.isFirstInGroup {
            if case .offline = health {
              Label(Copy.oldBalanceNote, systemImage: "wifi.slash")
                .font(.caption).foregroundStyle(StatusIndicator.checkFailedTextColor)
            } else {
              CheckCue(health: health)
            }
          }
          NotMonitoredCue(row: item.row)
          MutedCue(row: item.row, symbol: false)
        }
      }
      .frame(maxWidth: .infinity, alignment: .leading).help(item.connection.name)
      VStack(alignment: .leading, spacing: 2) {
        Text(item.row.pool.label).foregroundStyle(.secondary).lineLimit(1).help(item.row.pool.label)
        if let eta {
          Text(eta.short).font(.caption).monospacedDigit().lineLimit(1)
            .foregroundStyle(item.row.alerts ? StatusIndicator.textColor(item.row.status) : Color.secondary)
            .help(eta.long)
        }
      }
      .frame(width: BalanceTableHeader.balanceWidth, alignment: .leading)
      VStack(alignment: .trailing, spacing: 5) {
        Text(PoolRowView.amount(item.row).replacingOccurrences(of: " of ", with: " / "))
          .monospacedDigit().fixedSize().foregroundStyle(PoolRowView.amountColor(item.row))
        BalanceMeter(row: item.row)
      }.frame(width: 154)
      Text(item.row.status == .unavailable ? "" : Format.balance(item.row.settings.low, unit: item.row.pool.unit))
        .monospacedDigit().fixedSize().frame(width: 74, alignment: .trailing)
      TimelineView(.periodic(from: .now, by: 30)) { context in
        let time = health.readingDate.map { ConnectedView.relative($0, now: referenceDate ?? context.date) }
        Text(time.map { health.isTrusted ? $0 : Copy.lastGoodShort($0) } ?? Copy.notCheckedYet)
          .font(.caption).foregroundStyle(.secondary)
          .frame(width: 96, alignment: .leading)
      }
    }
    .font(.callout)
    .opacity(item.row.muted ? MutedCue.dimming : 1)
    .padding(.horizontal, 16).frame(minHeight: 40)
    .background(selected ? Color(nsColor: .selectedContentBackgroundColor).opacity(0.18) : Color.clear)
    .contentShape(Rectangle())
    .overlay(alignment: .bottom) {
      if item.isLastInGroup { Color(nsColor: .separatorColor).opacity(0.4).frame(height: 0.5) }
    }
  }
}

struct BalanceMeter: View {
  let row: PoolRow
  @Environment(\.colorSchemeContrast) private var contrast

  /// Colored on alerting rows only (QUO-393): healthy and muted bars stay neutral.
  private var fill: Color {
    if row.muted { return .secondary }
    switch row.status {
    case .low: return Brand.gold
    case .critical, .empty: return .red
    default: return .secondary
    }
  }

  var body: some View {
    GeometryReader { geometry in
      if let scale = BalanceMeterScale(row) {
        ZStack(alignment: .leading) {
          Capsule().fill(Color.primary.opacity(contrast == .increased ? 0.2 : 0.08))
          Capsule().fill(fill).frame(width: geometry.size.width * scale.remaining)
          ForEach(0..<2) { index in
            let tick = index == 0 ? scale.critical : scale.low
            Rectangle().fill(Color.primary.opacity(0.65))
              .frame(width: 1, height: 7).offset(x: min(geometry.size.width - 1, geometry.size.width * tick))
          }
        }
      } else {
        Capsule().strokeBorder(Color.secondary, style: StrokeStyle(lineWidth: 1, dash: [2, 2]))
      }
    }
    .frame(height: 4).accessibilityHidden(true)
  }
}

/// The selected balance first, then what to do about it now, its warning
/// settings, and the shared connection's settings folded away (QUO-437).
private struct BalanceInspector: View {
  var model: AppModel
  let item: PresentedBalance
  let health: MonitoringHealth
  let drafts: DraftStore
  @State private var connectionExpanded: Bool
  @Binding private var fieldRequest: ConnectionField?
  @State private var fieldFocus: ConnectionFieldFocus?

  init(
    model: AppModel, item: PresentedBalance, health: MonitoringHealth, drafts: DraftStore, connectionExpanded: Bool = false,
    fieldRequest: Binding<ConnectionField?>
  ) {
    self.model = model
    self.item = item
    self.health = health
    self.drafts = drafts
    _connectionExpanded = State(initialValue: connectionExpanded)
    _fieldRequest = fieldRequest
  }

  private func focus(_ field: ConnectionField) {
    connectionExpanded = true
    fieldFocus = ConnectionFieldFocus(field: field, token: (fieldFocus?.token ?? 0) + 1)
  }

  var body: some View {
    ScrollViewReader { scroll in
      ScrollView {
        VStack(alignment: .leading, spacing: 20) {
          balance
          respond
          Divider()
          warnings
          Divider()
          connectionSettings
        }
        .padding(16).frame(maxWidth: .infinity, alignment: .leading)
      }
      .onChange(of: fieldFocus) { _, _ in
        withAnimation { scroll.scrollTo(Self.connectionSettingsID, anchor: .top) }
      }
      // Initial too: a request for another row arrives as this inspector mounts.
      .onChange(of: fieldRequest, initial: true) { _, field in
        guard let field else { return }
        fieldRequest = nil
        focus(field)
      }
    }
  }

  private static let connectionSettingsID = "connection-settings"

  // MARK: 1. The selected balance and its connection

  private var balance: some View {
    let record = model.monitor.record(for: item)
    return VStack(alignment: .leading, spacing: 8) {
      HStack(alignment: .firstTextBaseline, spacing: 8) {
        Text(item.row.pool.label).font(.headline).fixedSize(horizontal: false, vertical: true)
        Spacer(minLength: 0)
        StatusCue(row: item.row)
      }
      ConnectionTitle(connection: item.connection, font: .callout).foregroundStyle(.secondary)
      if item.row.missing {
        CheckCue(health: health)
        ErrorLine(message: record.message ?? Copy.missingBalance)
      } else {
        HealthLine(connection: item.connection, health: record.health)
        ErrorLine(message: record.message)
      }
      if record.error?.offersKeyReplacement == true {
        Button(Copy.replaceKeyButton) { focus(.key) }
      }
      LastCheckNote(record: record.message == nil ? nil : record.lastCheck)
      if !item.connection.monitoring.lastCheckMissedBalance { FailureStreakNote(connection: item.connection) }
      Text(PoolRowView.amount(item.row)).font(.title2.monospacedDigit()).fixedSize(horizontal: false, vertical: true)
      BalanceMeter(row: item.row)
      BalanceSparkline(points: model.sparkline(for: item.id), status: item.row.status)
      // One headline (QUO-271): the long ETA sentence, its measured rate and
      // the history span it rests on. "Collecting history" and "No
      // consumption observed" are different statements and stay distinct.
      if let eta = model.eta(for: item.row) {
        Text(eta.long).font(.callout.weight(.semibold).monospacedDigit())
        switch model.assessment(for: item.id) {
        case let .burning(burn, spanDays):
          Text(Copy.burningPerDay(Format.balance(burn.perDay, unit: item.row.pool.unit))
            + " · " + Copy.historyRange(days: spanDays))
            .font(.caption).foregroundStyle(.secondary)
        case let .noConsumption(spanDays):
          Text(Copy.historyRange(days: spanDays)).font(.caption).foregroundStyle(.secondary)
        case .collecting:
          EmptyView()
        }
      }
    }
  }

  // MARK: 2. Respond to the current state: immediate, never a draft

  private var respond: some View {
    VStack(alignment: .leading, spacing: 6) {
      HStack(spacing: 8) {
        TopUpButton(url: item.connection.provider.topupURL)
        InspectorMuteButton(model: model, row: item.row)
      }
      // The mute's end, or "Back from mute", on its own line.
      MutedCue(row: item.row)
      if item.row.muted {
        Text(Copy.mutedNote).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
      }
    }
  }

  // MARK: 3. Low-balance warnings: one drafted checkbox and Warn below, one Save

  private var warnings: some View {
    VStack(alignment: .leading, spacing: 12) {
      Text(Copy.lowBalanceWarnings).font(.headline)
      if item.row.status == .unavailable {
        Text(Copy.unavailableHint).font(.caption).foregroundStyle(.secondary)
      } else {
        // Saved state, not the draft: says what is in effect now.
        if !item.row.settings.monitored && !item.row.needsWarningReview {
          Text(Copy.warningsOff).font(.caption).foregroundStyle(.secondary)
        }
        PoolThresholdSettings(model: model, store: drafts, selectedBalance: item.id)
        if item.row.settings.monitored && model.notifications.permission == .denied {
          Text(Copy.notificationsOffNote).font(.caption).foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
        }
      }
    }
  }

  // MARK: 4. Connection settings, shared by every balance on the connection

  private var connectionSettings: some View {
    let connection = item.connection
    return DisclosureGroup(isExpanded: $connectionExpanded) {
      VStack(alignment: .leading, spacing: 12) {
        Text(Copy.connectionSettingsShared(connection.provider.displayName))
          .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        ManageConnectionView(model: model, connectionID: connection.id, embedded: true, fieldFocus: fieldFocus)
        if let note = ConnectedView.note(connection.provider) {
          Text(note).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
      }
      .padding(.top, 8)
    } label: {
      VStack(alignment: .leading, spacing: 2) {
        Text(Copy.connectionSettings).font(.headline)
        if WatchedBalances.offersChoice(connection) {
          Text(Copy.balancesShownSummary(shown: connection.poolRows.count, hidden: connection.hiddenPoolRows.count))
            .font(.caption).foregroundStyle(.secondary)
        }
      }
    }
    .id(Self.connectionSettingsID)
  }
}
