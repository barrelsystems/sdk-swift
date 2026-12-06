import Foundation
import Testing

@testable import BarrelKit

@Suite struct BufferedFactsStoreTests {
  @Test func restartFailureRetainsExpectedVersionWithoutInventingItsChannel() async {
    let store = BufferedFactsStore()

    let failure = Updates.Failure(
      phase: .install, failureMode: .applyNotConfirmed,
      title: "Update not confirmed", platform: "version-check", errorCode: "mismatch")

    await store.recordExpectedVersionError(failure, expectedVersion: "2.0.0")
    let facts = await store.snapshot()

    #expect(facts.count == 1)
    #expect(facts.first?.targetVersionContext == "2.0.0")
    #expect(facts.first?.channelContext == nil)
  }

  @Test func targetFactsSurviveEncodingAndKeepHistoricalContext() async throws {
    let store = BufferedFactsStore()

    await store.recordTargetVersion("2.0.0")
    await store.recordTargetVersion("2.0.0")
    await store.recordUpdateState(.downloaded)
    await store.recordTargetVersion("2.0.1")
    await store.recordUpdateState(.downloaded)
    let facts = await store.snapshot()

    #expect(facts.count == 4)
    #expect(facts[1].targetVersionContext == "2.0.0")
    #expect(facts[3].targetVersionContext == "2.0.1")
    let decoded = try JSONDecoder().decode([BufferedFact].self, from: JSONEncoder().encode(facts))

    #expect(decoded.map(\.targetVersionContext) == facts.map(\.targetVersionContext))
    let wire = try JSONEncoder().encode(toWireBufferedFact(facts[0]))
    let object = try #require(JSONSerialization.jsonObject(with: wire) as? [String: Any])

    #expect(object["kind"] as? String == "targetVersion")
    #expect(object["targetVersion"] as? String == "2.0.0")
    #expect(object["channel"] as? String == "stable")
    await store.clear(sent: Array(facts.prefix(2)))
    #expect(await store.snapshot().count == 2)
  }

  // The test-service harness calls `recordUpdateState`/`recordUpdateError` with
  // no `targetVersion` argument at all -- this must still carry context.
  @Test func stateAndErrorRecordedWithNoExplicitArgumentStillCarryTheKnownTarget() async {
    let store = BufferedFactsStore()

    await store.recordTargetVersion("3.0.0")
    await store.recordUpdateState(.downloaded)
    await store.recordUpdateError(
      Updates.Failure(
        phase: .install, failureMode: .applyNotConfirmed,
        title: "Update not confirmed", platform: "sparkle", errorCode: "test-code"))
    let facts = await store.snapshot()

    #expect(facts.count == 3)
    #expect(facts[1].targetVersionContext == "3.0.0")
    #expect(facts[2].targetVersionContext == "3.0.0")
  }

  @Test func mergesARepeatedUpdateStateInsteadOfAppending() async {
    let store = BufferedFactsStore()

    await store.recordUpdateState(.checking)
    await store.recordUpdateState(.checking)
    let snapshot = await store.snapshot()

    #expect(snapshot.count == 1)
    #expect(snapshot[0].occurrenceCount == 2)
  }

  @Test func distinctUpdateStatesEachGetTheirOwnEntry() async {
    let store = BufferedFactsStore()

    await store.recordUpdateState(.checking)
    await store.recordUpdateState(.available(releaseNotes: nil))
    let snapshot = await store.snapshot()

    #expect(snapshot.count == 2)
  }

  @Test func clearOnlyRemovesExactlyTheSentSnapshot() async {
    let store = BufferedFactsStore()

    await store.recordUpdateState(.checking)
    let sent = await store.snapshot()

    // recorded after the snapshot was taken
    await store.recordUpdateState(.available(releaseNotes: nil))
    await store.clear(sent: sent)

    let remaining = await store.snapshot()

    #expect(remaining.count == 1)
    #expect(remaining[0] != sent[0])
  }

  @Test func acknowledgmentPreservesAnUnsentEqualValuedObservation() async throws {
    let store = BufferedFactsStore(now: { "2026-01-01T00:00:00Z" })

    await store.recordUpdateState(.checking)
    let sent = await store.snapshot()

    await store.recordUpdateState(.downloaded)
    await store.recordUpdateState(.checking)
    let before = await store.snapshot()
    let encoder = JSONEncoder()

    encoder.outputFormatting = .sortedKeys
    #expect(try encoder.encode(before[0]) == encoder.encode(before[2]))

    await store.clear(sent: sent)
    let remaining = await store.snapshot()

    #expect(remaining.count == 2)
    #expect(remaining == Array(before.suffix(2)))

    await store.clear(sent: sent)
    #expect(await store.snapshot() == remaining)
  }

