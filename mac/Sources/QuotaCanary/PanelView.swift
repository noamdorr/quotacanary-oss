import AppKit
import QuotaCanaryCore
import SwiftUI

enum Brand {
  static let gold = Color(red: 1, green: 196 / 255, blue: 0)
  static let goldNS = NSColor(red: 1, green: 196 / 255, blue: 0, alpha: 1)
}

/// The menu bar mark: native monochrome unless an unmuted monitored balance is
/// at risk or checks have stopped (gold, QUO-449). Color only, no count or badge
/// (QUO-391); VoiceOver still hears both.
struct BirdLabel: View {
  let active: Bool
  /// Worst unmuted monitored warning (QUO-131, QUO-465): changes the mark's color.
  var severity: AlertSeverity = .none
  var poolsAtRisk: Int = 0
  /// How many of `poolsAtRisk` are muted (QUO-449).
  var muted: Int = 0
  /// Connections whose checks have stopped (QUO-449).
  var stopped: Int = 0

  var body: some View {
    Image(nsImage: Self.image(active: active, severity: BalancesAsShown.birdSeverity(severity, stopped: stopped)))
      .accessibilityElement(children: .ignore)
      .accessibilityLabel(BalancesAsShown.birdAccessibility(
        severity: severity, atRisk: poolsAtRisk, muted: muted, stopped: stopped
      ))
  }

  /// Point height of the mark in the menu bar (QUO-171).
  static let menuBarHeight: CGFloat = 16

  static func image(active _: Bool, severity: AlertSeverity = .none) -> NSImage {
    if severity != .none { return alertImage(severity) }
    let base = LogoMark.image(height: menuBarHeight)
    base.accessibilityDescription = Copy.birdAccessibility
    return base
  }
}

/// The menu bar panel's own window. A `.window` style MenuBarExtra stays up
/// after it loses key status, so the full window and Settings put it away before
/// they come forward (QUO-390); otherwise it covers the window just opened.
@MainActor
enum MenuBarPanel {
  private(set) static weak var window: NSWindow?

  static var isPresented: Bool {
    guard let window, window.isVisible else { return false }
    return Entrance.placed(window.frame, on: NSScreen.screens.map(\.frame))
  }

  /// orderOut, not close: SwiftUI owns this window, and closing a window
  /// someone else retains can over-release it.
  static func dismiss() {
    if let window, window.isVisible { window.orderOut(nil) }
  }

  /// Records the window hosting the panel, once SwiftUI has placed it.
  /// `onClose` runs when it leaves the screen. Losing key is not that: another
  /// app coming forward takes key and leaves the panel showing (QUO-457).
  struct Reader: NSViewRepresentable {
    var onClose: @MainActor () -> Void = {}
    func makeNSView(context _: Context) -> NSView { ReaderView(onClose: onClose) }
    func updateNSView(_: NSView, context _: Context) {}
  }

  private final class ReaderView: NSView {
    let onClose: @MainActor () -> Void
    private var observer: NSObjectProtocol?

    init(onClose: @escaping @MainActor () -> Void) {
      self.onClose = onClose
      super.init(frame: .zero)
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) { fatalError() }

    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      if let observer { NotificationCenter.default.removeObserver(observer) }
      observer = nil
      guard let window else { return }
      MenuBarPanel.window = window
      observer = NotificationCenter.default.addObserver(
        forName: NSWindow.didChangeOcclusionStateNotification, object: window, queue: .main
      ) { [weak self, weak window] _ in
        MainActor.assumeIsolated { if window?.isVisible == false { self?.onClose() } }
      }
    }
  }
}

struct PanelView: View {
  /// The tallest the popover gets (QUO-445). The smallest supported screen is
  /// a 13-inch display at 1280 by 800: 776 points under the menu bar, less the
  /// gap below it and a bottom Dock at its default size.
  static let maxHeight: CGFloat = 700
  /// Each list's own limit, ten and a half one-line rows (QUO-440).
  static let listCap: CGFloat = 294
  /// What the quiet list keeps under a long Needs attention list.
  static let quietFloor: CGFloat = 98
  /// A row not yet measured.
  static let rowEstimate: CGFloat = 28

  /// How one list sits in the popover: `height` is the room it takes;
  /// `scroll` the visible scroll height when rows are hidden, nil in full.
  struct ListFit: Equatable {
    var height: CGFloat
    var scroll: CGFloat?
  }

