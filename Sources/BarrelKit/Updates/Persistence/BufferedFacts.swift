import Foundation

private let maxBufferedFacts = 32

private let terminalUpdateStates: Set<String> = [
  "downloaded", "applying", "failed", "update-cancelled",
]

// Identity survives snapshot copies, but is excluded from disk and wire encoding.
// Separate observations can have identical values within one clock tick.
enum BufferedFact: Sendable, Equatable {
  case lifecycleState(
    state: Updates.State, firstObservedAt: String, lastObservedAt: String, occurrenceCount: Int,
    observationID: UUID = UUID(), targetVersion: String? = nil, channel: String? = nil)
  case updateError(
    failure: Updates.Failure, firstObservedAt: String, lastObservedAt: String, occurrenceCount: Int,
    observationID: UUID = UUID(), targetVersion: String? = nil, channel: String? = nil)
  case targetVersion(
    version: String, firstObservedAt: String, lastObservedAt: String,
    occurrenceCount: Int, observationID: UUID = UUID(), channel: String)
}

extension BufferedFact: Codable {
  private enum CodingKeys: String, CodingKey {
    case kind, state, failure, firstObservedAt, lastObservedAt, occurrenceCount, targetVersion,
      channel
  }

  // `Updates.Failure.title` is a display string resolved from a static
  // lookup table -- it must never reach disk. These keys exclude it, so
  // encoding `.updateError` can't accidentally persist it.
  private enum FailureCodingKeys: String, CodingKey {
    case phase, failureMode, platform, errorCode
  }

  init(from decoder: Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    let kind = try container.decode(String.self, forKey: .kind)
    let firstObservedAt = try container.decode(String.self, forKey: .firstObservedAt)
    let lastObservedAt = try container.decode(String.self, forKey: .lastObservedAt)
    let occurrenceCount = try container.decode(Int.self, forKey: .occurrenceCount)
    let targetVersion = try container.decodeIfPresent(String.self, forKey: .targetVersion)
    let channel = try container.decodeIfPresent(String.self, forKey: .channel)

    switch kind {
    case "targetVersion":
      self = .targetVersion(
        version: try container.decode(String.self, forKey: .targetVersion),
        firstObservedAt: firstObservedAt, lastObservedAt: lastObservedAt,
        occurrenceCount: occurrenceCount,
        channel: try container.decode(String.self, forKey: .channel))
    case "lifecycleState":
      self = .lifecycleState(
        state: try container.decode(Updates.State.self, forKey: .state),
        firstObservedAt: firstObservedAt, lastObservedAt: lastObservedAt,
        occurrenceCount: occurrenceCount, targetVersion: targetVersion, channel: channel)
    case "updateError":
      let failureContainer = try container.nestedContainer(
        keyedBy: FailureCodingKeys.self, forKey: .failure)

      let failureMode = try failureContainer.decode(Updates.FailureMode.self, forKey: .failureMode)

      let failure = Updates.Failure(
        phase: try failureContainer.decode(Updates.Phase.self, forKey: .phase),
        failureMode: failureMode,
        title: resolveFailureTitle(failureMode),  // re-derived, never read back from disk
        platform: try failureContainer.decode(String.self, forKey: .platform),
        errorCode: try failureContainer.decode(String.self, forKey: .errorCode))

      self = .updateError(
        failure: failure,
        firstObservedAt: firstObservedAt, lastObservedAt: lastObservedAt,
        occurrenceCount: occurrenceCount, targetVersion: targetVersion, channel: channel)
    default:
      throw DecodingError.dataCorruptedError(
        forKey: .kind, in: container, debugDescription: "Unknown BufferedFact kind \(kind)")
    }
  }

  func encode(to encoder: Encoder) throws {
    var container = encoder.container(keyedBy: CodingKeys.self)

    try container.encodeIfPresent(targetVersionContext, forKey: .targetVersion)
    try container.encodeIfPresent(channelContext, forKey: .channel)

    switch self {
    case .targetVersion(_, let first, let last, let count, _, _):
      try container.encode("targetVersion", forKey: .kind)
      try container.encode(first, forKey: .firstObservedAt)
      try container.encode(last, forKey: .lastObservedAt)
      try container.encode(count, forKey: .occurrenceCount)
    case .lifecycleState(let state, let first, let last, let count, _, _, _):
      try container.encode("lifecycleState", forKey: .kind)
      try container.encode(state, forKey: .state)
      try container.encode(first, forKey: .firstObservedAt)
      try container.encode(last, forKey: .lastObservedAt)
      try container.encode(count, forKey: .occurrenceCount)
    case .updateError(let failure, let first, let last, let count, _, _, _):
      try container.encode("updateError", forKey: .kind)

      var failureContainer = container.nestedContainer(
        keyedBy: FailureCodingKeys.self, forKey: .failure)

      try failureContainer.encode(failure.phase, forKey: .phase)
      try failureContainer.encode(failure.failureMode, forKey: .failureMode)
      try failureContainer.encode(failure.platform, forKey: .platform)
      try failureContainer.encode(failure.errorCode, forKey: .errorCode)
      try container.encode(first, forKey: .firstObservedAt)
      try container.encode(last, forKey: .lastObservedAt)
      try container.encode(count, forKey: .occurrenceCount)
    }
  }