  @Test func acknowledgmentCannotClearAnEqualReplacementAfterEviction() async {
    let store = BufferedFactsStore(now: { "2026-01-01T00:00:00Z" })

    await store.recordUpdateState(.checking)
    let sent = await store.snapshot()

    for progress in 0..<32 {
      await store.recordUpdateState(.downloading(progress: progress))
    }

    await store.recordUpdateState(.checking)
    let before = await store.snapshot()

    await store.clear(sent: sent)
    #expect(await store.snapshot() == before)
  }

  @Test func aFullBufferOfTerminalFactsIsNeverDisplacedByAnIntermediateOne() async {
    let store = BufferedFactsStore()

    // Fill the buffer with 32 distinct terminal ("failed") facts -- each
    // discriminated by a unique errorCode, so none merge.
    for i in 0..<32 {
      await store.recordUpdateState(
        .failed(category: .updater, failureMode: .unknown, errorCode: "code-\(i)"))
    }

    #expect(await store.snapshot().count == 32)

    // Checking is local activity and must never enter the reportable buffer.
    await store.recordUpdateState(.checking)
    let snapshot = await store.snapshot()

    #expect(snapshot.count == 32)
    #expect(
      !snapshot.contains {
        if case .lifecycleState(.checking, _, _, _, _, _, _) = $0 { return true }

        return false
      })
  }

  // `.applying` is terminal-priority, same as `.downloaded`/`.failed`/
  // `.update-cancelled` -- it may be the last fact ever recorded if the
  // host process doesn't come back, so a full buffer must protect it too.
  @Test func applyingIsNeverDisplacedByAnIntermediateFact() async {
    let store = BufferedFactsStore()

    await store.recordUpdateState(.applying)

    for i in 0..<31 {
      await store.recordUpdateState(
        .failed(category: .updater, failureMode: .unknown, errorCode: "code-\(i)"))
    }

    #expect(await store.snapshot().count == 32)

    await store.recordUpdateState(.checking)
    let snapshot = await store.snapshot()

    #expect(snapshot.count == 32)
    #expect(
      snapshot.contains {
        if case .lifecycleState(.applying, _, _, _, _, _, _) = $0 { return true }

        return false
      })
  }

  @Test func neverPersistsTitleAndRederivesItOnReloadFromDisk() async {
    let path = NSTemporaryDirectory() + "barrel-test-\(UUID().uuidString)/facts.json"

    defer { try? FileManager.default.removeItem(atPath: path) }

    let failure = Updates.Failure(
      phase: .download, failureMode: .downloadTransportFailed,
      title: "The update download failed at the network layer.",
      platform: "sparkle", errorCode: "test-code")

    let store = BufferedFactsStore()

    await store.configure(filePath: path)
    await store.recordUpdateError(failure)
    await PersistenceWriter.waitForPendingWrites()

    let onDisk = try? Data(contentsOf: URL(fileURLWithPath: path))
    let onDiskString = onDisk.flatMap { String(data: $0, encoding: .utf8) } ?? ""

    #expect(!onDiskString.contains("title"))
    #expect(!onDiskString.contains("network layer"))

    // A fresh instance reloading from disk must still see a real title --
    // re-derived from `failureMode`, not read back from the file.
    let reloaded = BufferedFactsStore()

    await reloaded.configure(filePath: path)
    let snapshot = await reloaded.snapshot()

    guard case .updateError(let reloadedFailure, _, _, _, _, _, _) = snapshot.first else {
      Issue.record("expected a reloaded updateError fact")

      return
    }

    #expect(reloadedFailure.title == resolveFailureTitle(.downloadTransportFailed))
  }

  @Test func anIntermediateFactIsEvictedToMakeRoomForAnotherIntermediateFact() async {
    let store = BufferedFactsStore()

    await store.recordUpdateState(.checking)

    for i in 1..<32 {
      await store.recordUpdateState(
        .failed(category: .updater, failureMode: .unknown, errorCode: "code-\(i)"))
    }

    #expect(await store.snapshot().count == 32)

    await store.recordUpdateState(.available(releaseNotes: nil))
    let snapshot = await store.snapshot()

    #expect(snapshot.count == 32)
    #expect(
      !snapshot.contains {
        if case .lifecycleState(.checking, _, _, _, _, _, _) = $0 { return true }

        return false
      })
    #expect(
      snapshot.contains {
        if case .lifecycleState(.available(releaseNotes: nil), _, _, _, _, _, _) = $0 {
          return true
        }

        return false
      })
  }
}