  /// Both lists from their row heights and the height of everything else
  /// (QUO-445). Needs attention comes first and the quiet list keeps
  /// `quietFloor`; together they never push the popover past `maxHeight`.
  /// Once either scrolls the popover is as tall as it gets, so a row added
  /// below the cut never shrinks it.
  static func fit(attention: [CGFloat], quiet: [CGFloat], chrome: CGFloat) -> (attention: ListFit, quiet: ListFit) {
    let room = max(maxHeight - chrome, 0)
    let quietFull = quiet.reduce(0, +)
    let attentionRoom = max(min(listCap, room - min(quietFull, quietFloor)), min(attention.reduce(0, +), 42))
    let attentionFit = fit(attention, in: attentionRoom)
    return (attentionFit, fit(quiet, in: max(min(listCap, room - attentionFit.height), 0)))
  }

  /// A list in full when it fits, else scrolling in `room` with the cut
  /// between a third and two thirds of the way down a row, because a clean
  /// cut reads as the end of the list (QUO-440). What the cut gives back
  /// stays as space below.
  static func fit(_ rows: [CGFloat], in room: CGFloat) -> ListFit {
    let full = rows.reduce(0, +)
    guard full > room else { return ListFit(height: full, scroll: nil) }
    var top: CGFloat = 0
    var previousCut: CGFloat?
    for row in rows {
      if room < top + row / 3 { return ListFit(height: room, scroll: previousCut ?? room) }
      if room < top + row { return ListFit(height: room, scroll: min(room, top + row * 2 / 3)) }
      previousCut = top + row * 2 / 3
      top += row
    }
    return ListFit(height: room, scroll: room)
  }

  var model: AppModel
  @Environment(\.referenceDate) private var referenceDate
  /// Measured row heights by line id, and the height of everything but the lists.
  @State private var rowHeights: [String: CGFloat] = [:]
  @State private var chrome: CGFloat = 0

  var body: some View {
    if model.showsConnectForm { connectPanel } else { quietPanel }
  }

  private var quietPanel: some View {
    let shown = model.shown
    let panel = shown.panel
    let heights = { (lines: [BalancesAsShown.PanelLine]) in lines.map { rowHeights[$0.id] ?? Self.rowEstimate } }
    let fit = Self.fit(attention: heights(panel.attention), quiet: heights(panel.quiet), chrome: chrome)
    return VStack(alignment: .leading, spacing: 6) {
      HStack(spacing: 8) {
        LogoMarkImage(height: 14).foregroundStyle(Brand.gold)
        Text(Copy.appName).fontWeight(.semibold)
        Spacer(minLength: 0)
        if model.refreshProgress != .idle {
          RefreshProgressLabel(progress: model.refreshProgress)
        } else {
          TimelineView(.periodic(from: .now, by: 30)) { context in
            Text(shown.freshness(isBusy: model.isBusy).text { ConnectedView.relative($0, now: referenceDate ?? context.date) })
              .font(.caption).foregroundStyle(.secondary).lineLimit(1)
          }
        }
        Button { Task { await model.refresh() } } label: {
          Image(systemName: "arrow.clockwise")
        }
        .buttonStyle(.borderless).keyboardShortcut("r").disabled(model.isBusy || model.refreshProgress.isChecking)
        .help(Copy.refreshButton).accessibilityLabel(Copy.refreshButton)
      }
      .padding(.horizontal, 8).padding(.vertical, 6)
      if !panel.attention.isEmpty {
        section(Copy.attentionSection, count: fit.attention.scroll == nil ? nil : panel.attention.count)
        list(fit.attention) { rows(panel.attention, topUp: true, shown: shown) }
      }
      if panel.quietCount > 0 {
        if !panel.attention.isEmpty { Divider().padding(.horizontal, 8) }
        section(panel.quietHeading, count: fit.quiet.scroll == nil ? nil : panel.quiet.count)
        list(fit.quiet) { rows(panel.quiet, topUp: false, shown: shown) }
      }
      if let notice = model.loadNotice { ErrorLine(message: notice).padding(.horizontal, 8) }
      if model.addingOn == nil {
        MonitoringSetup(model: model).padding(.horizontal, 8)
      }
      UpdateReadyLine(updater: model.updater, model: model)
      Divider().padding(.horizontal, 8)
      menuAction(Copy.addConnectionMenu) { model.beginAdding(on: .panel) }.disabled(model.isBusy)
      menuAction(Copy.settingsButton, shortcut: "⌘,") { SettingsWindow.show(model: model) }.keyboardShortcut(",")
      menuAction(Copy.openWindowButton) { StackWindow.show(model: model) }
      Divider().padding(.horizontal, 8)
      menuAction(Copy.quitButton, shortcut: "⌘Q") { NSApplication.shared.terminate(nil) }.keyboardShortcut("q")
    }
    .font(.body).padding(6).frame(width: 380)
    // Everything but the lists, for the next fit (QUO-445).
    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { total in
      let measured = total - fit.attention.height - fit.quiet.height
      if abs(measured - chrome) > 0.5 { chrome = measured }
    }
  }

