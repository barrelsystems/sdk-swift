import Foundation
import Testing

@testable import BarrelKit

@MainActor private func makeUpdates(
  adapter: SparkleUpdaterAdapter
) -> Updates {
  let updates = Updates()

  updates.adapter = adapter

  updates.hostControl = HostControl(
    params: HostControlParams(
      adapter: adapter, recordVersionExpectation: { _ in },
      clearVersionExpectation: {}, completeDeferredTermination: {}, syncApplyingState: {}))

  return updates
}

@Suite(.serialized) @MainActor struct UpdatesTests {
  @Test func lateSubscriptionsReceiveTheCurrentSnapshotIndependently() {
    let adapter = SparkleUpdaterAdapter(hostBundle: .main, bufferedFactsStore: BufferedFactsStore())
    let updates = Updates()

    updates.adapter = adapter
    adapter.markApplying()

    var first: [Updates.Status] = []
    var second: [Updates.Status] = []
    let firstSubscription = updates.subscribe { first.append($0) }
    let secondSubscription = updates.subscribe { second.append($0) }

    #expect(first.first?.state == .applying)
    #expect(second.first?.state == .applying)

    firstSubscription.remove()

    updates.fireStateChanged(updates.snapshot().state)

    #expect(first.count == 1)
    #expect(second.count == 2)
    #expect(second.last?.state == .applying)
    secondSubscription.remove()
  }

  @Test func subscriptionsDeliverInitialAndCompleteSnapshotsAndCanBeRemoved() {
    let updates = Updates()
    var observed: [Updates.Status] = []
    let subscription = updates.subscribe { observed.append($0) }

    #expect(observed.count == 1)
    #expect(observed.first?.state == .idle)
    #expect(observed.first?.lastError == nil)

    updates.fireStateChanged(updates.snapshot().state)

    #expect(observed.count == 2)
    #expect(observed.last?.state == .idle)
    subscription.remove()
    subscription.remove()

    updates.fireStateChanged(updates.snapshot().state)

    #expect(observed.count == 2)
  }

  @Test func actionsReportNotReadyBeforeInitialization() async {
    let updates = Updates()

    await #expect(throws: Updates.ActionError.notReady) { try await updates.download() }
    await #expect(throws: Updates.ActionError.notReady) { try await updates.apply() }
  }

  @Test func downloadThrowsNoUpdateAvailableWhenNothingIsAvailable() async {
    let adapter = SparkleUpdaterAdapter(hostBundle: .main, bufferedFactsStore: BufferedFactsStore())
    let updates = makeUpdates(adapter: adapter)

    await #expect(throws: Updates.ActionError.noUpdateAvailable) {
      try await updates.download()
    }
  }

  @Test func applyThrowsNothingDownloadedYetBeforeAnythingHasDownloaded() async {
    let adapter = SparkleUpdaterAdapter(hostBundle: .main, bufferedFactsStore: BufferedFactsStore())
    let updates = makeUpdates(adapter: adapter)

    await #expect(throws: Updates.ActionError.nothingDownloadedYet) {
      try await updates.apply()
    }
  }

  @Test func applyHandsOffToTheNativeInstaller() async throws {

    let adapter = SparkleUpdaterAdapter(hostBundle: .main, bufferedFactsStore: BufferedFactsStore())
    var installs = 0

    adapter.showReady(toInstallAndRelaunch: { choice in
      if choice == .install { installs += 1 }
    })

    let updates = makeUpdates(
      adapter: adapter)

    try await updates.apply()
    #expect(installs == 1)
  }

  // Simulate verified completion inside the native reply to exercise an action that settles
  // before its waiter is installed.
  @Test func downloadResolvesOnceTheAdapterReachesDownloaded() async throws {

    let adapter = SparkleUpdaterAdapter(hostBundle: .main, bufferedFactsStore: BufferedFactsStore())
    let updates = makeUpdates(adapter: adapter)

    adapter.handleUpdateFound(
      version: "2.0.0", releaseNotes: nil,
      reply: { _ in adapter.showReady(toInstallAndRelaunch: { _ in }) })

    try await updates.download()

    #expect(updates.snapshot().state == .downloaded)
  }

}
