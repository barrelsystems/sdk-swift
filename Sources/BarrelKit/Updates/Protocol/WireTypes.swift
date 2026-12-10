import Foundation

/// The check-in wire protocol's own version, sent on every request and
/// bumped only on a breaking change to its shape.
let protocolVersion = 1

/// Check-ins and explicit state synchronization share the same project
/// and installation identity.
struct BackendConnection: Sendable {
  var baseURL: String
  var projectToken: String
  var installationId: String
}

/// The wire shape the backend's schema actually expects -- flatter than the
/// internally persisted `BufferedFact` (see `toWireBufferedFact`).
struct WireBufferedFact: Encodable, Sendable {
  var targetVersion: String? = nil
  var channel: String? = nil
  /// Selects target discovery, lifecycle state or update error fields.
  var kind: String
  var firstObservedAt: String
  var lastObservedAt: String
  var occurrenceCount: Int
  /// Set when `kind == "lifecycleState"`.
  var state: Updates.State?
  /// Set when `kind == "updateError"`.
  var phase: Updates.Phase?
  /// Set when `kind == "updateError"`.
  var failureMode: Updates.FailureMode?
  /// Set when `kind == "updateError"`.
  var errorCode: String?
}

/// The body of every check-in request this SDK sends.
struct CheckInRequest: Encodable, Sendable {
  var protocolVersion: Int
  /// Stable per-install identifier, generated once and persisted to disk.
  var installationId: String
  /// A fresh identifier per check-in, letting the server de-duplicate retries.
  var eventId: String
  /// ISO 8601, set at the moment this request is built.
  var checkedInAt: String
  var adapter: String = "sparkle"
  var sdkVersion: String
  var channel: String
  /// The app version this installation is currently running.
  var observedVersion: String
  var platform: String
  var arch: String
  var osVersion: String
  var attributes: [String: String]
  var lifecycleState: Updates.State
  var bufferedFacts: [WireBufferedFact]
  /// Clamped nominal interval in milliseconds, before scheduling jitter.
  var checkInIntervalMs: Int
}

/// Acknowledges accepted reporting without controlling native update behavior.
struct CheckInResponse: Decodable, Sendable {
  var protocolVersion: Int
}