  /// `count`, when rows are hidden, says how many the list holds (QUO-445).
  private func section(_ title: String, count: Int? = nil) -> some View {
    Text(count.map { Copy.sectionCount(title, $0) } ?? title).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
      .padding(.horizontal, 8).padding(.top, 4)
  }

  @ViewBuilder
  private func list<Rows: View>(_ fit: ListFit, @ViewBuilder rows: () -> Rows) -> some View {
    if let scroll = fit.scroll {
      ScrollView { rows() }.frame(height: scroll).frame(height: fit.height, alignment: .top)
    } else { rows() }
  }

  private func rows(_ lines: [BalancesAsShown.PanelLine], topUp: Bool, shown: BalancesAsShown) -> some View {
    VStack(spacing: 0) {
      ForEach(lines) { item in
        line(item, topUp: topUp, shown: shown)
          .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height in
            if abs((rowHeights[item.id] ?? 0) - height) > 0.5 { rowHeights[item.id] = height }
          }
      }
    }
  }

  /// `topUp` adds the visible "Top up" button (Needs attention rows only).
  @ViewBuilder
  private func line(_ line: BalancesAsShown.PanelLine, topUp: Bool, shown: BalancesAsShown) -> some View {
    switch line {
    case let .localFailure(failure): failureRow(failure)
    case let .local(connection, row, extra):
      let health = shown.health(of: connection, row: row)
      balanceRow(connection, row: row, extra: extra, topUp: topUp && row.warns, health: health)
    }
  }

  private func balanceRow(
    _ connection: Connection, row: PoolRow, extra: Int, topUp: Bool, health: MonitoringHealth
  ) -> some View {
    HStack(spacing: 4) {
      if health.isTrusted {
        balanceRowButton(connection, row: row, extra: extra)
      } else {
        TimelineView(.periodic(from: .now, by: 30)) { context in
          let cue = health.cue { ConnectedView.relative($0, now: referenceDate ?? context.date) }
          balanceRowButton(connection, row: row, extra: extra, cue: cue)
        }
      }
      if topUp {
        TopUpButton(url: connection.provider.topupURL).buttonStyle(.bordered).controlSize(.small)
        MuteMenuButton(model: model, row: row).buttonStyle(.bordered).controlSize(.small)
      }
    }
    .contextMenu {
      TopUpButton(url: connection.provider.topupURL)
      MuteButton(model: model, row: row)
    }
  }

  private func balanceRowButton(_ connection: Connection, row: PoolRow, extra: Int, cue: String? = nil) -> some View {
    // Sorts the pool's history: once per row, shared with its label.
    let eta = cue == nil ? model.eta(for: row) : nil
    let review = row.needsWarningReview
    let note = review ? Copy.hunterReview : (row.backFromMute ? Copy.backFromMute : nil)
    let summary = [connection.name, cue, PoolRowView.summary(row, eta: eta)].compactMap { $0 }.joined(separator: ", ")
    return Button { StackWindow.show(model: model, selecting: row.key) } label: {
      AdaptiveRowLine(
        name: connection.name, detail: row.pool.label,
        nameNote: cue != nil ? Copy.oldBalanceNote : note
      ) {
        StatusCue(row: row)
        ProviderLogo(provider: connection.provider)
      } trailing: { withCaption in
        NotMonitoredCue(row: row, compact: true)
        if row.muted { MutedCue(row: row) }
        // The short run-out time beside the amount (QUO-401); a muted row dims it with the rest.
        if withCaption, let caption = PoolRowView.etaCaption(row, eta: eta, enabled: model.showsRunOutInPanel) {
          Text(caption).font(.caption).monospacedDigit().foregroundStyle(.secondary).lineLimit(1).fixedSize()
        }
        Text(Self.compactAmount(row)).monospacedDigit().fixedSize().foregroundStyle(PoolRowView.amountColor(row))
        if extra > 0 { Text("+\(extra)").foregroundStyle(.secondary).fixedSize() }
      }
      .opacity(row.muted ? MutedCue.dimming : 1)
    }
    .buttonStyle(QuietMenuStyle())
    .help(summary)
    .accessibilityElement(children: .ignore)
    .accessibilityLabel(summary
      + (review ? ", " + Copy.hunterReview : "")
      + (extra > 0 ? ", " + Copy.additionalBalances(extra) : ""))
  }

  private func failureRow(_ failure: BalancesAsShown.LocalFailure) -> some View {
    let connection = failure.connection
    return TimelineView(.periodic(from: .now, by: 30)) { context in
      let lastGood = HealthLine.text(connection: connection, health: failure.health, now: referenceDate ?? context.date)
      let reason = failure.reason
      Button { StackWindow.show(model: model, connectionID: connection.id) } label: {
        AdaptiveRowLine(name: connection.name, detail: failure.detail) {
          Image(systemName: "clock.badge.exclamationmark").frame(width: 14)
          ProviderLogo(provider: connection.provider)
        } trailing: { _ in
          Text(connection.lastGoodCheck.map { Copy.lastGoodShort(ConnectedView.relative($0, now: referenceDate ?? context.date)) } ?? Copy.noGoodCheckYet)
            .font(.caption).foregroundStyle(.secondary).fixedSize()
        }
      }
      .buttonStyle(QuietMenuStyle())
      .help("\(connection.name), \(reason), \(lastGood)")
      .accessibilityElement(children: .ignore)
      .accessibilityLabel("\(connection.name), \(reason), \(lastGood)")
    }
  }

  private func menuAction(_ title: String, shortcut: String = "", action: @escaping () -> Void) -> some View {
    Button(action: action) {
      HStack { Text(title); Spacer(); Text(shortcut).foregroundStyle(.secondary) }
    }.buttonStyle(QuietMenuStyle())
  }

  static func compactAmount(_ row: PoolRow) -> String {
    PoolRowView.amount(row).replacingOccurrences(of: " of ", with: " / ")
  }

  private var connectPanel: some View {
    VStack(alignment: .leading, spacing: 12) {
      HStack(spacing: 8) {
        LogoMarkImage(height: 17).foregroundStyle(Brand.gold)
        Text(Copy.appName).font(.title3.weight(.semibold))
        Spacer()
        if model.hasAnyConnection {
          Button { StackWindow.show(model: model) } label: {
            Image(systemName: "arrow.up.forward.app")
          }
          .help(Copy.openWindowButton)
          .accessibilityLabel(Copy.openWindowButton)
          .buttonStyle(.borderless)
        }
      }

      AlertProblemLine(model: model, alerts: model.alerts, notifications: model.notifications)
      if model.hasAnyConnection { PanelActions(model: model) }
      UpdateReadyLine(updater: model.updater, model: model)
      if model.showsConnectForm { ConnectStep(model: model) }

      Divider()
      HStack {
        if model.hasAnyConnection {
          Button(Copy.openWindowButton) { StackWindow.show(model: model) }.buttonStyle(.borderless)
        } else {
          // Diagnostics live in Settings, out of the setup flow (QUO-270).
          Button(Copy.settingsButton) { SettingsWindow.show(model: model) }.buttonStyle(.borderless)
        }
        Spacer()
        Button(Copy.quitButton) { NSApplication.shared.terminate(nil) }
          .keyboardShortcut("q")
          .buttonStyle(.borderless)
      }
      .font(.callout)
    }
    .padding(16)
    .frame(width: 380)
  }

}