  var firstObservedAt: String {
    switch self {
    case .targetVersion(_, let v, _, _, _, _): return v
    case .lifecycleState(_, let v, _, _, _, _, _), .updateError(_, let v, _, _, _, _, _): return v
    }
  }

  var lastObservedAt: String {
    switch self {
    case .targetVersion(_, _, let v, _, _, _): return v
    case .lifecycleState(_, _, let v, _, _, _, _), .updateError(_, _, let v, _, _, _, _): return v
    }
  }

  var occurrenceCount: Int {
    switch self {
    case .targetVersion(_, _, _, let v, _, _): return v
    case .lifecycleState(_, _, _, let v, _, _, _), .updateError(_, _, _, let v, _, _, _): return v
    }
  }
}

extension BufferedFact {
  var targetVersionContext: String? {
    switch self {
    case .lifecycleState(_, _, _, _, _, let version, _),
      .updateError(_, _, _, _, _, let version, _):
      return version
    case .targetVersion(let version, _, _, _, _, _): return version
    }
  }

  var channelContext: String? {
    switch self {
    case .lifecycleState(_, _, _, _, _, _, let channel),
      .updateError(_, _, _, _, _, _, let channel):
      return channel
    case .targetVersion(_, _, _, _, _, let channel): return channel
    }
  }
}

private struct Classification {
  var discriminant: String
  var priority: Int
}

private func classify(_ fact: BufferedFact) -> Classification {
  let context =
    "\(String(describing: fact.channelContext)):\(String(describing: fact.targetVersionContext))"

  switch fact {
  case .targetVersion: return Classification(discriminant: "targetVersion:\(context)", priority: 1)
  case .updateError(let failure, _, _, _, _, _, _):
    let discriminant =
      "\(context):updateError:\(failure.phase.rawValue):\(failure.failureMode.rawValue)"
      + ":\(failure.platform):\(failure.errorCode)"

    return Classification(discriminant: discriminant, priority: 1)
  case .lifecycleState(let state, _, _, _, _, _, _):
    if case .failed(let category, let failureMode, let errorCode) = state {
      let discriminant =
        "\(context):lifecycleState:failed:\(category.rawValue):\(failureMode.rawValue)"
        + ":\(errorCode)"

      return Classification(discriminant: discriminant, priority: 1)
    }

    let typeKey = lifecycleStateTypeKey(state)
    let discriminant: String

    switch state {
    case .downloading(let progress):
      discriminant = "lifecycleState:downloading:\(String(describing: progress))"
    case .available(let notes):
      discriminant = "lifecycleState:available:\(String(describing: notes))"
    default: discriminant = "lifecycleState:\(typeKey)"
    }

    return Classification(
      discriminant: "\(context):\(discriminant)",
      priority: terminalUpdateStates.contains(typeKey) ? 1 : 0)
  }
}

private func lifecycleStateTypeKey(_ state: Updates.State) -> String {
  switch state {
  case .idle: return "idle"
  case .checking: return "checking"
  case .available: return "available"
  case .downloading: return "downloading"
  case .downloaded: return "downloaded"
  case .applying: return "applying"
  case .updateCancelled: return "update-cancelled"
  case .failed: return "failed"
  }
}

