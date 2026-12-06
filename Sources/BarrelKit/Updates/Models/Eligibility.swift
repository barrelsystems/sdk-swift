import Foundation

extension Updates {

  /// What a check-in response resolves to once its signature is verified.
  public enum Eligibility: Sendable, Equatable {
    /// No hold or eligibility decision is in effect; proceed normally.
    case unrestricted(issuedAt: String, environment: String, releaseNotes: String?)
    /// A verified decision deferring update actions within its expiry/cache lifetime.
    case held(
      issuedAt: String, environment: String, reason: String?, until: String?,
      releaseNotes: String?)
    /// An update is available and this installation is eligible for it.
    case eligible(issuedAt: String, environment: String, priority: String?, releaseNotes: String?)
  }

}

extension Updates.Eligibility: Codable {
  private enum CodingKeys: String, CodingKey {
    case type, issuedAt, environment, reason, until, priority, releaseNotes
  }

  public init(from decoder: Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    let type = try container.decode(String.self, forKey: .type)
    let issuedAt = try container.decode(String.self, forKey: .issuedAt)
    let environment = try container.decode(String.self, forKey: .environment)
    // Backend-authored notes for the pending update, distinct from the
    // native updater's own release notes carried on Updates.State.
    let releaseNotes = try container.decodeIfPresent(String.self, forKey: .releaseNotes)

    switch type {
    case "unrestricted":
      self = .unrestricted(issuedAt: issuedAt, environment: environment, releaseNotes: releaseNotes)
    case "held":
      self = .held(
        issuedAt: issuedAt, environment: environment,
        reason: try container.decodeIfPresent(String.self, forKey: .reason),
        until: try container.decodeIfPresent(String.self, forKey: .until),
        releaseNotes: releaseNotes)
    case "eligible":
      self = .eligible(
        issuedAt: issuedAt, environment: environment,
        priority: try container.decodeIfPresent(String.self, forKey: .priority),
        releaseNotes: releaseNotes)
    default:
      throw DecodingError.dataCorruptedError(
        forKey: .type, in: container, debugDescription: "Unknown Updates.Eligibility type \(type)")
    }
  }

  public func encode(to encoder: Encoder) throws {
    var container = encoder.container(keyedBy: CodingKeys.self)

    switch self {
    case .unrestricted(let issuedAt, let environment, let releaseNotes):
      try container.encode("unrestricted", forKey: .type)
      try container.encode(issuedAt, forKey: .issuedAt)
      try container.encode(environment, forKey: .environment)
      try container.encodeIfPresent(releaseNotes, forKey: .releaseNotes)
    case .held(let issuedAt, let environment, let reason, let until, let releaseNotes):
      try container.encode("held", forKey: .type)
      try container.encode(issuedAt, forKey: .issuedAt)
      try container.encode(environment, forKey: .environment)
      try container.encodeIfPresent(reason, forKey: .reason)
      try container.encodeIfPresent(until, forKey: .until)
      try container.encodeIfPresent(releaseNotes, forKey: .releaseNotes)
    case .eligible(let issuedAt, let environment, let priority, let releaseNotes):
      try container.encode("eligible", forKey: .type)
      try container.encode(issuedAt, forKey: .issuedAt)
      try container.encode(environment, forKey: .environment)
      try container.encodeIfPresent(priority, forKey: .priority)
      try container.encodeIfPresent(releaseNotes, forKey: .releaseNotes)
    }
  }

  public var type: String {
    switch self {
    case .unrestricted: return "unrestricted"
    case .held: return "held"
    case .eligible: return "eligible"
    }
  }
}