private struct QuietMenuStyle: ButtonStyle {
  @Environment(\.isEnabled) private var isEnabled
  @State private var hovered = false

  func makeBody(configuration: Configuration) -> some View {
    configuration.label
      .frame(maxWidth: .infinity, minHeight: 28, alignment: .leading)
      .padding(.horizontal, 8)
      .contentShape(Rectangle())
      .background((hovered || configuration.isPressed) && isEnabled
        ? Color(nsColor: .selectedContentBackgroundColor).opacity(0.18) : .clear,
        in: RoundedRectangle(cornerRadius: 5))
      .onHover { hovered = $0 }
  }
}

struct ConnectForm: View {
  @Bindable var model: AppModel
  /// Tool search first, then the picked tool's first credential (QUO-270).
  @FocusState private var searchFocused: Bool
  @FocusState private var keyFocused: Bool

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      Text(model.provider.map { Copy.connectTitle($0.displayName) } ?? Copy.connectTitleNothingPicked)
        .font(.subheadline.weight(.semibold))
      ProviderList(model: model, searchFocused: $searchFocused)
        .disabled(model.isBusy)
      ErrorLine(message: model.catalogDiagnostic)
      // Nothing to name or key until a tool is picked (QUO-456).
      if let provider = model.provider { pickedToolFields(provider) }
      HStack {
        Button(Copy.connectButton, action: submit)
          .buttonStyle(.borderedProminent)
          .keyboardShortcut(.defaultAction)
          .disabled(model.isBusy || !model.keyEntryOpen || model.connectNameError != nil)
        if model.isBusy {
          ProgressView().controlSize(.small)
          Text(Copy.connecting).font(.caption).foregroundStyle(.secondary)
        }
        Spacer()
        if model.hasAnyConnection {
          Button(Copy.cancelButton) { model.cancelAdding() }
            .keyboardShortcut(.cancelAction)
            .disabled(model.isBusy)
        }
      }
      ErrorLine(message: model.loadNotice)
      ErrorLine(message: model.errorMessage)
    }
    .onAppear { searchFocused = true }
    .onChange(of: model.provider) { _, picked in if picked != nil { keyFocused = true } }
  }

  @ViewBuilder private func pickedToolFields(_ provider: ProviderID) -> some View {
    // Every field keeps a visible label once filled (QUO-270).
    VStack(alignment: .leading, spacing: 3) {
      Text(Copy.nameField).font(.callout)
      TextField(Copy.nameField, text: $model.nameInput, prompt: Text(model.suggestedName))
        .labelsHidden()
        .textFieldStyle(.roundedBorder)
        .onSubmit(submit)
        .disabled(model.isBusy)
    }
    ErrorLine(message: model.connectNameError)
    if provider.credentialFields.isEmpty {
      VStack(alignment: .leading, spacing: 3) {
        Text(Copy.keyLabel(provider.displayName)).font(.callout)
        SecureField(Copy.keyLabel(provider.displayName), text: $model.keyInput, prompt: Text(""))
          .labelsHidden()
          .textFieldStyle(.roundedBorder)
          .focused($keyFocused)
          .onSubmit(submit)
          .disabled(model.isBusy || !model.keyEntryOpen)
      }
    } else {
      CredentialInputs(
        fields: provider.credentialFields, values: $model.credentialInputs, firstFocused: $keyFocused,
        onSubmit: submit
      )
      .disabled(model.isBusy || !model.keyEntryOpen)
    }
    if provider == .hunter {
      Text(Copy.hunterAllowanceNote)
        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }
    if let requirement = Copy.keyRequirement(provider.rawValue) {
      Text(requirement)
        .font(.caption)
        .foregroundStyle(.secondary)
        .fixedSize(horizontal: false, vertical: true)
    }
    Text(Copy.keyStorageNote(provider.displayName))
      .font(.caption)
      .foregroundStyle(.secondary)
      .fixedSize(horizontal: false, vertical: true)
  }

  private func submit() {
    Task { await model.connect() }
  }
}

