import Foundation

/// Which of a connection's balances are watched (QUO-283). A tool that reports
/// more than one balance gets a checklist at connect: its catalog pools ticked,
/// anything else it reports (Apollo's website visitor credits, say) unticked.
/// Unwatched balances stay out of the panel, the stack and alerts.
public enum WatchedBalances {
  /// Whether the connect flow shows the checklist: more than one balance.
  public static func offersChoice(_ connection: Connection) -> Bool {
    connection.allPoolRows.count > 1
  }

  /// The set a new connection starts with: its catalog pools, or nil (all)
  /// when it reports nothing beyond them. A provider with no catalog pools
  /// (every balance is read live, like Deepgram's projects) watches all.
  public static func defaults(for connection: Connection) -> [String]? {
    if connection.hasSharedHunterCredits { return nil }
    let core = declared(connection.provider)
    guard !core.isEmpty else { return nil }
    return normalized(core, for: connection)
  }

  /// The pools the hosted tools row declares, which the web's picker ticks by
  /// default and its API accepts as watched. The provider's catalog pools,
  /// plus Tavily's per-key cap, which has no row of its own while a key is
  /// unlimited (so it is not a catalog pool here).
  static func declared(_ provider: ProviderID) -> [String] {
    provider.pools.map(\.creditType) + (provider == .tavily ? [Tavily.keyPool.creditType] : [])
  }

  /// In row order; nil when every balance the connection has is in it.
  static func normalized(_ creditTypes: [String], for connection: Connection) -> [String]? {
    let choices = connection.allPoolRows.map(\.key.creditType)
    let chosen = Set(creditTypes)
    return Set(choices).isSubset(of: chosen) ? nil : choices.filter(chosen.contains)
  }
}

public extension Connection {
  // The separate-plan watch list, thresholds and mutes stay keyed to their
  // original request types. Never apply a request count as a credit amount.
  var hasSharedHunterCredits: Bool {
    provider == .hunter && lastReading?.balances.first?.pool.creditType == "credits"
  }

  func isWatched(_ creditType: String) -> Bool {
    if hasSharedHunterCredits { return creditType == "credits" }
    return watchedCreditTypes?.contains(creditType) ?? true
  }

  /// The balances the user chose not to watch, for "Show N hidden balances".
  var hiddenPoolRows: [PoolRow] { allPoolRows.filter { !isWatched($0.key.creditType) } }
}

extension Connection {
  /// A saved policy only applies to its own units. On a plan change, keep
  /// defaults for an untouched account and restore any prior choices for
  /// the destination plan. Otherwise require review for each new balance.
  mutating func applyReading(_ reply: ProviderReply, at date: Date) throws {
    let wasShared = hasSharedHunterCredits
    lastReading = try nextReading(reply, at: date)
    guard provider == .hunter, wasShared != hasSharedHunterCredits else { return }

    let requests = provider.pools.map(\.creditType)
    let customRequests = watchedCreditTypes != nil || requests.contains {
      poolSettings[$0] != nil || mutes[$0] != nil
    }
    let customCredits = poolSettings["credits"] != nil || mutes["credits"] != nil
    let sourceCustomized = wasShared ? customCredits : customRequests
    let destinationCustomized = wasShared ? customRequests : customCredits
    guard sourceCustomized && !destinationCustomized else { return }
    let newTypes = wasShared ? requests : ["credits"]
    for type in newTypes where !pendingWarningReviews.contains(type) {
      pendingWarningReviews.append(type)
    }
  }

  func isOptionalKey(_ type: String) -> Bool {
    provider == .tavily && type == Tavily.keyPool.creditType
  }

