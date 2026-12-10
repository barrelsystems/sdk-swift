import Foundation
import Testing

@testable import BarrelKit

// These cases exercise the no-update guards without constructing unavailable native updater
// state.
@Suite(.serialized) @MainActor struct HostControlTests {
  @Test func downloadUpdateIsANoOpWhenNoUpdateIsAvailable() async {
    let adapter = SparkleUpdaterAdapter(hostBundle: .main, bufferedFactsStore: BufferedFactsStore())

    let control = HostControl(
      params: HostControlParams(
        adapter: adapter, recordVersionExpectation: { _ in },
        clearVersionExpectation: {}, completeDeferredTermination: {}, syncApplyingState: {}))

    #expect(await control.downloadUpdate() == false)
    #expect(adapter.getUpdateState() == .idle)
  }

  @Test func applyUpdateIsANoOpBeforeAnythingHasDownloaded() async {
    let adapter = SparkleUpdaterAdapter(hostBundle: .main, bufferedFactsStore: BufferedFactsStore())

    let control = HostControl(
      params: HostControlParams(
        adapter: adapter, recordVersionExpectation: { _ in },
        clearVersionExpectation: {}, completeDeferredTermination: {}, syncApplyingState: {}))

    let applied = await control.applyUpdate()

    #expect(applied == false)
    #expect(adapter.getUpdateState() == .idle)
  }

  // Drive the real install reply and verify applying sync completes
  // between marking the state and invoking the native install callback.
  @Test func applyUpdateAwaitsSyncApplyingStateBetweenMarkApplyingAndQuitAndInstall() async {
    let adapter = SparkleUpdaterAdapter(hostBundle: .main, bufferedFactsStore: BufferedFactsStore())
    let observation = ApplySyncObservation()

    adapter.showReady(toInstallAndRelaunch: { _ in observation.installReplyIssued = true })

    let control = HostControl(
      params: HostControlParams(
        adapter: adapter, recordVersionExpectation: { _ in },
        clearVersionExpectation: {},
        completeDeferredTermination: {},
        syncApplyingState: {
          await MainActor.run {
            observation.stateDuringSync = adapter.getUpdateState()
            observation.installReplyAlreadyIssuedDuringSync = observation.installReplyIssued
          }
        }))

    #expect(await control.applyUpdate())

    #expect(observation.stateDuringSync == .applying)
    #expect(observation.installReplyAlreadyIssuedDuringSync == false)
    #expect(observation.installReplyIssued == true)
  }

  @Test func applyUpdateForTerminationUsesTheNativeInstallerWithoutAuthorization()
    async throws
  {

    let adapter = SparkleUpdaterAdapter(hostBundle: .main, bufferedFactsStore: BufferedFactsStore())
    let observation = ApplySyncObservation()

    adapter.showReady(toInstallAndRelaunch: { _ in observation.installReplyIssued = true })

    let control = HostControl(
      params: HostControlParams(
        adapter: adapter, recordVersionExpectation: { _ in }, clearVersionExpectation: {},
        completeDeferredTermination: { observation.deferredTerminationCompleted = true },
        syncApplyingState: {}))

    await control.applyUpdateForTermination()

    #expect(observation.deferredTerminationCompleted == false)
    #expect(observation.installReplyIssued == true)
    #expect(adapter.getUpdateState() == .applying)
  }
}

// A plain captured `var` can't safely cross into the `@Sendable`
// `syncApplyingState` closure -- this holds the test's shared mutable
// state on the MainActor instead, the same place `adapter` itself lives.
@MainActor private final class ApplySyncObservation {
  var installReplyIssued = false
  var stateDuringSync: Updates.State?
  var installReplyAlreadyIssuedDuringSync = false
  var deferredTerminationCompleted = false
}