/// The connect form's tool picker (QUO-241): a search field over a scrolling
/// list of logo rows. Typing only narrows the list (QUO-267); a click, or
/// Return on the row the arrow keys highlight, picks.
struct ProviderList: View {
  @Bindable var model: AppModel
  var searchFocused: FocusState<Bool>.Binding
  @State private var highlighted: ProviderID?

  private var rows: [ProviderID] { ProviderSearch.filter(model.providerSearch, among: model.availableProviders) }

  /// 26-point rows 1 point apart, 4 points above and below; room for the
  /// no-matches note when nothing is listed.
  private var listHeight: CGFloat {
    let shown = CGFloat(ProviderPicker.visibleRows(rows.count))
    return shown == 0 ? 60 : shown * 26 + (shown - 1) + 8
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 6) {
      TextField(Copy.providerSearchPlaceholder, text: $model.providerSearch)
        .textFieldStyle(.roundedBorder)
        .focused(searchFocused)
        .onKeyPress(.downArrow) { moveHighlight(by: 1); return .handled }
        .onKeyPress(.upArrow) { moveHighlight(by: -1); return .handled }
        // Return picks here rather than submitting the form.
        .onKeyPress(.return) {
          if let highlighted { model.provider = highlighted }
          return .handled
        }
      ScrollViewReader { proxy in
        ScrollView {
          LazyVStack(spacing: 1) {
            ForEach(rows) { row($0).id($0) }
          }
          .padding(.vertical, 4)
        }
        // Rows sit on the panel, no well, and the list fits them (QUO-347).
        .frame(height: listHeight)
        .overlay { if rows.isEmpty { noMatches } }
        .onChange(of: highlighted) { _, id in if let id { proxy.scrollTo(id) } }
        .onAppear { if let picked = model.provider { proxy.scrollTo(picked, anchor: .center) } }
      }
      .accessibilityElement(children: .contain)
      .accessibilityLabel(Copy.providerPicker)
    }
    .onChange(of: rows, initial: true) { _, rows in
      highlighted = ProviderPicker.highlight(current: model.provider, search: model.providerSearch, in: rows)
    }
    .onChange(of: model.provider) { _, provider in highlighted = provider }
  }

  /// Focus stays in the search field while the arrows move the highlight, so
  /// VoiceOver hears the row it landed on.
  private func moveHighlight(by step: Int) {
    highlighted = ProviderPicker.move(highlighted, by: step, in: rows)
    if let highlighted { AccessibilityNotification.Announcement(highlighted.displayName).post() }
  }

  private func row(_ provider: ProviderID) -> some View {
    let selected = provider == model.provider
    return Button { model.provider = provider } label: {
      HStack(spacing: 8) {
        ProviderLogo(provider: provider)
        Text(provider.displayName).lineLimit(1)
        Spacer(minLength: 4)
        if selected {
          Image(systemName: "checkmark").font(.caption.weight(.semibold)).foregroundStyle(Color.accentColor)
        }
      }
      .padding(.horizontal, 6)
      .frame(minHeight: 26)
      .contentShape(Rectangle())
      .background(
        selected ? Color.accentColor.opacity(0.18) : provider == highlighted ? Color.primary.opacity(0.07) : .clear,
        in: RoundedRectangle(cornerRadius: 5)
      )
    }
    .buttonStyle(.plain)
    .onHover { if $0 { highlighted = provider } }
    .accessibilityAddTraits(selected ? .isSelected : [])
  }

  private var noMatches: some View {
    VStack(spacing: 6) {
      Text(Copy.noMatchingTools).foregroundStyle(.secondary)
      Button(Copy.clearSearch) { model.providerSearch = "" }
    }
    .font(.callout)
  }
}

