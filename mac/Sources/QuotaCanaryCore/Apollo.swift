import Foundation

/// Port of src/lib/adapters/apollo.ts. Apollo documents its credit usage
/// stats as a POST with no parameters; it costs 0 credits and only reads the
/// team's own totals. No enrichment or other paid endpoint is ever called.
public enum Apollo: HandWrittenProvider {
  public static let id: ProviderID = .apollo
  public static let name = "Apollo"
  public static let topupURL = "https://app.apollo.io/#/settings/plans/upgrade"
  // Apollo's catalog defaults cover every pool, dialer minutes included.
  public static let defaultSettings = PoolSettings(monitored: true, low: 1500, critical: 500)
  public static let note: String? = Copy.apolloAllowanceNote

  public static let usageURL = URL(string: "https://api.apollo.io/api/v1/usage_stats/credit_usage_stats")!

  /// Dialer talk time is minutes, not credits. Every other type is credits.
  static let dialerCreditType = "dialer"

  /// The four pools a GTM stack watches (the web catalog). Any other funded
  /// pool Apollo returns is appended after these.
  public static let pools = ["lead_credit", "export_credit", "direct_dial_credit", "ai_credit"]
    .map { Pool(creditType: $0, label: label(for: $0), unit: .credits, cap: nil) }

  public static func read(key: String, transport: ProviderTransport) async throws -> [PoolBalance] {
    try await readReply(key: key, transport: transport).standaloneBalances(for: id)
  }

  public static func readReply(key: String, transport: ProviderTransport) async throws -> ProviderReply {
    let response: HTTPResponse
    do {
      response = try await transport.post(
        usageURL, headers: ["Accept": "application/json", "x-api-key": key]
      )
    } catch {
      throw ProviderReadError.unreachable
    }
    return try parseReply(response)
  }

  public static func parse(_ response: HTTPResponse) throws -> [PoolBalance] {
    try parseReply(response).standaloneBalances(for: id)
  }

  public static func parseReply(_ response: HTTPResponse) throws -> ProviderReply {
    if response.status == 401 { throw ProviderReadError.keyRejected }
    // Apollo's 403: a valid key whose scope does not include this endpoint.
    if response.status == 403 { throw ProviderReadError.keyLacksScope }
    if response.status == 429 { throw ProviderReadError.rateLimited }
    guard (200..<300).contains(response.status) else {
      throw ProviderReadError.httpStatus(response.status)
    }
    guard let json = try? JSONSerialization.jsonObject(with: response.body) else {
      throw ProviderReadError.notJSON
    }
    guard let stats = (json as? [String: Any])?["credit_usage_stats"] as? [String: Any] else {
      throw ProviderReadError.missingField("credit_usage_stats")
    }
    // JSON objects are unordered once parsed: catalog pools first (the panel
    // orders them anyway), then the rest by id so every read is stable.
    let catalogIDs = pools.map(\.creditType)
    var excluded = Set<String>()
    var unreadable: [String: String] = [:]
    var balances: [PoolBalance] = []
    for (creditType, stat) in stats {
      if let item = balance(creditType, stat as? [String: Any]) {
        if item.pool.cap == 0 && !catalogIDs.contains(creditType) {
          excluded.insert(creditType)
          continue
        }
        guard balances.count < Reading.maximumBalances else { throw ProviderReadError.missingField("credit_usage_stats") }
        balances.append(item)
      } else if catalogIDs.contains(creditType),
                let limit = ProviderJSON.finiteOrNil((stat as? [String: Any])?["limit"]), limit > 0 {
        unreadable[creditType] = "credit_usage_stats.\(creditType).consumed"
      }
    }
    balances.sort { left, right in
      let a = catalogIDs.firstIndex(of: left.pool.creditType) ?? catalogIDs.endIndex
      let b = catalogIDs.firstIndex(of: right.pool.creditType) ?? catalogIDs.endIndex
      return a == b ? left.pool.creditType < right.pool.creditType : a < b
    }
    guard !balances.isEmpty || !excluded.isEmpty else {
      throw ProviderReadError.missingField("credit_usage_stats")
    }
    return ProviderReply(balances: balances, unreadable: unreadable, excluded: excluded)
  }

  /// Prefers Apollo's reported `left_over`; falls back to limit - consumed only
  /// when both are present. A limit of 0 means the plan does not include the
  /// pool. Keep the distinction from an absent or unreadable pool.
  static func balance(_ creditType: String, _ stat: [String: Any]?) -> PoolBalance? {
    guard let stat else { return nil }
    let limit = ProviderJSON.finiteOrNil(stat["limit"])
    let pool = pool(for: creditType, cap: limit)
    if limit == 0 { return PoolBalance(pool: pool, balance: 0) }

    let remaining = ProviderJSON.finiteOrNil(stat["left_over"])
      ?? limit.flatMap { ProviderJSON.remaining(limit: $0, usage: stat["consumed"]).map { max($0, 0) } }
    guard let remaining else { return nil }
    return PoolBalance(pool: pool, balance: remaining)
  }

  static func pool(for type: String, cap: Double? = nil) -> Pool {
    Pool(creditType: type, label: label(for: type), unit: type == dialerCreditType ? .minutes : .credits, cap: cap)
  }

  /// Apollo's own key, humanized, as the web does: "direct_dial_credit" is
  /// "Direct Dial Credits". Only casing a naive title-case gets wrong is fixed.
  static func label(for creditType: String) -> String {
    if creditType == dialerCreditType { return Copy.apolloDialerPoolLabel }
    var base = creditType
    if base.hasSuffix("_credit") { base.removeLast("_credit".count) }
    let words = base.split(separator: "_").map { word -> String in
      word == "ai" ? "AI" : word.prefix(1).uppercased() + word.dropFirst()
    }
    guard !words.isEmpty else { return creditType }
    return Copy.apolloCreditsLabel(words.joined(separator: " "))
  }
}