/// Appends observed facts, merging into the matching last entry,
/// bounded at 32 with priority-and-recency eviction. Disk persistence only
/// guards against a process restart -- it never gates normal operation.
actor BufferedFactsStore {
  private var buffer: [BufferedFact] = []
  private var filePath: String?
  private var channel = "stable"
  private var targetVersion: String?
  private let now: @Sendable () -> String

  init(now: @escaping @Sendable () -> String = { ISO8601DateFormatter().string(from: Date()) }) {
    self.now = now
  }

  private func persistBuffer() async {
    guard let path = filePath, let data = try? JSONEncoder().encode(["facts": buffer]) else {
      return
    }

    PersistenceWriter.persist(path: path, data: data)
  }

  /// Hydrates the in-memory buffer from disk. Call once at startup, before any fact is recorded.
  func configure(filePath: String, channel: String = "stable") {
    self.filePath = filePath
    self.channel = channel

    guard let data = try? Data(contentsOf: URL(fileURLWithPath: filePath)),
      let parsed = try? JSONDecoder().decode([String: [BufferedFact]].self, from: data)
    else { return }

    buffer = parsed["facts"] ?? []
  }

  /// A snapshot of the current facts, for inclusion in a check-in request. Never the live buffer.
  func snapshot() -> [BufferedFact] { buffer }

  /// Clears exactly the facts in `sent`; call only once ingestion ACKs the
  /// check-in that carried them. A fact recorded after `sent` was taken
  /// must survive.
  func clear(sent: [BufferedFact]) async {
    buffer = buffer.filter { !sent.contains($0) }
    await persistBuffer()
  }

  func recordTargetVersion(_ version: String) async {
    guard targetVersion != version else { return }

    targetVersion = version
    let now = now()

    await upsert(
      .targetVersion(
        version: version, firstObservedAt: now, lastObservedAt: now,
        occurrenceCount: 1, channel: channel))
  }

  func recordUpdateState(_ state: Updates.State) async {
    let now = now()

    await upsert(
      .lifecycleState(
        state: state, firstObservedAt: now, lastObservedAt: now, occurrenceCount: 1,
        targetVersion: targetVersion, channel: targetVersion == nil ? nil : channel))

    switch state {
    case .idle, .failed, .updateCancelled: self.targetVersion = nil
    default: break
    }
  }

  func recordUpdateError(_ failure: Updates.Failure) async {
    await appendUpdateError(
      failure, targetVersion: targetVersion, channel: targetVersion == nil ? nil : channel)
  }

  // Restart markers retain the attempted version, not its previous channel.
  func recordExpectedVersionError(_ failure: Updates.Failure, expectedVersion: String) async {
    await appendUpdateError(failure, targetVersion: expectedVersion, channel: nil)
  }

  private func appendUpdateError(
    _ failure: Updates.Failure, targetVersion: String?, channel: String?
  ) async {
    let now = now()

    await upsert(
      .updateError(
        failure: failure, firstObservedAt: now, lastObservedAt: now, occurrenceCount: 1,
        targetVersion: targetVersion, channel: channel))
  }

  private func upsert(_ candidate: BufferedFact) async {
    let classification = classify(candidate)

    if let existing = buffer.last, classify(existing).discriminant == classification.discriminant {
      let existingIndex = buffer.count - 1

      buffer[existingIndex] = withMergedTimestamps(
        candidate, firstObservedAt: existing.firstObservedAt,
        occurrenceCount: existing.occurrenceCount + 1)

      await persistBuffer()

      return
    }

    if buffer.count >= maxBufferedFacts {
      guard let evictionIndex = findEvictionCandidateIndex() else { return }
      // A full buffer of terminal facts is never displaced by an incoming
      // intermediate one -- the incoming fact is dropped instead.
      if classify(buffer[evictionIndex]).priority > classification.priority { return }

      buffer.remove(at: evictionIndex)
    }

    buffer.append(candidate)
    await persistBuffer()
  }

  private func withMergedTimestamps(
    _ fact: BufferedFact, firstObservedAt: String, occurrenceCount: Int
  ) -> BufferedFact {
    switch fact {
    case .targetVersion(let version, _, let last, _, _, let channel):
      return .targetVersion(
        version: version, firstObservedAt: firstObservedAt, lastObservedAt: last,
        occurrenceCount: occurrenceCount, channel: channel)
    case .lifecycleState(let state, _, let last, _, _, _, _):
      return .lifecycleState(
        state: state, firstObservedAt: firstObservedAt, lastObservedAt: last,
        occurrenceCount: occurrenceCount, targetVersion: fact.targetVersionContext,
        channel: fact.channelContext)
    case .updateError(let failure, _, let last, _, _, _, _):
      return .updateError(
        failure: failure, firstObservedAt: firstObservedAt, lastObservedAt: last,
        occurrenceCount: occurrenceCount, targetVersion: fact.targetVersionContext,
        channel: fact.channelContext)
    }
  }

  private func findEvictionCandidateIndex() -> Int? {
    var worstIndex: Int?

    for index in buffer.indices {
      guard let worst = worstIndex.map({ buffer[$0] }) else {
        worstIndex = index

        continue
      }

      let fact = buffer[index]
      let factPriority = classify(fact).priority
      let worstPriority = classify(worst).priority

      let isWorse =
        factPriority < worstPriority
        || (factPriority == worstPriority && fact.lastObservedAt < worst.lastObservedAt)

      if isWorse { worstIndex = index }
    }

    return worstIndex
  }
}