/// One input per value of a multi-value credential (QUO-251): plain text for
/// ids, secure for secrets, each under a label that stays once filled (QUO-270).
struct CredentialInputs: View {
  let fields: [CredentialField]
  @Binding var values: [String: String]
  /// Focus for the first field, when the form moves there after a pick.
  var firstFocused: FocusState<Bool>.Binding?
  let onSubmit: () -> Void

  var body: some View {
    ForEach(fields, id: \.name) { field in
      let text = Binding(get: { values[field.name, default: ""] }, set: { values[field.name] = $0 })
      VStack(alignment: .leading, spacing: 3) {
        Text(field.label).font(.callout)
        Group {
          if field.isSecret {
            SecureField(field.label, text: text, prompt: Text(""))
          } else {
            TextField(field.label, text: text, prompt: Text(""))
          }
        }
        .labelsHidden()
        .textFieldStyle(.roundedBorder)
        .onSubmit(onSubmit)
        .focused(field.name == fields.first?.name ? firstFocused : nil)
      }
    }
  }
}

private extension View {
  @ViewBuilder func focused(_ binding: FocusState<Bool>.Binding?) -> some View {
    if let binding { focused(binding) } else { self }
  }
}

/// One connection: its pools (one row each), when it was checked, and any
/// error from its last refresh.
struct ConnectedView: View {
  var model: AppModel
  let connection: Connection
  var onlyAtRisk = false

  var body: some View {
    VStack(alignment: .leading, spacing: 6) {
      HStack(alignment: .firstTextBaseline) {
        ConnectionTitle(connection: connection)
        Spacer(minLength: 8)
        Button(Copy.manageButton) { StackWindow.show(model: model, connectionID: connection.id) }
          .buttonStyle(.borderless)
          .font(.caption)
          .accessibilityLabel(Copy.manageAccessibility(connection.name))
      }

      ForEach(ConnectionPresentation.rankedPools(connection.poolRows).filter { !onlyAtRisk || $0.alerts }) { PoolRowView(row: $0) }

      let record = model.monitor.record(for: connection.id)
      HealthLine(connection: connection, health: record.health)
      // Why the last check failed sits with its health line (QUO-133).
      ErrorLine(message: record.message)
      FailureStreakNote(connection: connection)
    }
  }

  static func note(_ provider: ProviderID) -> String? { provider.note }

  static func relative(_ date: Date, now: Date) -> String {
    if now.timeIntervalSince(date) < 60 { return Copy.justNow }
    return relativeFormatter.localizedString(for: date, relativeTo: now)
  }

  /// One for every row and line. Pinned to English: the copy around it is English-only (QUO-356).
  private static let relativeFormatter: RelativeDateTimeFormatter = {
    let formatter = RelativeDateTimeFormatter()
    formatter.locale = Locale(identifier: "en")
    formatter.unitsStyle = .full
    return formatter
  }()
}

/// Refresh, Settings, and Add connection, below the connections.
struct PanelActions: View {
  var model: AppModel

  var body: some View {
    VStack(alignment: .leading, spacing: 6) {
      HStack {
        Button(Copy.refreshButton) { Task { await model.refresh() } }
          .keyboardShortcut("r")
          .disabled(model.isBusy || model.refreshProgress.isChecking)
        if model.isBusy {
          ProgressView().controlSize(.small)
          Text(Copy.refreshing).font(.caption).foregroundStyle(.secondary)
        } else {
          RefreshProgressLabel(progress: model.refreshProgress)
        }
        Spacer()
        Button(Copy.settingsButton) { SettingsWindow.show(model: model) }
          .keyboardShortcut(",")
      }
      if !model.isAddingInPanel {
        Button {
          model.beginAdding(on: .panel)
        } label: {
          Label(Copy.addConnectionButton, systemImage: "plus")
        }
        .buttonStyle(.borderless)
        .disabled(model.isBusy)
      }
      DiagnosticsExportRow(model: model)
    }
    .padding(10)
    .modifier(PanelControlMaterial())
  }
}