  /// Reconcile by identity, even for a project that moves in the vendor's list.
  /// A real zero-cap row, a hidden pool or an optional cap that no longer
  /// applies cannot start a monitoring incident.
  func nextReading(_ reply: ProviderReply, at date: Date) throws -> Reading {
    var next = Reading(balances: reply.balances, checkedAt: date)
    // Apollo lists every extra, including ones this account has never used.
    // Surface a zero only when the user was already watching that allowance.
    if !reply.excluded.isEmpty {
      for row in poolRows where reply.excluded.contains(row.key.creditType) {
        next.balances.append(PoolBalance(pool: Apollo.pool(for: row.key.creditType, cap: 0), balance: 0))
      }
    }
    guard !next.balances.isEmpty else { throw MonitorError.provider(provider, .missingField("balances")) }
    guard let previous = lastReading else { return next }
    if provider == .hunter {
      // These plan shapes are mutually exclusive. Carrying over the other
      // shape would manufacture a coverage failure and two stale estimates.
      if next.balances.first?.pool.creditType == "credits" { return next }
      if hasSharedHunterCredits {
        // A partial list of request counts cannot replace a known budget.
        guard next.balances.count == provider.pools.count else {
          throw MonitorError.provider(provider, .missingField("data.requests.credits"))
        }
        return next
      }
    }
    var seen = Set(next.balances.map(\.pool.creditType))
    let candidates = (previous.missing ?? []) + previous.balances.map {
      Reading.LastKnown(value: $0, checkedAt: previous.checkedAt)
    }
    let lost = candidates.filter { old in
      let type = old.value.pool.creditType
      guard isWatched(type), seen.insert(type).inserted else { return false }
      if !old.isGap {
        return reply.unreadable[type] == nil && watchedCreditTypes != nil && (provider == .hunter || provider == .apollo)
      }
      // Webshare omits unlimited traffic and exhausted free credits. Tavily
      // omits the key pool when the key no longer has an individual cap.
      if provider == .webshare { return false }
      if isOptionalKey(type) && reply.unreadable[type] == nil { return false }
      return true
    }
    let retained = Set(lost.map(\.value.pool.creditType))
    var unknown = (previous.unmeasured ?? []).filter {
      let type = $0.creditType
      return isWatched(type) && !seen.contains(type) && reply.unreadable[type] == nil && !isOptionalKey(type)
    }
    unknown += reply.unreadable.keys.sorted().compactMap { type -> Pool? in
      guard isWatched(type), !retained.contains(type) else { return nil }
      if isOptionalKey(type) { return Tavily.keyPool }
      return provider.pools.first { $0.creditType == type }
    }
    guard next.balances.count + lost.count + unknown.count <= Reading.maximumBalances else {
      throw MonitorError.provider(provider, .missingField("balances"))
    }
    if !lost.isEmpty { next.missing = lost }
    if !unknown.isEmpty { next.unmeasured = unknown }
    return next
  }

  /// A previous version may already have lost the selected pool. Neither
  /// the sibling's amount nor its timestamp belongs to that selection.
  var missingSelections: [Pool] {
    guard let lastReading, !hasSharedHunterCredits else { return [] }
    let unknown = (lastReading.unmeasured ?? []).filter { isWatched($0.creditType) }
    guard let watchedCreditTypes else { return unknown }
    var known = Set(lastReading.balances.map(\.pool.creditType))
    known.formUnion((lastReading.missing ?? []).map(\.value.pool.creditType))
    known.formUnion(unknown.map(\.creditType))
    return unknown + watchedCreditTypes.compactMap { type in
      guard known.insert(type).inserted else { return nil }
      switch provider {
      case .apollo:
        // The default selection includes catalog entries even on plans
        // that have never reported them. Only extras imply a prior sample.
        return provider.pools.contains { $0.creditType == type } ? nil : Apollo.pool(for: type)
      case .deepgram: return Deepgram.pool(for: type)
      case .hunter: return provider.pools.first { $0.creditType == type }
      default: return nil
      }
    }
  }

  public var hasMissingBalances: Bool {
    lastReading?.missing?.contains { $0.isGap && isWatched($0.value.pool.creditType) } == true || !missingSelections.isEmpty
  }

  /// The oldest gap sets the age for the connection. Individual rows keep
  /// their own timestamps, including fresh siblings in the same response.
  public var lastGoodCheck: Date? {
    guard missingSelections.isEmpty else { return nil }
    return lastReading?.missing?.filter { $0.isGap && isWatched($0.value.pool.creditType) }.map(\.checkedAt).min()
      ?? lastReading?.checkedAt
  }
}