struct ErrorLine: View {
  let message: String?

  var body: some View {
    if let message {
      Label(message, systemImage: "exclamationmark.triangle.fill")
        .font(.caption)
        .foregroundStyle(.red)
        .fixedSize(horizontal: false, vertical: true)
    }
  }
}

// MARK: - Freshness and start at login (QUO-132)

/// One caption per connection: checking, when it was last read, or why not.
struct HealthLine: View {
  let connection: Connection
  let health: ConnectionHealth?
  @Environment(\.referenceDate) private var referenceDate

  var body: some View {
    TimelineView(.periodic(from: .now, by: 30)) { context in
      Label {
        Text(Self.text(connection: connection, health: health, now: referenceDate ?? context.date))
      } icon: {
        if let symbol = Self.symbol(health) { Image(systemName: symbol) }
      }
      .labelStyle(HealthLabelStyle())
      .font(.caption)
      .foregroundStyle(.secondary)
      .fixedSize(horizontal: false, vertical: true)
    }
  }

  static func text(connection: Connection, health: ConnectionHealth?, now: Date) -> String {
    let lastRead = connection.lastGoodCheck
    func ago(_ date: Date) -> String { ConnectedView.relative(date, now: now) }
    switch health {
    case .checking:
      return Copy.checkingNow
    case let .offline(lastSuccess):
      return (lastSuccess ?? lastRead).map { Copy.offlineLastGoodCheck(ago($0)) } ?? Copy.offlineNotCheckedYet
    case let .failed(lastSuccess, _):
      return (lastSuccess ?? lastRead).map { Copy.lastGoodCheck(ago($0)) } ?? Copy.noGoodCheckYet
    case let .ok(lastSuccess):
      return Copy.checked(ago(lastSuccess))
    case nil where connection.monitoring.consecutiveFailures > 0 || connection.monitoring.hasLocalFailure || connection.hasMissingBalances:
      // Relaunched mid-incident: the saved reading is the last good one, not a fresh check.
      return lastRead.map { Copy.lastGoodCheck(ago($0)) } ?? Copy.noGoodCheckYet
    case nil:
      return lastRead.map { Copy.checked(ago($0)) } ?? Copy.notCheckedYet
    }
  }

  static func symbol(_ health: ConnectionHealth?) -> String? {
    switch health {
    case .checking: return "arrow.triangle.2.circlepath"
    case .offline: return "wifi.slash"
    // Stale on purpose: never mistaken for a fresh "Checked" line (QUO-133).
    case .failed: return "clock.badge.exclamationmark"
    default: return nil
    }
  }
}

private struct HealthLabelStyle: LabelStyle {
  func makeBody(configuration: Configuration) -> some View {
    HStack(spacing: 4) {
      configuration.icon
      configuration.title
    }
  }
}

/// First-run question, shown once something is connected. Disappears once
/// answered; a refusal from macOS stays visible next to the buttons.
struct LoginPromptRow: View {
  var login: StartAtLogin

  var body: some View {
    VStack(alignment: .leading, spacing: 6) {
      Text(Copy.startAtLoginPromptTitle).font(.subheadline.weight(.semibold))
      HStack {
        Button(Copy.startAtLoginEnable) { login.answerPrompt(enable: true) }
        Button(Copy.startAtLoginNotNow) { login.answerPrompt(enable: false) }
      }
      ErrorLine(message: login.errorMessage)
    }
    .padding(10)
    .frame(maxWidth: .infinity, alignment: .leading)
    .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Color(nsColor: .separatorColor)))
  }
}

// MARK: - Notifications (QUO-131)

extension BirdLabel {
  static func accessibility(_ severity: AlertSeverity) -> String { Copy.birdAccessibility(severity) }

  /// Color alone (QUO-391): gold for low, red for critical and empty. The
  /// panel and the VoiceOver label carry the non-color channel.
  static func alertImage(_ severity: AlertSeverity) -> NSImage {
    let color: NSColor = severity == .low ? Brand.goldNS : .systemRed
    let image = LogoMark.image(height: menuBarHeight, color: color)
    image.accessibilityDescription = accessibility(severity)
    return image
  }
}

/// The same system-wide status and opt-ins follow the last setup step
/// on both surfaces. A checked warning box only opts in that balance.
struct MonitoringSetup: View {
  let model: AppModel

  private var loginStatus: String {
    let login = model.startAtLogin
    if login.needsApproval { return Copy.loginPending }
    return login.isOn ? Copy.loginOn : Copy.loginOff
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 6) {
      // One question at a time. Each choice is independent.
      if model.showsAlertsPrompt {
        AlertsPromptRow(model: model, notifications: model.notifications)
      } else if model.showsLoginPrompt {
        LoginPromptRow(login: model.startAtLogin)
      } else if model.showsUpdatePrompt {
        UpdatePromptRow(updater: model.updater)
      }
      VStack(alignment: .leading, spacing: 3) {
        Text(model.notifications.statusLine)
        HStack(spacing: 10) {
          Text(loginStatus)
          Button(Copy.alertsManage) { SettingsWindow.show(model: model, pane: .general) }
            .buttonStyle(.link)
        }
        Text(Copy.monitoringLimits).foregroundStyle(.secondary)
        if model.alerts.problem == .failed {
          Label(Copy.undeliveredFailed, systemImage: "bell.slash").foregroundStyle(.red)
        }
      }
      .font(.caption)
      .fixedSize(horizontal: false, vertical: true)
    }
  }
}

// MARK: - Updates (QUO-139)

/// "Check for updates automatically?" Either answer settles it; Settings can change it later.
struct UpdatePromptRow: View {
  var updater: Updater

  var body: some View {
    VStack(alignment: .leading, spacing: 6) {
      Text(Copy.updatesPromptTitle).font(.subheadline.weight(.semibold))
      Text(Copy.updatesPromptBody)
        .font(.caption)
        .foregroundStyle(.secondary)
        .fixedSize(horizontal: false, vertical: true)
      HStack {
        Button(Copy.updatesEnable) { updater.answerPrompt(enable: true) }
        Button(Copy.updatesNotNow) { updater.answerPrompt(enable: false) }
      }
    }
    .padding(10)
    .frame(maxWidth: .infinity, alignment: .leading)
    .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Color(nsColor: .separatorColor)))
  }
}

/// The panel's only update line: a verified download is waiting. Opens Settings.
struct UpdateReadyLine: View {
  var updater: Updater
  let model: AppModel

  var body: some View {
    if let line = updater.panelLine {
      Button { SettingsWindow.show(model: model) } label: {
        Label(line, systemImage: "arrow.down.circle")
          .font(.caption)
          .fixedSize(horizontal: false, vertical: true)
      }
      .buttonStyle(.borderless)
    }
  }
}

/// "Turn on alerts?" after the first successful connection. Either answer
/// keeps the connection and the panel warnings exactly as they are.
struct AlertsPromptRow: View {
  var model: AppModel
  var notifications: NotificationSettings

  var body: some View {
    VStack(alignment: .leading, spacing: 6) {
      Text(Copy.alertsPromptTitle).font(.subheadline.weight(.semibold))
      Text(Copy.alertsPromptBody)
        .font(.caption)
        .foregroundStyle(.secondary)
        .fixedSize(horizontal: false, vertical: true)
      HStack {
        Button(Copy.alertsEnable) { Task { await model.answerAlertsPrompt(enable: true) } }
        Button(Copy.alertsNotNow) { Task { await model.answerAlertsPrompt(enable: false) } }
      }
      ErrorLine(message: notifications.promptError)
    }
    .padding(10)
    .frame(maxWidth: .infinity, alignment: .leading)
    .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Color(nsColor: .separatorColor)))
  }
}

/// Says truthfully when a due warning did not reach macOS. Hidden while the
/// first-run question is on screen (that row is the fix).
struct AlertProblemLine: View {
  var model: AppModel
  /// Balances and monitoring (QUO-133): one evaluator.
  var alerts: AlertEvaluator
  var notifications: NotificationSettings

  var body: some View {
    if let problem = alerts.problem,
       problem == .failed || problem == .notSubmitted(notifications.permission),
       !notifications.showsPrompt(hasConnections: model.hasAnyConnection)
    {
      Label(problem.message, systemImage: "bell.slash")
        .font(.caption)
        .foregroundStyle(problem == .failed ? Color.red : Color.secondary)
        .fixedSize(horizontal: false, vertical: true)
    }
  }
}

// MARK: - Monitoring health (QUO-133)

/// Shown once a connection has failed enough checks in a row to notify, and
/// until a check succeeds: the balances above it are old.
struct FailureStreakNote: View {
  let connection: Connection

  var body: some View {
    let count = connection.monitoring.consecutiveFailures
    if count >= MonitoringDecider.failureThreshold {
      Label(connection.monitoring.lastCheckMissedBalance ? Copy.compactMissingBalance : Copy.failuresInARow(count), systemImage: "exclamationmark.arrow.triangle.2.circlepath")
        .font(.caption)
        .foregroundStyle(StatusIndicator.checkFailedTextColor)
        .fixedSize(horizontal: false, vertical: true)
    }
  }
}
